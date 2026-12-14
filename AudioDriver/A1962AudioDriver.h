/*
    A1962AudioDriver.h

    Constants of the mac-sir virtual microphone HAL plug-in.

    The Swift client in Sources/RemoteCore/VirtualMicrophone.swift mirrors the
    four character codes and the device UID below.  Keep both sides in sync.
*/

#ifndef A1962_AUDIO_DRIVER_H
#define A1962_AUDIO_DRIVER_H

#include <CoreAudio/AudioServerPlugIn.h>
#include <stdint.h>

/* Object IDs.  The plug-in object is always kAudioObjectPlugInObject. */
#define kA1962ObjectID_PlugIn        ((AudioObjectID)kAudioObjectPlugInObject)
#define kA1962ObjectID_Device        ((AudioObjectID)2)
#define kA1962ObjectID_StreamInput   ((AudioObjectID)3)
/* The two controls of the input:  a level control and a mute control, both on
   the input scope.  Every input device a voice input application offers has
   them, and an application that cannot read the input volume of a device
   leaves that device out of its list. */
#define kA1962ObjectID_ControlVolume ((AudioObjectID)4)
#define kA1962ObjectID_ControlMute   ((AudioObjectID)5)

/* Identity of the published device. */
#define kA1962PlugInBundleID         "com.mac-sir.audio.driver"
#define kA1962PlugInName             "A1962Audio"
#define kA1962DeviceName             "mac-sir"
#define kA1962DeviceManufacturer     "mac-sir"
#define kA1962DeviceUID              "com.mac-sir.audio.device"
#define kA1962ModelUID               "com.mac-sir.audio.model"
#define kA1962StreamInputName        "mac-sir Input"
#define kA1962VolumeControlName      "mac-sir Input Volume"
#define kA1962MuteControlName        "mac-sir Input Mute"

/* The transport type the device reports.
   The driver of the original application reports a USB device, and so does
   every input device a voice input application offers in its list:  several
   of those applications drop a device whose transport type is virtual. */
#define kA1962DeviceTransportType    kAudioDeviceTransportTypeUSB

/* The range of the input volume in decibels.  The plug-in has no gain of its
   own, so the volume is a value it reports and stores and never applies to
   the audio the application pushes. */
#define kA1962VolumeDecibelsMinimum  (-96.0f)
#define kA1962VolumeDecibelsMaximum  (0.0f)

/* Sample rates the device offers, and the one it starts with. */
#define kA1962DefaultSampleRate      48000.0
#define kA1962SampleRateCount        2

/* Channel count of the published input stream.  The plug-in stores mono
   frames and writes every frame into each channel of the stream. */
#define kA1962ChannelCount           2

/* Frames of one IO cycle.  The plug-in has no clock of its own, so the host
   drives the timing and this is the period it schedules on; the stream
   configuration reports the same number as the size of its buffer. */
#define kA1962IOBufferFrames         512

/* Ring buffer of mono frames, a power of two so the index wraps with a mask. */
#define kA1962RingBufferFrames       (1u << 17)
#define kA1962RingBufferMask         (kA1962RingBufferFrames - 1u)

/* Custom properties of the device object.  Both are declared through
   kAudioObjectPropertyCustomPropertyInfoList, which is how the host learns
   how to marshal them between a client and this plug-in.

   kA1962PropertyPushAudio is write only:  the client hands over a CFData of
   mono Float32 frames at the current nominal sample rate.  An empty CFData
   clears the buffer.

   kA1962PropertyStatistics is read only:  a CFDictionary of counters. */
#define kA1962PropertyPushAudio      'apcm'
#define kA1962PropertyStatistics     'asts'

/* Action passed to the host for a sample rate change. */
#define kA1962ChangeActionSampleRate 'rate'

/* The plug-in headers stop at AudioHardwareBase.h, which does not declare the
   stream configuration of a device:  that one lives in the client side
   AudioHardware.h, which a plug-in does not include.  The host asks for the
   four character code below and the answer is an AudioBufferList.
   0x736C6179 is what kAudioDevicePropertyStreamConfiguration is in
   AudioHardware.h. */
#define kA1962PropertyStreamConfiguration  'slay'

/* What the host reads back for the two "available formats" properties of a
   stream:  an AudioStreamBasicDescription followed by an AudioValueRange, 56
   bytes in total, which is AudioStreamRangedDescription of AudioHardware.h. */
typedef struct A1962StreamRangedDescription {
    AudioStreamBasicDescription mFormat;
    AudioValueRange             mSampleRateRange;
} A1962StreamRangedDescription;

/* Keys of the statistics dictionary. */
#define kA1962StatKeyPushedFrames       "pushedFrames"
#define kA1962StatKeyDroppedFrames      "droppedFrames"
#define kA1962StatKeyReadFrames         "readFrames"
#define kA1962StatKeyUnderrunFrames     "underrunFrames"
#define kA1962StatKeyUnderrunCount      "underrunCount"
#define kA1962StatKeyStaleSkippedFrames "staleSkippedFrames"
#define kA1962StatKeyPushCount          "pushCount"
#define kA1962StatKeyClearCount         "clearCount"
#define kA1962StatKeyParseFailures      "parseFailures"
#define kA1962StatKeyBufferedFrames     "bufferedFrames"
#define kA1962StatKeyNominalSampleRate  "nominalSampleRate"
#define kA1962StatKeyChannelCount       "channelCount"
#define kA1962StatKeyClientCount        "clientCount"
#define kA1962StatKeyRunningClients     "runningClientCount"
#define kA1962StatKeyReadOperations     "readOperations"

/* Name of the factory function in the bundle Info.plist. */
#define kA1962FactoryFunction        "A1962Audio_Create"

#endif /* A1962_AUDIO_DRIVER_H */
