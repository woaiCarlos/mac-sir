/*
    hal-selftest.c

    Drives the real plug-in source through its AudioServerPlugIn interface with
    a mock host, so the property model, the IO path, the ring buffer and the
    sample rate handshake can be checked without installing the bundle and
    without restarting coreaudiod.

    Build and run:
        scripts/build-driver.sh --selftest
*/

#include "A1962AudioDriver.c"

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int gChecks = 0;
static int gFailures = 0;

static void expect(int inCondition, const char* inMessage)
{
    gChecks += 1;
    if (inCondition) {
        printf("ok   - %s\n", inMessage);
    } else {
        gFailures += 1;
        printf("FAIL - %s\n", inMessage);
    }
}

static void expectStatus(OSStatus inStatus, OSStatus inExpected, const char* inMessage)
{
    char theBuffer[256];
    snprintf(theBuffer, sizeof(theBuffer), "%s (status %d, expected %d)", inMessage,
             (int)inStatus, (int)inExpected);
    expect(inStatus == inExpected, theBuffer);
}

/* ------------------------------------------------------------------------ */
/* mock host                                                                */
/* ------------------------------------------------------------------------ */

static UInt32 gHostPropertiesChanged = 0;
static UInt32 gHostConfigurationChanges = 0;
static UInt64 gHostLastChangeAction = 0;
static void* gHostLastChangeInfo = NULL;

static OSStatus MockPropertiesChanged(AudioServerPlugInHostRef inHost, AudioObjectID inObjectID,
                                      UInt32 inNumberAddresses,
                                      const AudioObjectPropertyAddress* inAddresses)
{
    gHostPropertiesChanged += 1;
    return kAudioHardwareNoError;
}

static OSStatus MockCopyFromStorage(AudioServerPlugInHostRef inHost, CFStringRef inKey,
                                    CFPropertyListRef* outData)
{
    if (outData != NULL) { *outData = NULL; }
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus MockWriteToStorage(AudioServerPlugInHostRef inHost, CFStringRef inKey,
                                   CFPropertyListRef inData)
{
    return kAudioHardwareNoError;
}

static OSStatus MockDeleteFromStorage(AudioServerPlugInHostRef inHost, CFStringRef inKey)
{
    return kAudioHardwareNoError;
}

static OSStatus MockRequestDeviceConfigurationChange(AudioServerPlugInHostRef inHost,
                                                     AudioObjectID inDeviceObjectID,
                                                     UInt64 inChangeAction, void* inChangeInfo)
{
    gHostConfigurationChanges += 1;
    gHostLastChangeAction = inChangeAction;
    gHostLastChangeInfo = inChangeInfo;
    return kAudioHardwareNoError;
}

static AudioServerPlugInHostInterface gMockHost = {
    .PropertiesChanged = MockPropertiesChanged,
    .CopyFromStorage = MockCopyFromStorage,
    .WriteToStorage = MockWriteToStorage,
    .DeleteFromStorage = MockDeleteFromStorage,
    .RequestDeviceConfigurationChange = MockRequestDeviceConfigurationChange
};

/* ------------------------------------------------------------------------ */
/* helpers                                                                  */
/* ------------------------------------------------------------------------ */

static AudioServerPlugInDriverRef gDriver = NULL;

static AudioObjectPropertyAddress MakeAddress(AudioObjectPropertySelector inSelector,
                                              AudioObjectPropertyScope inScope)
{
    AudioObjectPropertyAddress theAddress;
    theAddress.mSelector = inSelector;
    theAddress.mScope = inScope;
    theAddress.mElement = kAudioObjectPropertyElementMain;
    return theAddress;
}

static OSStatus GetSize(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope,
                        UInt32* outSize)
{
    AudioObjectPropertyAddress theAddress = MakeAddress(inSelector, inScope);
    return (*gDriver)->GetPropertyDataSize(gDriver, inObject, 0, &theAddress, 0, NULL, outSize);
}

static OSStatus GetData(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope,
                        UInt32 inSize, void* outData, UInt32* outActualSize)
{
    AudioObjectPropertyAddress theAddress = MakeAddress(inSelector, inScope);
    UInt32 theActual = 0;
    const OSStatus theStatus = (*gDriver)->GetPropertyData(gDriver, inObject, 0, &theAddress, 0, NULL,
                                                           inSize, &theActual, outData);
    if (outActualSize != NULL) { *outActualSize = theActual; }
    return theStatus;
}

static OSStatus SetData(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope,
                        UInt32 inSize, const void* inData)
{
    AudioObjectPropertyAddress theAddress = MakeAddress(inSelector, inScope);
    return (*gDriver)->SetPropertyData(gDriver, inObject, 0, &theAddress, 0, NULL, inSize, inData);
}

static Boolean HasProperty(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope)
{
    AudioObjectPropertyAddress theAddress = MakeAddress(inSelector, inScope);
    return (*gDriver)->HasProperty(gDriver, inObject, 0, &theAddress);
}

static Boolean IsSettable(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope)
{
    AudioObjectPropertyAddress theAddress = MakeAddress(inSelector, inScope);
    Boolean theSettable = false;
    const OSStatus theStatus = (*gDriver)->IsPropertySettable(gDriver, inObject, 0, &theAddress,
                                                              &theSettable);
    if (theStatus != kAudioHardwareNoError) { return false; }
    return theSettable;
}

static UInt32 GetUInt32(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope)
{
    UInt32 theValue = 0;
    UInt32 theActual = 0;
    const OSStatus theStatus = GetData(inObject, inSelector, inScope, sizeof(UInt32), &theValue, &theActual);
    if (theStatus != kAudioHardwareNoError) { return 0xFFFFFFFF; }
    return theValue;
}

static Float64 GetFloat64(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope)
{
    Float64 theValue = 0.0;
    UInt32 theActual = 0;
    const OSStatus theStatus = GetData(inObject, inSelector, inScope, sizeof(Float64), &theValue, &theActual);
    if (theStatus != kAudioHardwareNoError) { return -1.0; }
    return theValue;
}

static Float32 GetFloat32(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope)
{
    Float32 theValue = 0.0f;
    UInt32 theActual = 0;
    const OSStatus theStatus = GetData(inObject, inSelector, inScope, sizeof(Float32), &theValue, &theActual);
    if (theStatus != kAudioHardwareNoError) { return -1.0f; }
    return theValue;
}

static CFStringRef CopyString(AudioObjectID inObject, UInt32 inSelector, AudioObjectPropertyScope inScope)
{
    CFStringRef theValue = NULL;
    UInt32 theActual = 0;
    const OSStatus theStatus = GetData(inObject, inSelector, inScope, sizeof(CFStringRef), &theValue, &theActual);
    if (theStatus != kAudioHardwareNoError) { return NULL; }
    return theValue;
}

static int StringEquals(CFStringRef inString, const char* inExpected)
{
    if (inString == NULL) { return 0; }
    CFStringRef theExpected = CFStringCreateWithCString(kCFAllocatorDefault, inExpected,
                                                       kCFStringEncodingUTF8);
    if (theExpected == NULL) { return 0; }
    const int theEquals = (CFStringCompare(inString, theExpected, 0) == kCFCompareEqualTo);
    CFRelease(theExpected);
    return theEquals;
}

/* What a host hands to the plug-in for a CFPropertyList custom property:  a
   reference to a CFData of mono Float32 frames, borrowed for the call. */
static OSStatus PushFramesAsPropertyList(const float* inFrames, size_t inFrameCount)
{
    CFDataRef thePayload = CFDataCreate(kCFAllocatorDefault, (const UInt8*)inFrames,
                                        (CFIndex)(inFrameCount * sizeof(float)));
    if (thePayload == NULL) { return kAudioHardwareUnspecifiedError; }
    const OSStatus theStatus = SetData(kA1962ObjectID_Device, kA1962PropertyPushAudio,
                                       kAudioObjectPropertyScopeGlobal,
                                       (UInt32)sizeof(CFPropertyListRef), &thePayload);
    CFRelease(thePayload);
    return theStatus;
}

static OSStatus ReadInput(float* outBuffer, UInt32 inFrameCount)
{
    AudioServerPlugInIOCycleInfo theCycle;
    memset(&theCycle, 0, sizeof(theCycle));
    theCycle.mNominalIOBufferFrameSize = inFrameCount;
    return (*gDriver)->DoIOOperation(gDriver, kA1962ObjectID_Device, kA1962ObjectID_StreamInput, 1,
                                     kAudioServerPlugInIOOperationReadInput, inFrameCount, &theCycle,
                                     outBuffer, NULL);
}

static CFDictionaryRef CopyStatistics(void)
{
    CFPropertyListRef theValue = NULL;
    UInt32 theActual = 0;
    const OSStatus theStatus = GetData(kA1962ObjectID_Device, kA1962PropertyStatistics,
                                       kAudioObjectPropertyScopeGlobal,
                                       (UInt32)sizeof(CFPropertyListRef), &theValue, &theActual);
    if (theStatus != kAudioHardwareNoError || theValue == NULL) { return NULL; }
    if (CFGetTypeID(theValue) != CFDictionaryGetTypeID()) {
        CFRelease(theValue);
        return NULL;
    }
    return (CFDictionaryRef)theValue;
}

static uint64_t StatValue(CFDictionaryRef inStatistics, const char* inKey)
{
    CFStringRef theKey = CFStringCreateWithCString(kCFAllocatorDefault, inKey, kCFStringEncodingUTF8);
    if (theKey == NULL) { return 0; }
    CFNumberRef theNumber = (CFNumberRef)CFDictionaryGetValue(inStatistics, theKey);
    CFRelease(theKey);
    long long theValue = 0;
    if (theNumber != NULL && CFGetTypeID(theNumber) == CFNumberGetTypeID()) {
        CFNumberGetValue(theNumber, kCFNumberLongLongType, &theValue);
    }
    return (uint64_t)theValue;
}

static void ResetEverything(void)
{
    A1962Audio_ResetState();
    gHostPropertiesChanged = 0;
    gHostConfigurationChanges = 0;
    gHostLastChangeAction = 0;
    gHostLastChangeInfo = NULL;
}

int main(void)
{
    printf("# A1962Audio driver self check\n");

    /* --- factory and interface --- */
    CFUUIDRef theBogusUUID = CFUUIDCreateFromString(kCFAllocatorDefault,
                                                    CFSTR("11111111-2222-3333-4444-555555555555"));
    gDriver = (AudioServerPlugInDriverRef)A1962Audio_Create(kCFAllocatorDefault,
                                                            kAudioServerPlugInTypeUUID);
    expect(gDriver != NULL, "the factory returns a driver for the plug-in type");
    expect(A1962Audio_Create(kCFAllocatorDefault, theBogusUUID) == NULL,
           "the factory refuses an unknown type");

    LPVOID theInterface = NULL;
    HRESULT theQuery = (*gDriver)->QueryInterface(gDriver, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID),
                                                 &theInterface);
    expect(theQuery == S_OK && theInterface == (LPVOID)gDriver,
           "QueryInterface answers the driver interface");
    theInterface = NULL;
    theQuery = (*gDriver)->QueryInterface(gDriver, CFUUIDGetUUIDBytes(IUnknownUUID), &theInterface);
    expect(theQuery == S_OK, "QueryInterface answers IUnknown");
    theInterface = NULL;
    theQuery = (*gDriver)->QueryInterface(gDriver, CFUUIDGetUUIDBytes(theBogusUUID), &theInterface);
    expect(theQuery == E_NOINTERFACE && theInterface == NULL,
           "QueryInterface refuses an unknown interface");
    CFRelease(theBogusUUID);

    const ULONG theCountBefore = (*gDriver)->AddRef(gDriver);
    const ULONG theCountAfter = (*gDriver)->Release(gDriver);
    expect(theCountBefore == theCountAfter + 1, "AddRef and Release balance");

    AudioServerPlugInClientInfo theClient;
    memset(&theClient, 0, sizeof(theClient));
    theClient.mClientID = 1;
    theClient.mProcessID = 4242;
    theClient.mIsNativeEndian = true;

    expectStatus((*gDriver)->Initialize(gDriver, &gMockHost), kAudioHardwareNoError,
                 "Initialize accepts the host");
    CFMutableDictionaryRef theEmptyDescription = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                                           &kCFTypeDictionaryKeyCallBacks,
                                                                           &kCFTypeDictionaryValueCallBacks);
    AudioObjectID theCreatedDevice = 0;
    expectStatus((*gDriver)->CreateDevice(gDriver, theEmptyDescription, &theClient, &theCreatedDevice),
                 kAudioHardwareUnsupportedOperationError, "CreateDevice is not supported");
    if (theEmptyDescription != NULL) { CFRelease(theEmptyDescription); }
    expectStatus((*gDriver)->DestroyDevice(gDriver, kA1962ObjectID_Device),
                 kAudioHardwareUnsupportedOperationError, "DestroyDevice is not supported");

    /* --- plug-in object --- */
    AudioObjectID theDeviceList[4] = { 0, 0, 0, 0 };
    UInt32 theActual = 0;
    expectStatus(GetData(kA1962ObjectID_PlugIn, kAudioPlugInPropertyDeviceList,
                         kAudioObjectPropertyScopeGlobal, sizeof(theDeviceList), theDeviceList,
                         &theActual),
                 kAudioHardwareNoError, "the device list can be read");
    expect(theActual == sizeof(AudioObjectID) && theDeviceList[0] == kA1962ObjectID_Device,
           "the device list holds exactly the device");

    UInt32 theBoxListSize = 99;
    expectStatus(GetSize(kA1962ObjectID_PlugIn, kAudioPlugInPropertyBoxList,
                         kAudioObjectPropertyScopeGlobal, &theBoxListSize),
                 kAudioHardwareNoError, "the box list size can be read");
    expect(theBoxListSize == 0, "the plug-in publishes no boxes");

    CFStringRef theUID = CFStringCreateWithCString(kCFAllocatorDefault, kA1962DeviceUID,
                                                   kCFStringEncodingUTF8);
    CFStringRef theOtherUID = CFStringCreateWithCString(kCFAllocatorDefault, "com.example.other",
                                                        kCFStringEncodingUTF8);
    AudioObjectPropertyAddress theTranslate = MakeAddress(kAudioPlugInPropertyTranslateUIDToDevice,
                                                          kAudioObjectPropertyScopeGlobal);
    AudioObjectID theTranslated = 0;
    UInt32 theTranslatedSize = sizeof(AudioObjectID);
    expectStatus((*gDriver)->GetPropertyData(gDriver, kA1962ObjectID_PlugIn, 0, &theTranslate,
                                             sizeof(CFStringRef), &theUID, theTranslatedSize,
                                             &theTranslatedSize, &theTranslated),
                 kAudioHardwareNoError, "a UID can be translated");
    expect(theTranslated == kA1962ObjectID_Device, "our UID translates to the device");
    theTranslated = 12345;
    expectStatus((*gDriver)->GetPropertyData(gDriver, kA1962ObjectID_PlugIn, 0, &theTranslate,
                                             sizeof(CFStringRef), &theOtherUID,
                                             sizeof(AudioObjectID), &theTranslatedSize, &theTranslated),
                 kAudioHardwareNoError, "a foreign UID can be translated");
    expect(theTranslated == kAudioObjectUnknown, "a foreign UID translates to no object");
    CFRelease(theUID);
    CFRelease(theOtherUID);

    /* --- device identity --- */
    CFStringRef theName = CopyString(kA1962ObjectID_Device, kAudioObjectPropertyName,
                                     kAudioObjectPropertyScopeGlobal);
    expect(StringEquals(theName, kA1962DeviceName), "the device name is right");
    if (theName != NULL) { CFRelease(theName); }

    CFStringRef theDeviceUID = CopyString(kA1962ObjectID_Device, kAudioDevicePropertyDeviceUID,
                                          kAudioObjectPropertyScopeGlobal);
    expect(StringEquals(theDeviceUID, kA1962DeviceUID), "the device UID is right");
    if (theDeviceUID != NULL) { CFRelease(theDeviceUID); }

    CFStringRef theModelUID = CopyString(kA1962ObjectID_Device, kAudioDevicePropertyModelUID,
                                         kAudioObjectPropertyScopeGlobal);
    expect(StringEquals(theModelUID, kA1962ModelUID), "the model UID is right");
    if (theModelUID != NULL) { CFRelease(theModelUID); }

    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyTransportType,
                     kAudioObjectPropertyScopeGlobal) == kA1962DeviceTransportType,
           "the transport type is the one the driver reports");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyDeviceIsAlive,
                     kAudioObjectPropertyScopeGlobal) == 1, "the device is alive");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyDeviceIsRunning,
                     kAudioObjectPropertyScopeGlobal) == 0, "the device is not running yet");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyClockDomain,
                     kAudioObjectPropertyScopeGlobal) == 0, "the clock domain is zero");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyIsHidden,
                     kAudioObjectPropertyScopeGlobal) == 0, "the device is not hidden");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioObjectPropertyClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioDeviceClassID,
           "the device says it is a device");
    expect(GetUInt32(kA1962ObjectID_PlugIn, kAudioObjectPropertyClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioPlugInClassID,
           "the plug-in says it is a plug-in");
    expect(GetFloat32(kA1962ObjectID_Device, kAudioDevicePropertySafetyOffset,
                      kAudioObjectPropertyScopeInput) == 0.0f,
           "the input safety offset is zero");
    expect(GetFloat32(kA1962ObjectID_Device, kAudioDevicePropertyLatency,
                      kAudioObjectPropertyScopeOutput) == 0.0f,
           "the output latency is zero");
    {
        UInt32 theGlobalSize = 0;
        expectStatus(GetSize(kA1962ObjectID_Device, kAudioDevicePropertySafetyOffset,
                             kAudioObjectPropertyScopeGlobal, &theGlobalSize),
                     kAudioHardwareUnknownPropertyError,
                     "the safety offset has no global scope");
        UInt32 theClockSize = 99;
        expectStatus(GetSize(kA1962ObjectID_PlugIn, kAudioPlugInPropertyClockDeviceList,
                             kAudioObjectPropertyScopeGlobal, &theClockSize),
                     kAudioHardwareNoError, "the clock device list size can be read");
        expect(theClockSize == 0, "the plug-in publishes no clock devices");
    }

    /* --- rates --- */
    expect(GetFloat64(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                      kAudioObjectPropertyScopeGlobal) == kA1962DefaultSampleRate,
           "the nominal rate starts at the default");
    AudioValueRange theRanges[4];
    memset(theRanges, 0, sizeof(theRanges));
    expectStatus(GetData(kA1962ObjectID_Device, kAudioDevicePropertyAvailableNominalSampleRates,
                         kAudioObjectPropertyScopeGlobal, sizeof(theRanges), theRanges, &theActual),
                 kAudioHardwareNoError, "the available rates can be read");
    expect(theActual == kA1962SampleRateCount * sizeof(AudioValueRange),
           "there are two available rates");
    expect(theRanges[0].mMinimum == 44100.0 && theRanges[0].mMaximum == 44100.0
           && theRanges[1].mMinimum == 48000.0 && theRanges[1].mMaximum == 48000.0,
           "the available rates are 44100 and 48000");

    /* --- streams and objects --- */
    AudioObjectID theStreams[4] = { 0, 0, 0, 0 };
    expectStatus(GetData(kA1962ObjectID_Device, kAudioDevicePropertyStreams,
                         kAudioObjectPropertyScopeInput, sizeof(theStreams), theStreams, &theActual),
                 kAudioHardwareNoError, "the input streams can be read");
    expect(theActual == sizeof(AudioObjectID) && theStreams[0] == kA1962ObjectID_StreamInput,
           "the input scope holds one stream");
    UInt32 theOutputStreamsSize = 99;
    expectStatus(GetSize(kA1962ObjectID_Device, kAudioDevicePropertyStreams,
                         kAudioObjectPropertyScopeOutput, &theOutputStreamsSize),
                 kAudioHardwareNoError, "the output streams size can be read");
    expect(theOutputStreamsSize == 0, "the device has no output stream");

    AudioObjectID theOwned[4] = { 0, 0, 0, 0 };
    expectStatus(GetData(kA1962ObjectID_Device, kAudioObjectPropertyOwnedObjects,
                         kAudioObjectPropertyScopeGlobal, sizeof(theOwned), theOwned, &theActual),
                 kAudioHardwareNoError, "the owned objects can be read");
    expect(theActual == 3 * sizeof(AudioObjectID)
           && theOwned[0] == kA1962ObjectID_StreamInput
           && theOwned[1] == kA1962ObjectID_ControlVolume
           && theOwned[2] == kA1962ObjectID_ControlMute,
           "the device owns its stream and its two controls");

    UInt32 theControlListSize = 99;
    expectStatus(GetSize(kA1962ObjectID_Device, kAudioObjectPropertyControlList,
                         kAudioObjectPropertyScopeInput, &theControlListSize),
                 kAudioHardwareNoError, "the control list size can be read");
    expect(theControlListSize == 2 * sizeof(AudioObjectID),
           "the device publishes its two controls");

    /* --- the input volume and mute --- */
    expect(GetFloat32(kA1962ObjectID_Device, 'volm', kAudioObjectPropertyScopeInput) == 1.0f,
           "the input volume starts at one");
    expect(GetFloat32(kA1962ObjectID_Device, 'vold', kAudioObjectPropertyScopeInput) == 0.0f,
           "the input volume starts at zero decibels");
    expect(GetUInt32(kA1962ObjectID_Device, 'mute', kAudioObjectPropertyScopeInput) == 0,
           "the input starts unmuted");
    {
        UInt32 theGlobalVolumeSize = 99;
        expectStatus(GetSize(kA1962ObjectID_Device, 'volm', kAudioObjectPropertyScopeGlobal,
                             &theGlobalVolumeSize),
                     kAudioHardwareUnknownPropertyError,
                     "the input volume has no global scope");
    }
    expect(GetUInt32(kA1962ObjectID_ControlVolume, kAudioObjectPropertyClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioVolumeControlClassID,
           "the volume control is a volume control");
    expect(GetUInt32(kA1962ObjectID_ControlVolume, kAudioObjectPropertyBaseClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioLevelControlClassID,
           "and its base class is a level control");
    expect(GetUInt32(kA1962ObjectID_ControlMute, kAudioObjectPropertyClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioMuteControlClassID,
           "the mute control is a mute control");
    expect(GetUInt32(kA1962ObjectID_ControlMute, kAudioObjectPropertyBaseClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioBooleanControlClassID,
           "and its base class is a boolean control");
    expect(GetUInt32(kA1962ObjectID_ControlVolume, kAudioControlPropertyScope,
                     kAudioObjectPropertyScopeGlobal) == kAudioObjectPropertyScopeInput,
           "the volume control sits on the input scope");
    expect(GetUInt32(kA1962ObjectID_ControlMute, kAudioControlPropertyElement,
                     kAudioObjectPropertyScopeGlobal) == kAudioObjectPropertyElementMain,
           "and the mute control covers the main element");
    {
        const Float32 theHalf = 0.5f;
        expectStatus(SetData(kA1962ObjectID_Device, 'volm', kAudioObjectPropertyScopeInput,
                             sizeof(theHalf), &theHalf),
                     kAudioHardwareNoError, "the input volume can be set");
        expect(GetFloat32(kA1962ObjectID_Device, 'volm', kAudioObjectPropertyScopeInput) == 0.5f,
               "and is read back");
        expect(GetFloat32(kA1962ObjectID_Device, 'vold', kAudioObjectPropertyScopeInput) < 0.0f,
               "the decibels follow the scalar");
        const UInt32 theMuted = 1;
        expectStatus(SetData(kA1962ObjectID_Device, 'mute', kAudioObjectPropertyScopeInput,
                             sizeof(theMuted), &theMuted),
                     kAudioHardwareNoError, "the input mute can be set");
        expect(GetUInt32(kA1962ObjectID_Device, 'mute', kAudioObjectPropertyScopeInput) == 1,
               "and is read back");
        const Float32 theOne = 1.0f;
        const UInt32 theUnmuted = 0;
        SetData(kA1962ObjectID_Device, 'volm', kAudioObjectPropertyScopeInput,
                sizeof(theOne), &theOne);
        SetData(kA1962ObjectID_Device, 'mute', kAudioObjectPropertyScopeInput,
                sizeof(theUnmuted), &theUnmuted);
    }

    UInt32 theStereoChannels[2] = { 0, 0 };
    expectStatus(GetData(kA1962ObjectID_Device, kAudioDevicePropertyPreferredChannelsForStereo,
                         kAudioObjectPropertyScopeInput, sizeof(theStereoChannels),
                         theStereoChannels, &theActual),
                 kAudioHardwareNoError, "the preferred stereo channels can be read");
    expect(theStereoChannels[0] == 1 && theStereoChannels[1] == 2,
           "the stereo pair is channels one and two");

    /* --- what the host schedules on --- */
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyZeroTimeStampPeriod,
                     kAudioObjectPropertyScopeGlobal) == kA1962IOBufferFrames,
           "the zero time stamp period is the IO buffer size");

    AudioBufferList theConfiguration;
    memset(&theConfiguration, 0, sizeof(theConfiguration));
    expectStatus(GetData(kA1962ObjectID_Device, kA1962PropertyStreamConfiguration,
                         kAudioObjectPropertyScopeInput, sizeof(theConfiguration),
                         &theConfiguration, &theActual),
                 kAudioHardwareNoError, "the input stream configuration can be read");
    expect(theActual == offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer),
           "the input configuration holds one buffer");
    expect(theConfiguration.mNumberBuffers == 1
           && theConfiguration.mBuffers[0].mNumberChannels == kA1962ChannelCount
           && theConfiguration.mBuffers[0].mDataByteSize
              == kA1962IOBufferFrames * kA1962ChannelCount * sizeof(float)
           && theConfiguration.mBuffers[0].mData == NULL,
           "the input buffer is the IO buffer of the stream");

    UInt32 theOutputConfigurationSize = 99;
    expectStatus(GetSize(kA1962ObjectID_Device, kA1962PropertyStreamConfiguration,
                         kAudioObjectPropertyScopeOutput, &theOutputConfigurationSize),
                 kAudioHardwareNoError, "the output stream configuration size can be read");
    expect(theOutputConfigurationSize == offsetof(AudioBufferList, mBuffers),
           "the output configuration holds no buffer");

    /* --- stream --- */
    expect(GetUInt32(kA1962ObjectID_StreamInput, kAudioObjectPropertyClass,
                     kAudioObjectPropertyScopeGlobal) == kAudioStreamClassID,
           "the stream says it is a stream");
    expect(GetUInt32(kA1962ObjectID_StreamInput, kAudioStreamPropertyDirection,
                     kAudioObjectPropertyScopeGlobal) == 1, "the stream is an input");
    expect(GetUInt32(kA1962ObjectID_StreamInput, kAudioStreamPropertyTerminalType,
                     kAudioObjectPropertyScopeGlobal) == kAudioStreamTerminalTypeMicrophone,
           "the stream terminal is a microphone");
    expect(GetUInt32(kA1962ObjectID_StreamInput, kAudioStreamPropertyStartingChannel,
                     kAudioObjectPropertyScopeGlobal) == 1, "the stream starts at channel one");
    expect(GetFloat32(kA1962ObjectID_StreamInput, kAudioStreamPropertyLatency,
                      kAudioObjectPropertyScopeGlobal) == 0.0f, "the stream latency is zero");
    expect(GetUInt32(kA1962ObjectID_StreamInput, kAudioStreamPropertyIsActive,
                     kAudioObjectPropertyScopeGlobal) == 1, "the stream is active");

    expect(sizeof(A1962StreamRangedDescription)
           == sizeof(AudioStreamBasicDescription) + sizeof(AudioValueRange),
           "a ranged description is a format plus a rate range");

    A1962StreamRangedDescription theRanged[4];
    memset(theRanged, 0, sizeof(theRanged));
    expectStatus(GetData(kA1962ObjectID_StreamInput, kAudioStreamPropertyAvailableVirtualFormats,
                         kAudioObjectPropertyScopeGlobal, sizeof(theRanged), theRanged, &theActual),
                 kAudioHardwareNoError, "the available virtual formats can be read");
    expect(theActual == kA1962SampleRateCount * sizeof(A1962StreamRangedDescription),
           "there is one ranged virtual format per rate");
    expect(theRanged[0].mFormat.mSampleRate == 44100.0
           && theRanged[0].mSampleRateRange.mMinimum == 44100.0
           && theRanged[0].mSampleRateRange.mMaximum == 44100.0
           && theRanged[1].mFormat.mSampleRate == 48000.0
           && theRanged[1].mSampleRateRange.mMinimum == 48000.0
           && theRanged[1].mSampleRateRange.mMaximum == 48000.0,
           "the ranged virtual formats cover 44100 and 48000");

    A1962StreamRangedDescription theRangedPhysical[4];
    memset(theRangedPhysical, 0, sizeof(theRangedPhysical));
    expectStatus(GetData(kA1962ObjectID_StreamInput, kAudioStreamPropertyAvailablePhysicalFormats,
                         kAudioObjectPropertyScopeGlobal, sizeof(theRangedPhysical),
                         theRangedPhysical, &theActual),
                 kAudioHardwareNoError, "the available physical formats can be read");
    expect(memcmp(theRanged, theRangedPhysical, theActual) == 0,
           "the physical formats match the virtual ones");

    AudioStreamBasicDescription theFormat;
    memset(&theFormat, 0, sizeof(theFormat));
    expectStatus(GetData(kA1962ObjectID_StreamInput, kAudioStreamPropertyVirtualFormat,
                         kAudioObjectPropertyScopeGlobal, sizeof(theFormat), &theFormat, &theActual),
                 kAudioHardwareNoError, "the virtual format can be read");
    expect(theFormat.mSampleRate == 48000.0 && theFormat.mFormatID == kAudioFormatLinearPCM
           && theFormat.mFormatFlags == (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
           && theFormat.mChannelsPerFrame == kA1962ChannelCount
           && theFormat.mBytesPerFrame == sizeof(float) * kA1962ChannelCount
           && theFormat.mBitsPerChannel == 32,
           "the virtual format is interleaved Float32 stereo at 48000");

    AudioStreamBasicDescription thePhysicalFormat;
    memset(&thePhysicalFormat, 0, sizeof(thePhysicalFormat));
    expectStatus(GetData(kA1962ObjectID_StreamInput, kAudioStreamPropertyPhysicalFormat,
                         kAudioObjectPropertyScopeGlobal, sizeof(thePhysicalFormat),
                         &thePhysicalFormat, &theActual),
                 kAudioHardwareNoError, "the physical format can be read");
    expect(memcmp(&theFormat, &thePhysicalFormat, sizeof(theFormat)) == 0,
           "the physical format matches the virtual format");

    /* --- property model --- */
    expect(HasProperty(kA1962ObjectID_Device, kAudioObjectPropertyName,
                       kAudioObjectPropertyScopeGlobal), "the device has a name");
    expect(HasProperty(kA1962ObjectID_Device, kA1962PropertyPushAudio,
                       kAudioObjectPropertyScopeGlobal), "the device has the push property");
    expect(HasProperty(kA1962ObjectID_Device, kA1962PropertyStatistics,
                       kAudioObjectPropertyScopeGlobal), "the device has the statistics property");
    expect(!HasProperty(kA1962ObjectID_Device, 'zzzz', kAudioObjectPropertyScopeGlobal),
           "an unknown selector is not a property");
    expect(!HasProperty(99, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal),
           "an unknown object has no properties");

    expect(IsSettable(kA1962ObjectID_Device, kA1962PropertyPushAudio,
                      kAudioObjectPropertyScopeGlobal), "the push property is settable");
    expect(IsSettable(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                      kAudioObjectPropertyScopeGlobal), "the nominal rate is settable");
    expect(!IsSettable(kA1962ObjectID_Device, kA1962PropertyStatistics,
                       kAudioObjectPropertyScopeGlobal), "the statistics property is read only");
    expect(!IsSettable(kA1962ObjectID_Device, kAudioObjectPropertyName,
                       kAudioObjectPropertyScopeGlobal), "the device name is read only");
    {
        AudioObjectPropertyAddress theAddress = MakeAddress(kAudioObjectPropertyName,
                                                            kAudioObjectPropertyScopeGlobal);
        Boolean theSettable = true;
        expectStatus((*gDriver)->IsPropertySettable(gDriver, 99, 0, &theAddress, &theSettable),
                     kAudioHardwareBadObjectError, "an unknown object is rejected");
    }

    AudioServerPlugInCustomPropertyInfo theCustomInfo[4];
    memset(theCustomInfo, 0, sizeof(theCustomInfo));
    expectStatus(GetData(kA1962ObjectID_Device, kAudioObjectPropertyCustomPropertyInfoList,
                         kAudioObjectPropertyScopeGlobal, sizeof(theCustomInfo), theCustomInfo,
                         &theActual),
                 kAudioHardwareNoError, "the custom property list can be read");
    expect(theActual == 2 * sizeof(AudioServerPlugInCustomPropertyInfo),
           "two custom properties are declared");
    expect(theCustomInfo[0].mSelector == kA1962PropertyPushAudio
           && theCustomInfo[0].mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList
           && theCustomInfo[0].mQualifierDataType == kAudioServerPlugInCustomPropertyDataTypeNone,
           "the push property is declared as a property list");
    expect(theCustomInfo[1].mSelector == kA1962PropertyStatistics
           && theCustomInfo[1].mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
           "the statistics property is declared as a property list");

    /* Size and data agree, and a short buffer is refused. */
    {
        UInt32 theNameSize = 0;
        expectStatus(GetSize(kA1962ObjectID_Device, kAudioObjectPropertyName,
                             kAudioObjectPropertyScopeGlobal, &theNameSize),
                     kAudioHardwareNoError, "the name size can be read");
        expect(theNameSize == sizeof(CFStringRef), "the name size is a string reference");

        UInt32 theTooSmall = 0;
        expectStatus(GetData(kA1962ObjectID_Device, kAudioObjectPropertyName,
                             kAudioObjectPropertyScopeGlobal, 4, &theTooSmall, &theActual),
                     kAudioHardwareBadPropertySizeError, "a short buffer is refused");

        UInt32 theRateSize = 0;
        GetSize(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                kAudioObjectPropertyScopeGlobal, &theRateSize);
        Float64 theRate = 0.0;
        UInt32 theRateActual = 0;
        GetData(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                kAudioObjectPropertyScopeGlobal, theRateSize, &theRate, &theRateActual);
        expect(theRateSize == theRateActual && theRate == 48000.0,
               "the rate size matches the bytes written");
    }

    /* --- clients and IO state --- */
    expectStatus((*gDriver)->AddDeviceClient(gDriver, kA1962ObjectID_Device, &theClient),
                 kAudioHardwareNoError, "a client can be added");
    expectStatus((*gDriver)->AddDeviceClient(gDriver, kA1962ObjectID_Device, &theClient),
                 kAudioHardwareNoError, "a second client can be added");
    expectStatus((*gDriver)->RemoveDeviceClient(gDriver, kA1962ObjectID_Device, &theClient),
                 kAudioHardwareNoError, "a client can be removed");
    expectStatus((*gDriver)->AddDeviceClient(gDriver, 99, &theClient),
                 kAudioHardwareBadObjectError, "an unknown device is rejected");

    expectStatus((*gDriver)->StartIO(gDriver, kA1962ObjectID_Device, 1), kAudioHardwareNoError,
                 "IO can be started");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyDeviceIsRunning,
                     kAudioObjectPropertyScopeGlobal) == 1, "the device reports IO running");
    expectStatus((*gDriver)->StartIO(gDriver, kA1962ObjectID_Device, 2), kAudioHardwareNoError,
                 "a second client can start IO");
    expectStatus((*gDriver)->StopIO(gDriver, kA1962ObjectID_Device, 1), kAudioHardwareNoError,
                 "one client can stop IO");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyDeviceIsRunning,
                     kAudioObjectPropertyScopeGlobal) == 1, "IO keeps running for the other client");
    expectStatus((*gDriver)->StopIO(gDriver, kA1962ObjectID_Device, 2), kAudioHardwareNoError,
                 "the last client can stop IO");
    expect(GetUInt32(kA1962ObjectID_Device, kAudioDevicePropertyDeviceIsRunning,
                     kAudioObjectPropertyScopeGlobal) == 0, "IO stops with the last client");

    /* --- IO operations --- */
    {
        Boolean theWillDo = false;
        Boolean theInPlace = false;
        expectStatus((*gDriver)->WillDoIOOperation(gDriver, kA1962ObjectID_Device, 1,
                                                   kAudioServerPlugInIOOperationReadInput,
                                                   &theWillDo, &theInPlace),
                     kAudioHardwareNoError, "ReadInput can be asked about");
        expect(theWillDo && theInPlace, "ReadInput is done in place");

        theWillDo = true;
        theInPlace = true;
        (*gDriver)->WillDoIOOperation(gDriver, kA1962ObjectID_Device, 1,
                                      kAudioServerPlugInIOOperationThread, &theWillDo, &theInPlace);
        expect(!theWillDo && !theInPlace, "the plug-in runs no IO thread");

        theWillDo = true;
        theInPlace = true;
        (*gDriver)->WillDoIOOperation(gDriver, kA1962ObjectID_Device, 1,
                                      kAudioServerPlugInIOOperationCycle, &theWillDo, &theInPlace);
        expect(!theWillDo && !theInPlace, "the plug-in runs no IO cycle");

        theWillDo = true;
        theInPlace = true;
        (*gDriver)->WillDoIOOperation(gDriver, kA1962ObjectID_Device, 1,
                                      kAudioServerPlugInIOOperationWriteMix, &theWillDo, &theInPlace);
        expect(!theWillDo && !theInPlace, "there is no output operation");
    }

    {
        /* Without a zero time stamp the host never sees the device's time run
           and gives up on starting the IO thread after about ten seconds. */
        Float64 theSampleTime = 0.0;
        UInt64 theHostTime = 0;
        UInt64 theSeed = 0;
        expectStatus((*gDriver)->GetZeroTimeStamp(gDriver, kA1962ObjectID_Device, 1, &theSampleTime,
                                                  &theHostTime, &theSeed),
                     kAudioHardwareNoError, "the zero time stamp can be read");
        expect(theSeed == 1, "the zero time stamp carries a seed");
        expect(theHostTime > 0, "the zero time stamp has a host time");
        expect(fmod(theSampleTime, (double)kA1962IOBufferFrames) == 0.0,
               "the sample time is a whole number of periods");

        const Float64 theFirstSampleTime = theSampleTime;
        usleep(30000);
        Float64 theLaterSampleTime = 0.0;
        UInt64 theLaterHostTime = 0;
        UInt64 theLaterSeed = 0;
        expectStatus((*gDriver)->GetZeroTimeStamp(gDriver, kA1962ObjectID_Device, 1,
                                                  &theLaterSampleTime, &theLaterHostTime, &theLaterSeed),
                     kAudioHardwareNoError, "the zero time stamp can be read again");
        expect(theLaterSampleTime > theFirstSampleTime, "the sample time moves forward");
        expect(theLaterHostTime > theHostTime, "the host time moves forward");

        expectStatus((*gDriver)->GetZeroTimeStamp(gDriver, 99, 1, &theSampleTime, &theHostTime, &theSeed),
                     kAudioHardwareBadObjectError, "an unknown device has no zero time stamp");
    }

    /* --- push and read --- */
    ResetEverything();
    expectStatus((*gDriver)->Initialize(gDriver, &gMockHost), kAudioHardwareNoError,
                 "the plug-in can be re-initialized");

    {
        enum { kFrames = 256 };
        float thePushed[kFrames];
        for (int theIndex = 0; theIndex < kFrames; ++theIndex) {
            thePushed[theIndex] = (float)theIndex / (float)kFrames;
        }
        expectStatus(PushFramesAsPropertyList(thePushed, kFrames), kAudioHardwareNoError,
                     "frames can be pushed as a property list");

        float theRead[kFrames * kA1962ChannelCount];
        memset(theRead, 0, sizeof(theRead));
        expectStatus(ReadInput(theRead, kFrames), kAudioHardwareNoError, "the input can be read");

        int theMatches = 1;
        for (int theIndex = 0; theIndex < kFrames; ++theIndex) {
            if (theRead[theIndex * kA1962ChannelCount] != thePushed[theIndex]
                || theRead[theIndex * kA1962ChannelCount + 1] != thePushed[theIndex]) {
                theMatches = 0;
                break;
            }
        }
        expect(theMatches, "every pushed frame arrives in both channels");

        CFDictionaryRef theStatistics = CopyStatistics();
        expect(theStatistics != NULL, "the statistics can be read back");
        if (theStatistics != NULL) {
            expect(StatValue(theStatistics, kA1962StatKeyPushedFrames) == kFrames,
                   "the statistics count the pushed frames");
            expect(StatValue(theStatistics, kA1962StatKeyReadFrames) == kFrames,
                   "the statistics count the read frames");
            expect(StatValue(theStatistics, kA1962StatKeyBufferedFrames) == 0,
                   "the buffer is empty after reading");
            expect(StatValue(theStatistics, kA1962StatKeyParseFailures) == 0,
                   "nothing failed to parse");
            expect(StatValue(theStatistics, kA1962StatKeyChannelCount) == kA1962ChannelCount,
                   "the statistics report the channel count");
            CFRelease(theStatistics);
        }
    }

    /* Raw Float32 bytes are accepted as a fallback. */
    {
        enum { kFrames = 64 };
        float thePushed[kFrames];
        for (int theIndex = 0; theIndex < kFrames; ++theIndex) {
            thePushed[theIndex] = -0.5f + (float)theIndex / (float)kFrames;
        }
        expectStatus(SetData(kA1962ObjectID_Device, kA1962PropertyPushAudio,
                             kAudioObjectPropertyScopeGlobal,
                             (UInt32)(kFrames * sizeof(float)), thePushed),
                     kAudioHardwareNoError, "raw Float32 bytes can be pushed");

        float theRead[kFrames * kA1962ChannelCount];
        expectStatus(ReadInput(theRead, kFrames), kAudioHardwareNoError, "the raw frames can be read");
        expect(theRead[0] == thePushed[0] && theRead[kFrames * kA1962ChannelCount - 1] == thePushed[kFrames - 1],
               "the raw frames arrive unchanged");
    }

    /* An underrun pads with silence and is counted. */
    {
        enum { kPushed = 32, kRequested = 128 };
        float thePushed[kPushed];
        for (int theIndex = 0; theIndex < kPushed; ++theIndex) { thePushed[theIndex] = 0.25f; }
        PushFramesAsPropertyList(thePushed, kPushed);

        float theRead[kRequested * kA1962ChannelCount];
        memset(theRead, 0xFF, sizeof(theRead));
        expectStatus(ReadInput(theRead, kRequested), kAudioHardwareNoError, "a short read succeeds");
        expect(theRead[0] == 0.25f && theRead[(kPushed - 1) * kA1962ChannelCount] == 0.25f,
               "the available frames come first");
        expect(theRead[kPushed * kA1962ChannelCount] == 0.0f
               && theRead[kRequested * kA1962ChannelCount - 1] == 0.0f,
               "the missing frames are silence");

        CFDictionaryRef theStatistics = CopyStatistics();
        if (theStatistics != NULL) {
            expect(StatValue(theStatistics, kA1962StatKeyUnderrunFrames) == kRequested - kPushed,
                   "the missing frames are counted");
            expect(StatValue(theStatistics, kA1962StatKeyUnderrunCount) == 1,
                   "the underrun is counted once");
            CFRelease(theStatistics);
        }
    }

    /* An empty payload clears the buffer. */
    {
        float thePushed[16];
        for (int theIndex = 0; theIndex < 16; ++theIndex) { thePushed[theIndex] = 1.0f; }
        PushFramesAsPropertyList(thePushed, 16);
        expectStatus(PushFramesAsPropertyList(thePushed, 0), kAudioHardwareNoError,
                     "an empty payload is accepted");
        CFDictionaryRef theStatistics = CopyStatistics();
        if (theStatistics != NULL) {
            expect(StatValue(theStatistics, kA1962StatKeyBufferedFrames) == 0,
                   "the empty payload cleared the buffer");
            expect(StatValue(theStatistics, kA1962StatKeyClearCount) == 1,
                   "the clear is counted");
            CFRelease(theStatistics);
        }
    }

    /* Overflow drops the frames that do not fit. */
    {
        const size_t theFrames = kA1962RingBufferFrames + 1000;
        float* thePushed = (float*)malloc(theFrames * sizeof(float));
        expect(thePushed != NULL, "a full ring buffer can be allocated");
        if (thePushed != NULL) {
            for (size_t theIndex = 0; theIndex < theFrames; ++theIndex) {
                thePushed[theIndex] = (float)(theIndex % 1000) / 1000.0f;
            }
            expectStatus(PushFramesAsPropertyList(thePushed, theFrames), kAudioHardwareNoError,
                         "an oversized push is accepted");
            CFDictionaryRef theStatistics = CopyStatistics();
            if (theStatistics != NULL) {
                expect(StatValue(theStatistics, kA1962StatKeyDroppedFrames) == 1000,
                       "the frames that do not fit are dropped");
                expect(StatValue(theStatistics, kA1962StatKeyBufferedFrames) == kA1962RingBufferFrames,
                       "the buffer is full");
                CFRelease(theStatistics);
            }
            free(thePushed);
        }
    }

    /* A reader that is far behind gets the most recent audio. */
    {
        A1962Audio_ClearRingBuffer();
        const size_t theFrames = 96000;   /* two seconds at 48000 */
        float* thePushed = (float*)malloc(theFrames * sizeof(float));
        expect(thePushed != NULL, "two seconds of audio can be allocated");
        if (thePushed != NULL) {
            for (size_t theIndex = 0; theIndex < theFrames; ++theIndex) {
                thePushed[theIndex] = (float)theIndex;
            }
            PushFramesAsPropertyList(thePushed, theFrames);

            /* One second is stale, so the reader is moved to the last 20 ms. */
            const size_t theKept = (size_t)(48000.0 * kA1962StaleKeepSeconds);
            const size_t theSkipped = theFrames - theKept;

            float theRead[256 * kA1962ChannelCount];
            expectStatus(ReadInput(theRead, 256), kAudioHardwareNoError, "a stale read succeeds");
            expect(theRead[0] == (float)theSkipped,
                   "the reader is moved to the most recent 20 ms");

            CFDictionaryRef theStatistics = CopyStatistics();
            if (theStatistics != NULL) {
                expect(StatValue(theStatistics, kA1962StatKeyStaleSkippedFrames) == theSkipped,
                       "the skipped frames are counted");
                expect(StatValue(theStatistics, kA1962StatKeyBufferedFrames) == theKept - 256,
                       "only the kept window is left after the read");
                CFRelease(theStatistics);
            }
            free(thePushed);
        }
    }

    /* --- sample rate handshake --- */
    {
        ResetEverything();
        (*gDriver)->Initialize(gDriver, &gMockHost);

        const Float64 theRequested = 44100.0;
        expectStatus(SetData(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                             kAudioObjectPropertyScopeGlobal, sizeof(Float64), &theRequested),
                     kAudioHardwareNoError, "a supported rate can be requested");
        expect(gHostConfigurationChanges == 1, "the host is asked for the change");
        expect(gHostLastChangeAction == kA1962ChangeActionSampleRate,
               "the change action is the rate action");
        expect(gHostLastChangeInfo == (void*)&gA1962PendingSampleRate,
               "the pending rate is handed to the host");
        expect(GetFloat64(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                          kAudioObjectPropertyScopeGlobal) == 48000.0,
               "the rate does not change before the host agrees");

        expectStatus((*gDriver)->PerformDeviceConfigurationChange(gDriver, kA1962ObjectID_Device,
                                                                 kA1962ChangeActionSampleRate,
                                                                 gHostLastChangeInfo),
                     kAudioHardwareNoError, "the host can grant the change");
        expect(GetFloat64(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                          kAudioObjectPropertyScopeGlobal) == 44100.0,
               "the rate changes after the grant");

        AudioStreamBasicDescription theRateFormat;
        memset(&theRateFormat, 0, sizeof(theRateFormat));
        GetData(kA1962ObjectID_StreamInput, kAudioStreamPropertyVirtualFormat,
                kAudioObjectPropertyScopeGlobal, sizeof(theRateFormat), &theRateFormat, &theActual);
        expect(theRateFormat.mSampleRate == 44100.0, "the stream format follows the rate");

        const Float64 theBack = 48000.0;
        expectStatus(SetData(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                             kAudioObjectPropertyScopeGlobal, sizeof(Float64), &theBack),
                     kAudioHardwareNoError, "a second rate can be requested");
        expect(gHostConfigurationChanges == 2, "the host is asked again");
        expectStatus((*gDriver)->AbortDeviceConfigurationChange(gDriver, kA1962ObjectID_Device,
                                                               kA1962ChangeActionSampleRate,
                                                               gHostLastChangeInfo),
                     kAudioHardwareNoError, "the host can abort the change");
        expect(GetFloat64(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                          kAudioObjectPropertyScopeGlobal) == 44100.0,
               "an aborted change leaves the rate alone");

        const Float64 theUnsupported = 22050.0;
        expectStatus(SetData(kA1962ObjectID_Device, kAudioDevicePropertyNominalSampleRate,
                             kAudioObjectPropertyScopeGlobal, sizeof(Float64), &theUnsupported),
                     kAudioHardwareUnsupportedOperationError, "an unsupported rate is refused");
        expect(gHostConfigurationChanges == 2, "an unsupported rate asks the host nothing");

        expectStatus(SetData(kA1962ObjectID_Device, kAudioObjectPropertyName,
                             kAudioObjectPropertyScopeGlobal, 0, NULL),
                     kAudioHardwareUnknownPropertyError, "the device name cannot be set");
        expectStatus(SetData(kA1962ObjectID_StreamInput, kA1962PropertyPushAudio,
                             kAudioObjectPropertyScopeGlobal, 0, NULL),
                     kAudioHardwareUnknownPropertyError, "the stream has no push property");
    }

    /* --- wrong IO arguments --- */
    {
        float theBuffer[64];
        AudioServerPlugInIOCycleInfo theCycle;
        memset(&theCycle, 0, sizeof(theCycle));
        expectStatus((*gDriver)->DoIOOperation(gDriver, kA1962ObjectID_Device,
                                               kA1962ObjectID_StreamInput, 1,
                                               kAudioServerPlugInIOOperationWriteMix, 8, &theCycle,
                                               theBuffer, NULL),
                     kAudioHardwareUnsupportedOperationError, "an output operation is refused");
        expectStatus((*gDriver)->DoIOOperation(gDriver, kA1962ObjectID_Device, 99, 1,
                                               kAudioServerPlugInIOOperationReadInput, 8, &theCycle,
                                               theBuffer, NULL),
                     kAudioHardwareBadObjectError, "an unknown stream is refused");
        expectStatus((*gDriver)->DoIOOperation(gDriver, kA1962ObjectID_Device,
                                               kA1962ObjectID_StreamInput, 1,
                                               kAudioServerPlugInIOOperationReadInput, 8, &theCycle,
                                               NULL, NULL),
                     kAudioHardwareIllegalOperationError, "a missing buffer is refused");
    }

    printf("# %d checks, %d failures\n", gChecks, gFailures);
    return (gFailures == 0) ? 0 : 1;
}
