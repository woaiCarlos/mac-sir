/*
    A1962AudioDriver.c

    A CoreAudio AudioServerPlugIn that publishes one input only virtual
    microphone, "mac-sir".  The plug-in does not talk to hardware:
    the mac-sir application pushes PCM frames into it through a custom
    property and the plug-in hands those frames to the host's ReadInput
    operation, so any application that selects the device as its input
    receives them.

    Why a custom property:  the plug-in runs inside coreaudiod, which is
    sandboxed.  It may not read files outside its own bundle and it may not
    open sockets without declaring them, so the property channel of the HAL is
    the only path that needs no extra privileges.  The installed driver of the
    application this project is modelled on uses the same shape:  its audio
    property is declared as a CFPropertyList, is settable and cannot be read.

    Layout of the device, matching what the HAL expects from a real input
    device (checked against every audio device of the development machine):
      * input only, one stream, two channels of interleaved Float32,
      * nominal rates 44100 and 48000, starting at 48000, settable,
      * no controls, no boxes, no clock of its own.
*/

#include "A1962AudioDriver.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <stdbool.h>
#include <string.h>
#include <syslog.h>

/* ------------------------------------------------------------------------ */
/* configuration                                                            */
/* ------------------------------------------------------------------------ */

const Float64 kA1962SampleRates[kA1962SampleRateCount] = { 44100.0, 48000.0 };

/* When a reader is further behind than this many seconds the plug-in stops
   replaying old audio and keeps only the most recent kA1962StaleKeepSeconds.
   The kept window has to stay small:  the reader and the writer run at the
   same rate, so any backlog left after the skip would become a permanent
   delay.  20 ms is one push chunk and covers the jitter of one IO cycle. */
#define kA1962StaleSeconds        1.0
#define kA1962StaleKeepSeconds    0.02

/* Frames copied per step while filling an interleaved buffer. */
#define kA1962ReadChunkFrames     512

/* ------------------------------------------------------------------------ */
/* state                                                                    */
/* ------------------------------------------------------------------------ */

static pthread_mutex_t gA1962Mutex = PTHREAD_MUTEX_INITIALIZER;
static AudioServerPlugInHostRef gA1962Host = NULL;
static UInt32 gA1962RefCount = 0;

static UInt32 gA1962ClientCount = 0;
static UInt32 gA1962RunningClientCount = 0;

/* The input volume and mute the device reports.  The plug-in has no gain of
   its own:  the values are stored and handed back, and the audio the
   application pushes is never scaled by them. */
static Float32 gA1962InputVolumeScalar = 1.0f;
static Float32 gA1962InputVolumeDecibels = 0.0f;
static UInt32 gA1962InputMuted = 0;

/* The zero time stamp.  The device has no clock of its own, so its timeline is
   anchored on the host clock when the first client starts IO and moves forward
   one period of kA1962IOBufferFrames frames at a time. */
static uint64_t gA1962AnchorHostTime = 0;
static uint64_t gA1962ZeroTimeStampCount = 0;
static Float64 gA1962NominalSampleRate = kA1962DefaultSampleRate;
static Float64 gA1962PendingSampleRate = 0.0;
static bool gA1962RateChangePending = false;

/* The IO thread reads the rate without taking the mutex, so it is kept as
   the bit pattern of a double, which the atomic builtins accept. */
static uint64_t gA1962AtomicSampleRateBits = 0;

static double A1962Audio_LoadAtomicSampleRate(void)
{
    const uint64_t theBits = __atomic_load_n(&gA1962AtomicSampleRateBits, __ATOMIC_RELAXED);
    double theRate = 0.0;
    memcpy(&theRate, &theBits, sizeof(theRate));
    return theRate;
}

/* Host clock ticks per second, which mach_absolute_time counts in. */
static Float64 A1962Audio_HostTicksPerSecond(void)
{
    mach_timebase_info_data_t theTimebase;
    mach_timebase_info(&theTimebase);
    if (theTimebase.numer == 0) { return 1.0e9; }
    return 1.0e9 * (Float64)theTimebase.denom / (Float64)theTimebase.numer;
}

static void A1962Audio_StoreAtomicSampleRate(double inRate)
{
    uint64_t theBits = 0;
    memcpy(&theBits, &inRate, sizeof(theBits));
    __atomic_store_n(&gA1962AtomicSampleRateBits, theBits, __ATOMIC_RELEASE);
}

/* The two ends of the volume curve:  a scalar of 1 is 0 dB and a scalar of 0
   is the floor.  The device reports this curve through the two conversion
   properties, so the value a client converts is the value it reads back. */
static Float32 A1962Audio_ScalarToDecibels(Float32 inScalar)
{
    if (!(inScalar > 0.0f)) { return kA1962VolumeDecibelsMinimum; }
    const Float32 theDecibels = 20.0f * log10f(inScalar);
    if (theDecibels < kA1962VolumeDecibelsMinimum) { return kA1962VolumeDecibelsMinimum; }
    if (theDecibels > kA1962VolumeDecibelsMaximum) { return kA1962VolumeDecibelsMaximum; }
    return theDecibels;
}

static Float32 A1962Audio_DecibelsToScalar(Float32 inDecibels)
{
    if (inDecibels <= kA1962VolumeDecibelsMinimum) { return 0.0f; }
    if (inDecibels >= kA1962VolumeDecibelsMaximum) { return 1.0f; }
    return powf(10.0f, inDecibels / 20.0f);
}

/* Single producer (the thread that handles the property set) and single
   consumer (the IO thread).  Both indices only ever grow. */
static float gA1962RingBuffer[kA1962RingBufferFrames];
static uint64_t gA1962WriteIndex = 0;
static uint64_t gA1962ReadIndex = 0;

static uint64_t gA1962StatPushedFrames = 0;
static uint64_t gA1962StatDroppedFrames = 0;
static uint64_t gA1962StatReadFrames = 0;
static uint64_t gA1962StatUnderrunFrames = 0;
static uint64_t gA1962StatUnderrunCount = 0;
static uint64_t gA1962StatStaleSkippedFrames = 0;
static uint64_t gA1962StatPushCount = 0;
static uint64_t gA1962StatClearCount = 0;
static uint64_t gA1962StatParseFailures = 0;
static uint64_t gA1962StatReadOperations = 0;

/* ------------------------------------------------------------------------ */
/* ring buffer                                                              */
/* ------------------------------------------------------------------------ */

static ULONG A1962Audio_AddRef(void* inDriver);
static ULONG A1962Audio_Release(void* inDriver);

/* Copies frames out of a byte buffer that may not be aligned for Float32. */
static void A1962Audio_PushBytes(const UInt8* inBytes, uint64_t inFrameCount);


static void A1962Audio_ClearRingBuffer(void)
{
    const uint64_t theWriteIndex = __atomic_load_n(&gA1962WriteIndex, __ATOMIC_ACQUIRE);
    __atomic_store_n(&gA1962ReadIndex, theWriteIndex, __ATOMIC_RELEASE);
    __atomic_fetch_add(&gA1962StatClearCount, 1, __ATOMIC_RELAXED);
}

/* Returns the number of frames that were stored.

   When the buffer is full the frames that do not fit are dropped, which keeps
   the oldest audio.  That is bounded by the reader: whenever it is more than
   one second behind it skips to the most recent 20 ms, so the staleness a
   reader can ever observe is one second, not the length of the buffer. */
static uint64_t A1962Audio_PushFrames(const float* inFrames, uint64_t inFrameCount)
{
    if (inFrames == NULL || inFrameCount == 0) { return 0; }

    const uint64_t theWriteIndex = __atomic_load_n(&gA1962WriteIndex, __ATOMIC_RELAXED);
    const uint64_t theReadIndex = __atomic_load_n(&gA1962ReadIndex, __ATOMIC_ACQUIRE);
    const uint64_t theBuffered = theWriteIndex - theReadIndex;
    const uint64_t theFree = (theBuffered < kA1962RingBufferFrames)
                           ? (kA1962RingBufferFrames - theBuffered) : 0;

    uint64_t theToWrite = inFrameCount;
    if (theToWrite > theFree) {
        theToWrite = theFree;
        __atomic_fetch_add(&gA1962StatDroppedFrames, inFrameCount - theFree, __ATOMIC_RELAXED);
    }

    for (uint64_t theFrame = 0; theFrame < theToWrite; ++theFrame) {
        gA1962RingBuffer[(theWriteIndex + theFrame) & kA1962RingBufferMask] = inFrames[theFrame];
    }

    __atomic_store_n(&gA1962WriteIndex, theWriteIndex + theToWrite, __ATOMIC_RELEASE);
    __atomic_fetch_add(&gA1962StatPushedFrames, theToWrite, __ATOMIC_RELAXED);
    __atomic_fetch_add(&gA1962StatPushCount, 1, __ATOMIC_RELAXED);
    return theToWrite;
}

/* Copies up to inFrameCount mono frames and returns how many were real.
   Frames that are missing are left as silence. */
static uint64_t A1962Audio_ReadMonoFrames(float* outFrames, uint32_t inFrameCount)
{
    uint64_t theReadIndex = __atomic_load_n(&gA1962ReadIndex, __ATOMIC_RELAXED);
    const uint64_t theWriteIndex = __atomic_load_n(&gA1962WriteIndex, __ATOMIC_ACQUIRE);

    if (theWriteIndex < theReadIndex) {
        memset(outFrames, 0, sizeof(float) * inFrameCount);
        return 0;
    }

    uint64_t theAvailable = theWriteIndex - theReadIndex;

    /* Nobody was listening:  skip ahead instead of replaying old audio. */
    const double theRate = A1962Audio_LoadAtomicSampleRate();
    const uint64_t theStaleLimit = (uint64_t)(theRate * kA1962StaleSeconds);
    const uint64_t theStaleKeep = (uint64_t)(theRate * kA1962StaleKeepSeconds);
    if (theAvailable > theStaleLimit && theStaleKeep < theAvailable) {
        const uint64_t theSkip = theAvailable - theStaleKeep;
        theReadIndex += theSkip;
        theAvailable = theStaleKeep;
        __atomic_fetch_add(&gA1962StatStaleSkippedFrames, theSkip, __ATOMIC_RELAXED);
        uint64_t theExpected = theReadIndex - theSkip;
        __atomic_compare_exchange_n(&gA1962ReadIndex, &theExpected, theReadIndex, false,
                                    __ATOMIC_RELEASE, __ATOMIC_RELAXED);
    }

    const uint64_t theToRead = (inFrameCount < theAvailable) ? inFrameCount : theAvailable;
    for (uint64_t theFrame = 0; theFrame < theToRead; ++theFrame) {
        outFrames[theFrame] = gA1962RingBuffer[(theReadIndex + theFrame) & kA1962RingBufferMask];
    }
    if (theToRead < inFrameCount) {
        memset(outFrames + theToRead, 0, sizeof(float) * (inFrameCount - theToRead));
    }

    /* A clear issued while this read was in flight wins:  the compare and
       swap fails and the newer read index stays. */
    uint64_t theExpected = theReadIndex;
    __atomic_compare_exchange_n(&gA1962ReadIndex, &theExpected, theReadIndex + theToRead, false,
                                __ATOMIC_RELEASE, __ATOMIC_RELAXED);
    return theToRead;
}

static void A1962Audio_PushBytes(const UInt8* inBytes, uint64_t inFrameCount)
{
    float theChunk[kA1962ReadChunkFrames];
    const UInt8* theSource = inBytes;
    uint64_t theRemaining = inFrameCount;

    while (theRemaining > 0) {
        const uint64_t theCount = (theRemaining < kA1962ReadChunkFrames)
                                ? theRemaining : kA1962ReadChunkFrames;
        memcpy(theChunk, theSource, (size_t)(theCount * sizeof(float)));
        A1962Audio_PushFrames(theChunk, theCount);
        theSource += theCount * sizeof(float);
        theRemaining -= theCount;
    }
}

/* Fills an interleaved buffer of inFrameCount frames and inChannelCount
   channels, duplicating every mono frame into each channel. */
static void A1962Audio_ReadInterleavedFrames(float* outFrames, uint32_t inFrameCount,
                                             uint32_t inChannelCount)
{
    float theMono[kA1962ReadChunkFrames];
    float* theOut = outFrames;
    uint64_t theRead = 0;
    uint32_t theRemaining = inFrameCount;

    while (theRemaining > 0) {
        const uint32_t theChunk = (theRemaining < kA1962ReadChunkFrames)
                                ? theRemaining : kA1962ReadChunkFrames;
        theRead += A1962Audio_ReadMonoFrames(theMono, theChunk);
        for (uint32_t theFrame = 0; theFrame < theChunk; ++theFrame) {
            const float theValue = theMono[theFrame];
            for (uint32_t theChannel = 0; theChannel < inChannelCount; ++theChannel) {
                *theOut++ = theValue;
            }
        }
        theRemaining -= theChunk;
    }

    __atomic_fetch_add(&gA1962StatReadFrames, theRead, __ATOMIC_RELAXED);
    if (theRead < inFrameCount) {
        __atomic_fetch_add(&gA1962StatUnderrunFrames, inFrameCount - theRead, __ATOMIC_RELAXED);
        __atomic_fetch_add(&gA1962StatUnderrunCount, 1, __ATOMIC_RELAXED);
    }
}

/* ------------------------------------------------------------------------ */
/* small helpers                                                            */
/* ------------------------------------------------------------------------ */

static void A1962Audio_FillStreamFormat(AudioStreamBasicDescription* outFormat, Float64 inSampleRate)
{
    memset(outFormat, 0, sizeof(*outFormat));
    outFormat->mSampleRate = inSampleRate;
    outFormat->mFormatID = kAudioFormatLinearPCM;
    outFormat->mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                            | kAudioFormatFlagsNativeEndian;
    outFormat->mBytesPerPacket = (UInt32)(sizeof(float) * kA1962ChannelCount);
    outFormat->mFramesPerPacket = 1;
    outFormat->mBytesPerFrame = (UInt32)(sizeof(float) * kA1962ChannelCount);
    outFormat->mChannelsPerFrame = kA1962ChannelCount;
    outFormat->mBitsPerChannel = (UInt32)(8 * sizeof(float));
}

static Boolean A1962Audio_IsKnownSampleRate(Float64 inSampleRate)
{
    for (UInt32 theIndex = 0; theIndex < kA1962SampleRateCount; ++theIndex) {
        if (kA1962SampleRates[theIndex] == inSampleRate) { return true; }
    }
    return false;
}

static void A1962Audio_SetUInt64(CFMutableDictionaryRef inDictionary, CFStringRef inKey, uint64_t inValue)
{
    long long theValue = (long long)inValue;
    CFNumberRef theNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberLongLongType, &theValue);
    if (theNumber != NULL) {
        CFDictionarySetValue(inDictionary, inKey, theNumber);
        CFRelease(theNumber);
    }
}

static void A1962Audio_SetDouble(CFMutableDictionaryRef inDictionary, CFStringRef inKey, double inValue)
{
    CFNumberRef theNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberDoubleType, &inValue);
    if (theNumber != NULL) {
        CFDictionarySetValue(inDictionary, inKey, theNumber);
        CFRelease(theNumber);
    }
}

/* A snapshot of the counters as a property list. */
static CFPropertyListRef A1962Audio_CopyStatistics(void)
{
    CFMutableDictionaryRef theStatistics = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                                     &kCFTypeDictionaryKeyCallBacks,
                                                                     &kCFTypeDictionaryValueCallBacks);
    if (theStatistics == NULL) { return NULL; }

    const uint64_t theWriteIndex = __atomic_load_n(&gA1962WriteIndex, __ATOMIC_ACQUIRE);
    const uint64_t theReadIndex = __atomic_load_n(&gA1962ReadIndex, __ATOMIC_ACQUIRE);
    const uint64_t theBuffered = (theWriteIndex >= theReadIndex) ? (theWriteIndex - theReadIndex) : 0;

    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyPushedFrames),
                         __atomic_load_n(&gA1962StatPushedFrames, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyDroppedFrames),
                         __atomic_load_n(&gA1962StatDroppedFrames, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyReadFrames),
                         __atomic_load_n(&gA1962StatReadFrames, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyUnderrunFrames),
                         __atomic_load_n(&gA1962StatUnderrunFrames, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyUnderrunCount),
                         __atomic_load_n(&gA1962StatUnderrunCount, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyStaleSkippedFrames),
                         __atomic_load_n(&gA1962StatStaleSkippedFrames, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyPushCount),
                         __atomic_load_n(&gA1962StatPushCount, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyClearCount),
                         __atomic_load_n(&gA1962StatClearCount, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyParseFailures),
                         __atomic_load_n(&gA1962StatParseFailures, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyBufferedFrames), theBuffered);
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyReadOperations),
                         __atomic_load_n(&gA1962StatReadOperations, __ATOMIC_RELAXED));
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyChannelCount), kA1962ChannelCount);

    pthread_mutex_lock(&gA1962Mutex);
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyClientCount), gA1962ClientCount);
    A1962Audio_SetUInt64(theStatistics, CFSTR(kA1962StatKeyRunningClients), gA1962RunningClientCount);
    A1962Audio_SetDouble(theStatistics, CFSTR(kA1962StatKeyNominalSampleRate), gA1962NominalSampleRate);
    pthread_mutex_unlock(&gA1962Mutex);

    return theStatistics;
}

/* Consumes one payload:  an empty CFData clears the ring buffer, anything else
   has to be whole Float32 frames. */
static OSStatus A1962Audio_ConsumePayload(CFDataRef inPayload)
{
    const CFIndex theLength = CFDataGetLength(inPayload);
    if (theLength == 0) {
        A1962Audio_ClearRingBuffer();
        return kAudioHardwareNoError;
    }
    if ((theLength % (CFIndex)sizeof(float)) != 0) {
        __atomic_fetch_add(&gA1962StatParseFailures, 1, __ATOMIC_RELAXED);
        return kAudioHardwareBadPropertySizeError;
    }
    A1962Audio_PushBytes(CFDataGetBytePtr(inPayload),
                         (uint64_t)(theLength / (CFIndex)sizeof(float)));
    return kAudioHardwareNoError;
}

/* Handles one write of the push property.

   The property is declared as a CFPropertyList, so the host hands over a
   CFPropertyListRef - a CFData of mono Float32 frames, or an empty CFData to
   clear the buffer - and that reference is borrowed:  the host releases it
   after the call.  Serialized property list bytes and raw Float32 frames are
   still accepted, in case a host ever marshals differently. */
static OSStatus A1962Audio_HandlePushAudio(UInt32 inDataSize, const void* inData)
{
    if (inData == NULL || inDataSize == 0) {
        A1962Audio_ClearRingBuffer();
        return kAudioHardwareNoError;
    }

    if (inDataSize == sizeof(CFPropertyListRef)) {
        CFPropertyListRef thePropertyList = *(CFPropertyListRef*)inData;
        if (thePropertyList == NULL) {
            A1962Audio_ClearRingBuffer();
            return kAudioHardwareNoError;
        }
        if (CFGetTypeID(thePropertyList) != CFDataGetTypeID()) {
            __atomic_fetch_add(&gA1962StatParseFailures, 1, __ATOMIC_RELAXED);
            return kAudioHardwareBadPropertySizeError;
        }
        return A1962Audio_ConsumePayload((CFDataRef)thePropertyList);
    }

    CFDataRef theBytes = CFDataCreate(kCFAllocatorDefault, (const UInt8*)inData, (CFIndex)inDataSize);
    if (theBytes == NULL) { return kAudioHardwareUnspecifiedError; }

    CFPropertyListRef thePropertyList = CFPropertyListCreateWithData(kCFAllocatorDefault, theBytes,
                                                                     kCFPropertyListImmutable, NULL, NULL);
    CFRelease(theBytes);

    if (thePropertyList != NULL) {
        OSStatus theAnswer = kAudioHardwareBadPropertySizeError;
        if (CFGetTypeID(thePropertyList) == CFDataGetTypeID()) {
            theAnswer = A1962Audio_ConsumePayload((CFDataRef)thePropertyList);
        } else {
            __atomic_fetch_add(&gA1962StatParseFailures, 1, __ATOMIC_RELAXED);
        }
        CFRelease(thePropertyList);
        return theAnswer;
    }

    /* Not a property list:  accept raw Float32 frames. */
    if ((inDataSize % (UInt32)sizeof(float)) == 0) {
        A1962Audio_PushBytes((const UInt8*)inData, inDataSize / (UInt32)sizeof(float));
        return kAudioHardwareNoError;
    }

    __atomic_fetch_add(&gA1962StatParseFailures, 1, __ATOMIC_RELAXED);
    const uint64_t theFailures = __atomic_load_n(&gA1962StatParseFailures, __ATOMIC_RELAXED);
    if (theFailures <= 8) {
        syslog(LOG_NOTICE, "push property of %u bytes could not be parsed", (unsigned)inDataSize);
    }
    return kAudioHardwareBadPropertySizeError;
}

/* ------------------------------------------------------------------------ */
/* property access                                                          */
/* ------------------------------------------------------------------------ */

#define A1962_RETURN_SIZE(theSize)                                            \
    do {                                                                       \
        *outDataSize = (UInt32)(theSize);                                      \
        return kAudioHardwareNoError;                                          \
    } while (0)

#define A1962_NEED(theSize)                                                    \
    do {                                                                       \
        if (inDataSize < (UInt32)(theSize)) { return kAudioHardwareBadPropertySizeError; } \
    } while (0)

static OSStatus A1962Audio_PlugInProperty(const AudioObjectPropertyAddress* inAddress,
                                          UInt32 inQualifierDataSize, const void* inQualifierData,
                                          UInt32 inDataSize, UInt32* outDataSize, void* outData,
                                          Boolean inSizeOnly)
{
    switch (inAddress->mSelector) {
    case kAudioObjectPropertyClass:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kAudioPlugInClassID;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioPlugInPropertyClockDeviceList:
        *outDataSize = 0;
        return kAudioHardwareNoError;

    case kAudioObjectPropertyName:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962PlugInName));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyManufacturer:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962DeviceManufacturer));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioObjectID)); }
        A1962_NEED(sizeof(AudioObjectID));
        *(AudioObjectID*)outData = kA1962ObjectID_Device;
        *outDataSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;

    case kAudioPlugInPropertyBoxList:
    case kAudioObjectPropertyCustomPropertyInfoList:
        *outDataSize = 0;
        return kAudioHardwareNoError;

    case kAudioPlugInPropertyTranslateUIDToDevice: {
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioObjectID)); }
        A1962_NEED(sizeof(AudioObjectID));
        AudioObjectID theDevice = kAudioObjectUnknown;
        if (inQualifierDataSize == sizeof(CFStringRef) && inQualifierData != NULL) {
            CFStringRef theUID = *(const CFStringRef*)inQualifierData;
            if (theUID != NULL
                && CFStringCompare(theUID, CFSTR(kA1962DeviceUID), 0) == kCFCompareEqualTo) {
                theDevice = kA1962ObjectID_Device;
            }
        }
        *(AudioObjectID*)outData = theDevice;
        *outDataSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }

    case kAudioPlugInPropertyTranslateUIDToBox:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioObjectID)); }
        A1962_NEED(sizeof(AudioObjectID));
        *(AudioObjectID*)outData = kAudioObjectUnknown;
        *outDataSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;

    case kAudioPlugInPropertyResourceBundle:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(""));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

/*
   The stream configuration of the device is answered here, and so are
   kAudioDevicePropertyZeroTimeStampPeriod, kAudioStreamPropertyIsActive and the
   two "available formats" properties of the stream.  Its selector is spelled
   out as kA1962PropertyStreamConfiguration because AudioServerPlugIn.h does
   not declare it.

   An earlier version left the stream configuration out on the assumption that
   the HAL computes it.  That was wrong.  With the plug-in installed, coreaudiod
   logged

       HALS_UCRemotePlugIn::ObjectGetPropertyData: failed: [...], Error: 2003332927
       HALS_PlugIn.cpp:1518  Caught exception trying to add device

   2003332927 is 'who?', kAudioHardwareUnknownPropertyError, and the device never
   appeared.  Both plug-ins that do work on this machine answer it:  the driver
   of the original application with one buffer of 2 channels and 1536 bytes,
   BlackHole 2ch with 2 channels and 4096 bytes.

   The plug-in has no clock of its own (GetZeroTimeStamp answers
   kAudioHardwareUnsupportedOperationError), so the host drives the timing and
   the period below is what it schedules on.
*/
static OSStatus A1962Audio_DeviceProperty(const AudioObjectPropertyAddress* inAddress,
                                          UInt32 inDataSize, UInt32* outDataSize, void* outData,
                                          Boolean inSizeOnly)
{
    const Boolean theIsInputScope = (inAddress->mScope == kAudioObjectPropertyScopeInput);
    const Boolean theIsOutputScope = (inAddress->mScope == kAudioObjectPropertyScopeOutput);

    switch (inAddress->mSelector) {
    case kAudioObjectPropertyClass:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kAudioDeviceClassID;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    /* Both drivers that work on this machine answer these two per scope and
       leave the global scope unanswered; the host asks for the output scope
       while it is adding the device. */
    case kAudioDevicePropertySafetyOffset:
    case kAudioDevicePropertyLatency:
        if (!theIsInputScope && !theIsOutputScope) {
            return kAudioHardwareUnknownPropertyError;
        }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        *(Float32*)outData = 0.0f;
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyName:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962DeviceName));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyManufacturer:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962DeviceManufacturer));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyDeviceUID:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962DeviceUID));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyModelUID:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962ModelUID));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyTransportType:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kA1962DeviceTransportType;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyClockDomain:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = 0;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyDeviceIsAlive:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = 1;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyDeviceIsRunning: {
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        pthread_mutex_lock(&gA1962Mutex);
        const UInt32 theIsRunning = (gA1962RunningClientCount > 0) ? 1 : 0;
        pthread_mutex_unlock(&gA1962Mutex);
        *(UInt32*)outData = theIsRunning;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;
    }

    case kAudioDevicePropertyIsHidden:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = 0;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyRelatedDevices:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioObjectID)); }
        A1962_NEED(sizeof(AudioObjectID));
        *(AudioObjectID*)outData = kA1962ObjectID_Device;
        *outDataSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyOwnedObjects: {
        /* The stream and the two controls of the input.  The driver of the
           original application answers the same three objects on every scope,
           and the host asks for the global one while it adds the device. */
        const UInt32 theCount = 3;
        if (inSizeOnly) { A1962_RETURN_SIZE(theCount * sizeof(AudioObjectID)); }
        A1962_NEED(theCount * sizeof(AudioObjectID));
        ((AudioObjectID*)outData)[0] = kA1962ObjectID_StreamInput;
        ((AudioObjectID*)outData)[1] = kA1962ObjectID_ControlVolume;
        ((AudioObjectID*)outData)[2] = kA1962ObjectID_ControlMute;
        *outDataSize = theCount * sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }

    case kAudioDevicePropertyStreams: {
        const UInt32 theCount = theIsOutputScope ? 0 : 1;
        if (inSizeOnly) { A1962_RETURN_SIZE(theCount * sizeof(AudioObjectID)); }
        if (theCount == 0) { *outDataSize = 0; return kAudioHardwareNoError; }
        A1962_NEED(sizeof(AudioObjectID));
        *(AudioObjectID*)outData = kA1962ObjectID_StreamInput;
        *outDataSize = sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }

    case kAudioObjectPropertyControlList: {
        const UInt32 theCount = 2;
        if (inSizeOnly) { A1962_RETURN_SIZE(theCount * sizeof(AudioObjectID)); }
        A1962_NEED(theCount * sizeof(AudioObjectID));
        ((AudioObjectID*)outData)[0] = kA1962ObjectID_ControlVolume;
        ((AudioObjectID*)outData)[1] = kA1962ObjectID_ControlMute;
        *outDataSize = theCount * sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }

    /* The input volume and mute.  They are answered on the input scope only,
       the way the built in microphone and the driver of the original
       application answer them; the plug-in headers do not declare these
       selectors, so they are spelled out. */
    case 'volm':
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        pthread_mutex_lock(&gA1962Mutex);
        *(Float32*)outData = gA1962InputVolumeScalar;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case 'vold':
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        pthread_mutex_lock(&gA1962Mutex);
        *(Float32*)outData = gA1962InputVolumeDecibels;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case 'vdb#':
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioValueRange)); }
        A1962_NEED(sizeof(AudioValueRange));
        ((AudioValueRange*)outData)->mMinimum = kA1962VolumeDecibelsMinimum;
        ((AudioValueRange*)outData)->mMaximum = kA1962VolumeDecibelsMaximum;
        *outDataSize = sizeof(AudioValueRange);
        return kAudioHardwareNoError;

    /* The two conversion properties carry the value to convert in the buffer
       they hand over and take the converted value back out of it, the way the
       built in microphone does it. */
    case 'v2db':
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        *(Float32*)outData = A1962Audio_ScalarToDecibels(*(const Float32*)outData);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case 'db2v':
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        *(Float32*)outData = A1962Audio_DecibelsToScalar(*(const Float32*)outData);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case 'mute':
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        pthread_mutex_lock(&gA1962Mutex);
        *(UInt32*)outData = gA1962InputMuted;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyPreferredChannelsForStereo: {
        if (!theIsInputScope) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(2 * sizeof(UInt32)); }
        A1962_NEED(2 * sizeof(UInt32));
        ((UInt32*)outData)[0] = 1;
        ((UInt32*)outData)[1] = 2;
        *outDataSize = 2 * sizeof(UInt32);
        return kAudioHardwareNoError;
    }

    case kAudioDevicePropertyNominalSampleRate:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float64)); }
        A1962_NEED(sizeof(Float64));
        pthread_mutex_lock(&gA1962Mutex);
        *(Float64*)outData = gA1962NominalSampleRate;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(Float64);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyAvailableNominalSampleRates:
        if (inSizeOnly) { A1962_RETURN_SIZE(kA1962SampleRateCount * sizeof(AudioValueRange)); }
        A1962_NEED(kA1962SampleRateCount * sizeof(AudioValueRange));
        for (UInt32 theIndex = 0; theIndex < kA1962SampleRateCount; ++theIndex) {
            AudioValueRange* theRange = ((AudioValueRange*)outData) + theIndex;
            theRange->mMinimum = kA1962SampleRates[theIndex];
            theRange->mMaximum = kA1962SampleRates[theIndex];
        }
        *outDataSize = kA1962SampleRateCount * sizeof(AudioValueRange);
        return kAudioHardwareNoError;

    case kAudioDevicePropertyZeroTimeStampPeriod:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kA1962IOBufferFrames;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kA1962PropertyStreamConfiguration: {
        const UInt32 theBufferCount = theIsOutputScope ? 0 : 1;
        const UInt32 theSize = (UInt32)offsetof(AudioBufferList, mBuffers)
                             + theBufferCount * (UInt32)sizeof(AudioBuffer);
        if (inSizeOnly) { A1962_RETURN_SIZE(theSize); }
        A1962_NEED(theSize);
        AudioBufferList* theList = (AudioBufferList*)outData;
        theList->mNumberBuffers = theBufferCount;
        if (theBufferCount > 0) {
            theList->mBuffers[0].mNumberChannels = kA1962ChannelCount;
            theList->mBuffers[0].mDataByteSize =
                kA1962IOBufferFrames * kA1962ChannelCount * (UInt32)sizeof(float);
            theList->mBuffers[0].mData = NULL;
        }
        *outDataSize = theSize;
        return kAudioHardwareNoError;
    }

    case kAudioObjectPropertyCustomPropertyInfoList: {
        const UInt32 theSize = 2 * (UInt32)sizeof(AudioServerPlugInCustomPropertyInfo);
        if (inSizeOnly) { A1962_RETURN_SIZE(theSize); }
        A1962_NEED(theSize);
        AudioServerPlugInCustomPropertyInfo* theInfo = (AudioServerPlugInCustomPropertyInfo*)outData;
        theInfo[0].mSelector = kA1962PropertyPushAudio;
        theInfo[0].mPropertyDataType = kAudioServerPlugInCustomPropertyDataTypeCFPropertyList;
        theInfo[0].mQualifierDataType = kAudioServerPlugInCustomPropertyDataTypeNone;
        theInfo[1].mSelector = kA1962PropertyStatistics;
        theInfo[1].mPropertyDataType = kAudioServerPlugInCustomPropertyDataTypeCFPropertyList;
        theInfo[1].mQualifierDataType = kAudioServerPlugInCustomPropertyDataTypeNone;
        *outDataSize = theSize;
        return kAudioHardwareNoError;
    }

    case kA1962PropertyStatistics: {
        /* A CFPropertyList custom property answers with a reference, and the
           host takes that reference over:  it releases it after marshalling.
           Measured against the driver of the original application, whose
           statistics property answers a read with an 8 byte reference that
           reads back as a CFDictionary. */
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFPropertyListRef)); }
        A1962_NEED(sizeof(CFPropertyListRef));
        CFPropertyListRef theStatistics = A1962Audio_CopyStatistics();
        if (theStatistics == NULL) { return kAudioHardwareUnspecifiedError; }
        *(CFPropertyListRef*)outData = theStatistics;
        *outDataSize = sizeof(CFPropertyListRef);
        return kAudioHardwareNoError;
    }

    case kA1962PropertyPushAudio:
        /* Write only, like the push property of the original driver, which
           refuses a read as well. */
        return kAudioHardwareUnknownPropertyError;

    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus A1962Audio_StreamProperty(const AudioObjectPropertyAddress* inAddress,
                                          UInt32 inDataSize, UInt32* outDataSize, void* outData,
                                          Boolean inSizeOnly)
{
    switch (inAddress->mSelector) {
    case kAudioObjectPropertyClass:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kAudioStreamClassID;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyName:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = CFRetain(CFSTR(kA1962StreamInputName));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyDirection:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = 1;   /* input */
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyTerminalType:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kAudioStreamTerminalTypeMicrophone;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyStartingChannel:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = 1;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyLatency:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        *(Float32*)outData = 0.0f;
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioStreamBasicDescription)); }
        A1962_NEED(sizeof(AudioStreamBasicDescription));
        A1962Audio_FillStreamFormat((AudioStreamBasicDescription*)outData,
                                    A1962Audio_LoadAtomicSampleRate());
        *outDataSize = sizeof(AudioStreamBasicDescription);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyIsActive:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = 1;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats: {
        const UInt32 theSize = kA1962SampleRateCount * (UInt32)sizeof(A1962StreamRangedDescription);
        if (inSizeOnly) { A1962_RETURN_SIZE(theSize); }
        A1962_NEED(theSize);
        A1962StreamRangedDescription* theDescriptions = (A1962StreamRangedDescription*)outData;
        for (UInt32 theIndex = 0; theIndex < kA1962SampleRateCount; ++theIndex) {
            A1962Audio_FillStreamFormat(&theDescriptions[theIndex].mFormat,
                                        kA1962SampleRates[theIndex]);
            theDescriptions[theIndex].mSampleRateRange.mMinimum = kA1962SampleRates[theIndex];
            theDescriptions[theIndex].mSampleRateRange.mMaximum = kA1962SampleRates[theIndex];
        }
        *outDataSize = theSize;
        return kAudioHardwareNoError;
    }

    case kAudioObjectPropertyOwnedObjects:
    case kAudioObjectPropertyControlList:
        *outDataSize = 0;
        return kAudioHardwareNoError;

    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

/* ------------------------------------------------------------------------ */
/* the two controls of the input                                             */
/* ------------------------------------------------------------------------ */

/* Stores one of the three volume values and tells the host what changed.
   The device properties and the properties of the two controls read and
   write the same three values. */
static OSStatus A1962Audio_StoreVolume(AudioObjectPropertySelector inSelector,
                                       UInt32 inDataSize, const void* inData)
{
    AudioObjectPropertyAddress theChanged[2];
    UInt32 theChangedCount = 0;

    switch (inSelector) {
    case 'volm':
    case kAudioLevelControlPropertyScalarValue: {
        if (inDataSize != sizeof(Float32) || inData == NULL) {
            return kAudioHardwareBadPropertySizeError;
        }
        Float32 theScalar = *(const Float32*)inData;
        if (!(theScalar > 0.0f)) { theScalar = 0.0f; }
        if (theScalar > 1.0f) { theScalar = 1.0f; }
        pthread_mutex_lock(&gA1962Mutex);
        gA1962InputVolumeScalar = theScalar;
        gA1962InputVolumeDecibels = A1962Audio_ScalarToDecibels(theScalar);
        pthread_mutex_unlock(&gA1962Mutex);
        theChanged[theChangedCount].mSelector = 'volm';
        theChanged[theChangedCount].mScope = kAudioObjectPropertyScopeInput;
        theChanged[theChangedCount].mElement = kAudioObjectPropertyElementMain;
        theChangedCount += 1;
        theChanged[theChangedCount].mSelector = 'vold';
        theChanged[theChangedCount].mScope = kAudioObjectPropertyScopeInput;
        theChanged[theChangedCount].mElement = kAudioObjectPropertyElementMain;
        theChangedCount += 1;
        break;
    }

    case 'vold':
    case kAudioLevelControlPropertyDecibelValue: {
        if (inDataSize != sizeof(Float32) || inData == NULL) {
            return kAudioHardwareBadPropertySizeError;
        }
        Float32 theDecibels = *(const Float32*)inData;
        if (theDecibels < kA1962VolumeDecibelsMinimum) { theDecibels = kA1962VolumeDecibelsMinimum; }
        if (theDecibels > kA1962VolumeDecibelsMaximum) { theDecibels = kA1962VolumeDecibelsMaximum; }
        pthread_mutex_lock(&gA1962Mutex);
        gA1962InputVolumeDecibels = theDecibels;
        gA1962InputVolumeScalar = A1962Audio_DecibelsToScalar(theDecibels);
        pthread_mutex_unlock(&gA1962Mutex);
        theChanged[theChangedCount].mSelector = 'volm';
        theChanged[theChangedCount].mScope = kAudioObjectPropertyScopeInput;
        theChanged[theChangedCount].mElement = kAudioObjectPropertyElementMain;
        theChangedCount += 1;
        theChanged[theChangedCount].mSelector = 'vold';
        theChanged[theChangedCount].mScope = kAudioObjectPropertyScopeInput;
        theChanged[theChangedCount].mElement = kAudioObjectPropertyElementMain;
        theChangedCount += 1;
        break;
    }

    case 'mute':
    case kAudioBooleanControlPropertyValue: {
        if (inDataSize != sizeof(UInt32) || inData == NULL) {
            return kAudioHardwareBadPropertySizeError;
        }
        const UInt32 theMuted = (*(const UInt32*)inData != 0) ? 1 : 0;
        pthread_mutex_lock(&gA1962Mutex);
        gA1962InputMuted = theMuted;
        pthread_mutex_unlock(&gA1962Mutex);
        theChanged[theChangedCount].mSelector = 'mute';
        theChanged[theChangedCount].mScope = kAudioObjectPropertyScopeInput;
        theChanged[theChangedCount].mElement = kAudioObjectPropertyElementMain;
        theChangedCount += 1;
        break;
    }

    default:
        return kAudioHardwareUnknownPropertyError;
    }

    pthread_mutex_lock(&gA1962Mutex);
    AudioServerPlugInHostRef theHost = gA1962Host;
    pthread_mutex_unlock(&gA1962Mutex);
    if (theHost != NULL && theHost->PropertiesChanged != NULL) {
        theHost->PropertiesChanged(theHost, kA1962ObjectID_Device, theChangedCount, theChanged);
    }
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_ControlProperty(AudioObjectID inObjectID,
                                           const AudioObjectPropertyAddress* inAddress,
                                           UInt32 inDataSize, UInt32* outDataSize, void* outData,
                                           Boolean inSizeOnly)
{
    const Boolean theIsVolume = (inObjectID == kA1962ObjectID_ControlVolume);

    switch (inAddress->mSelector) {
    case kAudioObjectPropertyClass:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = theIsVolume ? kAudioVolumeControlClassID : kAudioMuteControlClassID;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    /* The host asks a control for its base class as well, and drops the
       control when the answer is missing. */
    case kAudioObjectPropertyBaseClass:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = theIsVolume ? kAudioLevelControlClassID : kAudioBooleanControlClassID;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioObjectPropertyName: {
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(CFStringRef)); }
        A1962_NEED(sizeof(CFStringRef));
        *(CFStringRef*)outData = theIsVolume ? CFRetain(CFSTR(kA1962VolumeControlName))
                                             : CFRetain(CFSTR(kA1962MuteControlName));
        *outDataSize = sizeof(CFStringRef);
        return kAudioHardwareNoError;
    }

    case kAudioObjectPropertyOwnedObjects:
    case kAudioObjectPropertyControlList:
        *outDataSize = 0;
        return kAudioHardwareNoError;

    case kAudioControlPropertyScope:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kAudioObjectPropertyScopeInput;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioControlPropertyElement:
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        *(UInt32*)outData = kAudioObjectPropertyElementMain;
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    case kAudioLevelControlPropertyScalarValue:
        if (!theIsVolume) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        pthread_mutex_lock(&gA1962Mutex);
        *(Float32*)outData = gA1962InputVolumeScalar;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case kAudioLevelControlPropertyDecibelValue:
        if (!theIsVolume) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        pthread_mutex_lock(&gA1962Mutex);
        *(Float32*)outData = gA1962InputVolumeDecibels;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case kAudioLevelControlPropertyDecibelRange:
        if (!theIsVolume) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(AudioValueRange)); }
        A1962_NEED(sizeof(AudioValueRange));
        ((AudioValueRange*)outData)->mMinimum = kA1962VolumeDecibelsMinimum;
        ((AudioValueRange*)outData)->mMaximum = kA1962VolumeDecibelsMaximum;
        *outDataSize = sizeof(AudioValueRange);
        return kAudioHardwareNoError;

    case kAudioLevelControlPropertyConvertScalarToDecibels:
        if (!theIsVolume) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        *(Float32*)outData = A1962Audio_ScalarToDecibels(*(const Float32*)outData);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case kAudioLevelControlPropertyConvertDecibelsToScalar:
        if (!theIsVolume) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(Float32)); }
        A1962_NEED(sizeof(Float32));
        *(Float32*)outData = A1962Audio_DecibelsToScalar(*(const Float32*)outData);
        *outDataSize = sizeof(Float32);
        return kAudioHardwareNoError;

    case kAudioBooleanControlPropertyValue:
        if (theIsVolume) { return kAudioHardwareUnknownPropertyError; }
        if (inSizeOnly) { A1962_RETURN_SIZE(sizeof(UInt32)); }
        A1962_NEED(sizeof(UInt32));
        pthread_mutex_lock(&gA1962Mutex);
        *(UInt32*)outData = gA1962InputMuted;
        pthread_mutex_unlock(&gA1962Mutex);
        *outDataSize = sizeof(UInt32);
        return kAudioHardwareNoError;

    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

/* Four character codes are logged as text; whatever is not printable is shown
   as a dot so the line stays readable. */
static void A1962Audio_FourCC(UInt32 inValue, char outText[5])
{
    for (UInt32 theByte = 0; theByte < 4; ++theByte) {
        const UInt32 theValue = (inValue >> (24 - 8 * theByte)) & 0xFF;
        outText[theByte] = (theValue >= 0x20 && theValue < 0x7F) ? (char)theValue : '.';
    }
    outText[4] = 0;
}

/* The host refuses to add the device when a property it asks for is missing,
   and the line it logs does not name the property.  These lines do; they stop
   after a while so that a busy client cannot flood the log. */
static void A1962Audio_NoteFailedProperty(AudioObjectID inObjectID,
                                          const AudioObjectPropertyAddress* inAddress,
                                          Boolean inSizeOnly, OSStatus inStatus)
{
    static UInt32 theCount = 0;
    const UInt32 theIndex = __atomic_fetch_add(&theCount, 1, __ATOMIC_RELAXED);
    if (theIndex >= 64) { return; }

    char theSelector[5];
    char theScope[5];
    A1962Audio_FourCC(inAddress->mSelector, theSelector);
    A1962Audio_FourCC(inAddress->mScope, theScope);
    syslog(LOG_NOTICE, "property not answered: object %u selector %s scope %s element %u "
                       "size-only %d status %d",
           (unsigned)inObjectID, theSelector, theScope, (unsigned)inAddress->mElement,
           (int)inSizeOnly, (int)inStatus);
}

static OSStatus A1962Audio_ObjectProperty(AudioObjectID inObjectID,
                                          const AudioObjectPropertyAddress* inAddress,
                                          UInt32 inQualifierDataSize, const void* inQualifierData,
                                          UInt32 inDataSize, UInt32* outDataSize, void* outData,
                                          Boolean inSizeOnly)
{
    if (inAddress == NULL || outDataSize == NULL) { return kAudioHardwareIllegalOperationError; }
    if (!inSizeOnly && outData == NULL) { return kAudioHardwareIllegalOperationError; }

    OSStatus theStatus = kAudioHardwareBadObjectError;
    switch (inObjectID) {
    case kA1962ObjectID_PlugIn:
        theStatus = A1962Audio_PlugInProperty(inAddress, inQualifierDataSize, inQualifierData,
                                              inDataSize, outDataSize, outData, inSizeOnly);
        break;
    case kA1962ObjectID_Device:
        theStatus = A1962Audio_DeviceProperty(inAddress, inDataSize, outDataSize, outData, inSizeOnly);
        break;
    case kA1962ObjectID_StreamInput:
        theStatus = A1962Audio_StreamProperty(inAddress, inDataSize, outDataSize, outData, inSizeOnly);
        break;
    case kA1962ObjectID_ControlVolume:
    case kA1962ObjectID_ControlMute:
        theStatus = A1962Audio_ControlProperty(inObjectID, inAddress, inDataSize, outDataSize,
                                               outData, inSizeOnly);
        break;
    default:
        break;
    }

    if (theStatus == kAudioHardwareUnknownPropertyError
        || theStatus == kAudioHardwareBadObjectError) {
        A1962Audio_NoteFailedProperty(inObjectID, inAddress, inSizeOnly, theStatus);
    }
    return theStatus;
}

static Boolean A1962Audio_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                      pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress)
{
    UInt32 theSize = 0;
    if (inAddress == NULL) { return false; }

    /* Every property the object answers is also reachable through the size
       query, which keeps HasProperty and GetPropertyData consistent. */
    switch (inObjectID) {
    case kA1962ObjectID_PlugIn:
    case kA1962ObjectID_Device:
    case kA1962ObjectID_StreamInput:
    case kA1962ObjectID_ControlVolume:
    case kA1962ObjectID_ControlMute:
        break;
    default:
        return false;
    }

    if (inAddress->mSelector == kA1962PropertyPushAudio
        || inAddress->mSelector == kA1962PropertyStatistics) {
        return (inObjectID == kA1962ObjectID_Device);
    }

    const OSStatus theStatus = A1962Audio_ObjectProperty(inObjectID, inAddress, 0, NULL,
                                                         0, &theSize, NULL, true);
    return (theStatus == kAudioHardwareNoError);
}

static OSStatus A1962Audio_IsPropertySettable(AudioServerPlugInDriverRef inDriver,
                                              AudioObjectID inObjectID, pid_t inClientProcessID,
                                              const AudioObjectPropertyAddress* inAddress,
                                              Boolean* outIsSettable)
{
    if (inAddress == NULL || outIsSettable == NULL) { return kAudioHardwareIllegalOperationError; }
    *outIsSettable = false;

    switch (inObjectID) {
    case kA1962ObjectID_PlugIn:
    case kA1962ObjectID_Device:
    case kA1962ObjectID_StreamInput:
    case kA1962ObjectID_ControlVolume:
    case kA1962ObjectID_ControlMute:
        break;
    default:
        return kAudioHardwareBadObjectError;
    }

    if (inObjectID == kA1962ObjectID_ControlVolume || inObjectID == kA1962ObjectID_ControlMute) {
        switch (inAddress->mSelector) {
        case kAudioLevelControlPropertyScalarValue:
        case kAudioLevelControlPropertyDecibelValue:
        case kAudioBooleanControlPropertyValue:
            *outIsSettable = true;
            return kAudioHardwareNoError;
        default:
            return kAudioHardwareNoError;
        }
    }

    if (inObjectID != kA1962ObjectID_Device) { return kAudioHardwareNoError; }

    switch (inAddress->mSelector) {
    case kA1962PropertyPushAudio:
    case kAudioDevicePropertyNominalSampleRate:
    case 'volm':
    case 'vold':
    case 'mute':
        *outIsSettable = true;
        return kAudioHardwareNoError;
    default:
        return kAudioHardwareNoError;
    }
}

static OSStatus A1962Audio_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver,
                                               AudioObjectID inObjectID, pid_t inClientProcessID,
                                               const AudioObjectPropertyAddress* inAddress,
                                               UInt32 inQualifierDataSize, const void* inQualifierData,
                                               UInt32* outDataSize)
{
    return A1962Audio_ObjectProperty(inObjectID, inAddress, inQualifierDataSize, inQualifierData,
                                     0, outDataSize, NULL, true);
}

static OSStatus A1962Audio_GetPropertyData(AudioServerPlugInDriverRef inDriver,
                                           AudioObjectID inObjectID, pid_t inClientProcessID,
                                           const AudioObjectPropertyAddress* inAddress,
                                           UInt32 inQualifierDataSize, const void* inQualifierData,
                                           UInt32 inDataSize, UInt32* outDataSize, void* outData)
{
    return A1962Audio_ObjectProperty(inObjectID, inAddress, inQualifierDataSize, inQualifierData,
                                     inDataSize, outDataSize, outData, false);
}

static OSStatus A1962Audio_SetPropertyData(AudioServerPlugInDriverRef inDriver,
                                           AudioObjectID inObjectID, pid_t inClientProcessID,
                                           const AudioObjectPropertyAddress* inAddress,
                                           UInt32 inQualifierDataSize, const void* inQualifierData,
                                           UInt32 inDataSize, const void* inData)
{
    if (inAddress == NULL) { return kAudioHardwareIllegalOperationError; }
    if (inObjectID == kA1962ObjectID_ControlVolume || inObjectID == kA1962ObjectID_ControlMute) {
        return A1962Audio_StoreVolume(inAddress->mSelector, inDataSize, inData);
    }
    if (inObjectID != kA1962ObjectID_Device) {
        return (inObjectID == kA1962ObjectID_PlugIn || inObjectID == kA1962ObjectID_StreamInput)
             ? kAudioHardwareUnknownPropertyError : kAudioHardwareBadObjectError;
    }

    switch (inAddress->mSelector) {
    case kA1962PropertyPushAudio:
        return A1962Audio_HandlePushAudio(inDataSize, inData);

    case 'volm':
    case 'vold':
    case 'mute':
        if (inAddress->mScope != kAudioObjectPropertyScopeInput) {
            return kAudioHardwareUnknownPropertyError;
        }
        return A1962Audio_StoreVolume(inAddress->mSelector, inDataSize, inData);

    case kAudioDevicePropertyNominalSampleRate: {
        if (inDataSize != sizeof(Float64) || inData == NULL) {
            return kAudioHardwareBadPropertySizeError;
        }
        const Float64 theRequestedRate = *(const Float64*)inData;
        if (!A1962Audio_IsKnownSampleRate(theRequestedRate)) {
            return kAudioHardwareUnsupportedOperationError;
        }

        pthread_mutex_lock(&gA1962Mutex);
        gA1962PendingSampleRate = theRequestedRate;
        gA1962RateChangePending = true;
        AudioServerPlugInHostRef theHost = gA1962Host;
        pthread_mutex_unlock(&gA1962Mutex);

        if (theHost == NULL || theHost->RequestDeviceConfigurationChange == NULL) {
            /* No host to ask:  apply the change directly. */
            pthread_mutex_lock(&gA1962Mutex);
            gA1962NominalSampleRate = theRequestedRate;
            gA1962RateChangePending = false;
            A1962Audio_StoreAtomicSampleRate((double)theRequestedRate);
            pthread_mutex_unlock(&gA1962Mutex);
            A1962Audio_ClearRingBuffer();
            return kAudioHardwareNoError;
        }

        /* The rate affects IO, so the host has to stop IO and come back
           through PerformDeviceConfigurationChange before it may change. */
        return theHost->RequestDeviceConfigurationChange(theHost, kA1962ObjectID_Device,
                                                         kA1962ChangeActionSampleRate,
                                                         &gA1962PendingSampleRate);
    }

    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

/* ------------------------------------------------------------------------ */
/* basic operations                                                         */
/* ------------------------------------------------------------------------ */

static HRESULT A1962Audio_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface)
{
    if (outInterface == NULL) { return kAudioHardwareBadObjectError; }

    CFUUIDRef theRequestedUUID = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (theRequestedUUID == NULL) { return kAudioHardwareBadObjectError; }

    HRESULT theAnswer = E_NOINTERFACE;
    if (CFEqual(theRequestedUUID, kAudioServerPlugInDriverInterfaceUUID)
        || CFEqual(theRequestedUUID, IUnknownUUID)) {
        A1962Audio_AddRef(inDriver);
        *outInterface = inDriver;
        theAnswer = S_OK;
    }
    CFRelease(theRequestedUUID);
    return theAnswer;
}

static ULONG A1962Audio_AddRef(void* inDriver)
{
    __atomic_fetch_add(&gA1962RefCount, 1, __ATOMIC_RELAXED);
    return __atomic_load_n(&gA1962RefCount, __ATOMIC_RELAXED);
}

static ULONG A1962Audio_Release(void* inDriver)
{
    uint32_t theCount = __atomic_load_n(&gA1962RefCount, __ATOMIC_RELAXED);
    if (theCount > 0) { __atomic_fetch_sub(&gA1962RefCount, 1, __ATOMIC_RELAXED); }
    return __atomic_load_n(&gA1962RefCount, __ATOMIC_RELAXED);
}

static void A1962Audio_ResetState(void)
{
    pthread_mutex_lock(&gA1962Mutex);
    gA1962ClientCount = 0;
    gA1962RunningClientCount = 0;
    gA1962ZeroTimeStampCount = 0;
    gA1962AnchorHostTime = 0;
    gA1962NominalSampleRate = kA1962DefaultSampleRate;
    gA1962PendingSampleRate = 0.0;
    gA1962RateChangePending = false;
    gA1962InputVolumeScalar = 1.0f;
    gA1962InputVolumeDecibels = 0.0f;
    gA1962InputMuted = 0;
    A1962Audio_StoreAtomicSampleRate((double)kA1962DefaultSampleRate);
    pthread_mutex_unlock(&gA1962Mutex);

    __atomic_store_n(&gA1962WriteIndex, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&gA1962ReadIndex, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&gA1962StatPushedFrames, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatDroppedFrames, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatReadFrames, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatUnderrunFrames, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatUnderrunCount, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatStaleSkippedFrames, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatPushCount, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatClearCount, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatParseFailures, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&gA1962StatReadOperations, 0, __ATOMIC_RELAXED);
}

static OSStatus A1962Audio_Initialize(AudioServerPlugInDriverRef inDriver,
                                      AudioServerPlugInHostRef inHost)
{
    openlog(kA1962PlugInName, LOG_PID | LOG_NDELAY, LOG_USER);
    A1962Audio_ResetState();
    pthread_mutex_lock(&gA1962Mutex);
    gA1962Host = inHost;
    pthread_mutex_unlock(&gA1962Mutex);
    syslog(LOG_NOTICE, "initialized, device uid %s", kA1962DeviceUID);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_CreateDevice(AudioServerPlugInDriverRef inDriver,
                                        CFDictionaryRef inDescription,
                                        const AudioServerPlugInClientInfo* inClientInfo,
                                        AudioObjectID* outDeviceObjectID)
{
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus A1962Audio_DestroyDevice(AudioServerPlugInDriverRef inDriver,
                                         AudioObjectID inDeviceObjectID)
{
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus A1962Audio_AddDeviceClient(AudioServerPlugInDriverRef inDriver,
                                           AudioObjectID inDeviceObjectID,
                                           const AudioServerPlugInClientInfo* inClientInfo)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    pthread_mutex_lock(&gA1962Mutex);
    gA1962ClientCount += 1;
    pthread_mutex_unlock(&gA1962Mutex);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver,
                                              AudioObjectID inDeviceObjectID,
                                              const AudioServerPlugInClientInfo* inClientInfo)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    pthread_mutex_lock(&gA1962Mutex);
    if (gA1962ClientCount > 0) { gA1962ClientCount -= 1; }
    pthread_mutex_unlock(&gA1962Mutex);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                            AudioObjectID inDeviceObjectID,
                                                            UInt64 inChangeAction,
                                                            void* inChangeInfo)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    if (inChangeAction != kA1962ChangeActionSampleRate) {
        return kAudioHardwareUnsupportedOperationError;
    }

    pthread_mutex_lock(&gA1962Mutex);
    Float64 theNewRate = gA1962PendingSampleRate;
    if (inChangeInfo != NULL) { theNewRate = *(const Float64*)inChangeInfo; }
    if (!A1962Audio_IsKnownSampleRate(theNewRate)) {
        pthread_mutex_unlock(&gA1962Mutex);
        return kAudioHardwareUnsupportedOperationError;
    }
    gA1962NominalSampleRate = theNewRate;
    gA1962PendingSampleRate = 0.0;
    gA1962RateChangePending = false;
    A1962Audio_StoreAtomicSampleRate((double)theNewRate);
    pthread_mutex_unlock(&gA1962Mutex);

    /* Audio pushed at the old rate is meaningless now. */
    A1962Audio_ClearRingBuffer();
    syslog(LOG_NOTICE, "sample rate changed to %.0f", (double)theNewRate);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                          AudioObjectID inDeviceObjectID,
                                                          UInt64 inChangeAction,
                                                          void* inChangeInfo)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    pthread_mutex_lock(&gA1962Mutex);
    gA1962PendingSampleRate = 0.0;
    gA1962RateChangePending = false;
    pthread_mutex_unlock(&gA1962Mutex);
    return kAudioHardwareNoError;
}

/* ------------------------------------------------------------------------ */
/* IO                                                                       */
/* ------------------------------------------------------------------------ */

static OSStatus A1962Audio_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   UInt32 inClientID)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    pthread_mutex_lock(&gA1962Mutex);
    const UInt32 theWasRunning = gA1962RunningClientCount;
    gA1962RunningClientCount += 1;
    if (theWasRunning == 0) {
        /* A new timeline starts with the first client, the way the driver of
           the original application does it. */
        gA1962ZeroTimeStampCount = 0;
        gA1962AnchorHostTime = mach_absolute_time();
    }
    pthread_mutex_unlock(&gA1962Mutex);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  UInt32 inClientID)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    pthread_mutex_lock(&gA1962Mutex);
    if (gA1962RunningClientCount > 0) { gA1962RunningClientCount -= 1; }
    pthread_mutex_unlock(&gA1962Mutex);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver,
                                            AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                            Float64* outSampleTime, UInt64* outHostTime,
                                            UInt64* outSeed)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    if (outSampleTime == NULL || outHostTime == NULL || outSeed == NULL) {
        return kAudioHardwareIllegalOperationError;
    }

    /* Without a zero time stamp the host never sees the device's time run and
       gives up on starting the IO thread after about ten seconds, so this has
       to answer even though the device has no clock of its own:  the timeline
       follows the host clock, one period of kA1962IOBufferFrames frames at a
       time.  Same shape as the driver of the original application. */
    const Float64 theRate = A1962Audio_LoadAtomicSampleRate();
    const Float64 theTicksPerFrame = A1962Audio_HostTicksPerSecond()
                                   / ((theRate > 0.0) ? theRate : kA1962DefaultSampleRate);
    const Float64 theTicksPerPeriod = theTicksPerFrame * (Float64)kA1962IOBufferFrames;
    const uint64_t theNow = mach_absolute_time();

    pthread_mutex_lock(&gA1962Mutex);
    if (gA1962AnchorHostTime == 0) { gA1962AnchorHostTime = theNow; }

    uint64_t theCount = gA1962ZeroTimeStampCount;
    const uint64_t theAnchor = gA1962AnchorHostTime;
    const uint64_t theNextHostTime = theAnchor
        + (uint64_t)(theTicksPerPeriod * (Float64)(theCount + 1));
    if (theNextHostTime <= theNow) {
        theCount += 1;
        gA1962ZeroTimeStampCount = theCount;
    }

    *outSampleTime = (Float64)((double)theCount * (double)kA1962IOBufferFrames);
    *outHostTime = theAnchor + (uint64_t)(theTicksPerPeriod * (Float64)theCount);
    *outSeed = 1;
    pthread_mutex_unlock(&gA1962Mutex);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_WillDoIOOperation(AudioServerPlugInDriverRef inDriver,
                                             AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                             UInt32 inOperationID, Boolean* outWillDo,
                                             Boolean* outWillDoInPlace)
{
    if (outWillDo == NULL || outWillDoInPlace == NULL) { return kAudioHardwareIllegalOperationError; }

    /* No IO thread and no IO cycle of our own:  the host drives both. */
    Boolean theWillDo = false;
    Boolean theWillDoInPlace = false;
    if (inOperationID == kAudioServerPlugInIOOperationReadInput) {
        theWillDo = true;
        theWillDoInPlace = true;
    }

    *outWillDo = theWillDo;
    *outWillDoInPlace = theWillDoInPlace;
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_BeginIOOperation(AudioServerPlugInDriverRef inDriver,
                                            AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                            UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                            const AudioServerPlugInIOCycleInfo* inIOCycleInfo)
{
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_DoIOOperation(AudioServerPlugInDriverRef inDriver,
                                         AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID,
                                         UInt32 inClientID, UInt32 inOperationID,
                                         UInt32 inIOBufferFrameSize,
                                         const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
                                         void* ioMainBuffer, void* ioSecondaryBuffer)
{
    if (inDeviceObjectID != kA1962ObjectID_Device) { return kAudioHardwareBadObjectError; }
    if (inOperationID != kAudioServerPlugInIOOperationReadInput) {
        return kAudioHardwareUnsupportedOperationError;
    }
    if (inStreamObjectID != kA1962ObjectID_StreamInput) { return kAudioHardwareBadObjectError; }
    if (ioMainBuffer == NULL) { return kAudioHardwareIllegalOperationError; }

    A1962Audio_ReadInterleavedFrames((float*)ioMainBuffer, inIOBufferFrameSize, kA1962ChannelCount);
    __atomic_fetch_add(&gA1962StatReadOperations, 1, __ATOMIC_RELAXED);
    return kAudioHardwareNoError;
}

static OSStatus A1962Audio_EndIOOperation(AudioServerPlugInDriverRef inDriver,
                                          AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                          UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                          const AudioServerPlugInIOCycleInfo* inIOCycleInfo)
{
    return kAudioHardwareNoError;
}

/* ------------------------------------------------------------------------ */
/* interface and factory                                                    */
/* ------------------------------------------------------------------------ */

static AudioServerPlugInDriverInterface gA1962DriverInterface = {
    ._reserved = NULL,
    .QueryInterface = A1962Audio_QueryInterface,
    .AddRef = A1962Audio_AddRef,
    .Release = A1962Audio_Release,
    .Initialize = A1962Audio_Initialize,
    .CreateDevice = A1962Audio_CreateDevice,
    .DestroyDevice = A1962Audio_DestroyDevice,
    .AddDeviceClient = A1962Audio_AddDeviceClient,
    .RemoveDeviceClient = A1962Audio_RemoveDeviceClient,
    .PerformDeviceConfigurationChange = A1962Audio_PerformDeviceConfigurationChange,
    .AbortDeviceConfigurationChange = A1962Audio_AbortDeviceConfigurationChange,
    .HasProperty = A1962Audio_HasProperty,
    .IsPropertySettable = A1962Audio_IsPropertySettable,
    .GetPropertyDataSize = A1962Audio_GetPropertyDataSize,
    .GetPropertyData = A1962Audio_GetPropertyData,
    .SetPropertyData = A1962Audio_SetPropertyData,
    .StartIO = A1962Audio_StartIO,
    .StopIO = A1962Audio_StopIO,
    .GetZeroTimeStamp = A1962Audio_GetZeroTimeStamp,
    .WillDoIOOperation = A1962Audio_WillDoIOOperation,
    .BeginIOOperation = A1962Audio_BeginIOOperation,
    .DoIOOperation = A1962Audio_DoIOOperation,
    .EndIOOperation = A1962Audio_EndIOOperation
};

static AudioServerPlugInDriverInterface* gA1962DriverInterfacePtr = &gA1962DriverInterface;
static AudioServerPlugInDriverRef gA1962DriverRef = &gA1962DriverInterfacePtr;

__attribute__((visibility("default")))
void* A1962Audio_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID)
{
    if (inRequestedTypeUUID == NULL) { return NULL; }
    if (!CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) { return NULL; }
    return gA1962DriverRef;
}
