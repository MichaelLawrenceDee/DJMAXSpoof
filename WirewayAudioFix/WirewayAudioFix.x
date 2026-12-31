#import <substrate.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <OpenAL/al.h>
#import <OpenAL/alc.h>
#import <pthread.h>

static pthread_once_t audio_init_once = PTHREAD_ONCE_INIT;
static ALCdevice *global_device = NULL;
static ALCcontext *global_context = NULL;

// Forward declarations for original functions
static ALCdevice*(*original_alcOpenDevice)(const ALCchar *devicename) = NULL;
static ALCcontext*(*original_alcCreateContext)(ALCdevice *device, const ALCint *attrlist) = NULL;
static ALCboolean(*original_alcMakeContextCurrent)(ALCcontext *context) = NULL;
static void(*original_alcGetIntegerv)(ALCdevice *device, ALCenum param, ALCsizei size, ALCint *values) = NULL;
static ALCenum(*original_alcGetError)(ALCdevice *device) = NULL;
static ALCboolean(*original_alcCloseDevice)(ALCdevice *device) = NULL;
static ALCboolean(*original_alcDestroyContext)(ALCcontext *context) = NULL;

void audio_init_routine(void) {
  NSLog(@ "[WirewayFix] Initializing OpenAL audio system...");
  // Configure audio session for iOS 10
  AVAudioSession *audioSession = [AVAudioSessionsharedInstance];
  NSError *error = nil;
  @try {
    [
      audioSession setCategory: AVAudioSessionCategoryPlayback
      withOptions: AVAudioSessionCategoryOptionDefaultToSpeaker
      error: &error
    ];
    if(error) {
      NSLog(@ "[WirewayFix] Audio session category error: %@", error);
    }
    [
      audioSession setActive: YES
      error: &error
    ];
    if(error) {
      NSLog(@ "[WirewayFix] Audio session activation error: %@", error);
    }
  }
  @catch(NSException *exception) {
    NSLog(@ "[WirewayFix] Exception setting audio session: %@", exception);
  }
  NSLog(@ "[WirewayFix] Audio session configured");
}
// --- OpenAL Hooks ---
static ALCdevice* my_alcOpenDevice(const ALCchar *devicename) {
  NSLog(
    @ "[WirewayFix] alcOpenDevice called with devicename: %s",
    devicename ? devicename: "NULL"
  );
  pthread_once(&audio_init_once, audio_init_routine);
  // Call original function to get real device
  if(original_alcOpenDevice) {
    ALCdevice *device = original_alcOpenDevice(devicename);
    if(device) {
      NSLog(@ "[WirewayFix] Successfully opened OpenAL device");
      global_device = device;
      return device;
    }
  }
  NSLog(@ "[WirewayFix] WARNING: Failed to open OpenAL device");
  return NULL;
}

static ALCcontext* my_alcCreateContext(ALCdevice *device, const ALCint *attrlist) {
  NSLog(@ "[WirewayFix] alcCreateContext called");
  if(original_alcCreateContext) {
    ALCcontext *context = original_alcCreateContext(device, attrlist);
    if(context) {
      NSLog(@ "[WirewayFix] Successfully created OpenAL context");
      global_context = context;
      return context;
    }
  }
  NSLog(@ "[WirewayFix] WARNING: Failed to create OpenAL context");
  return NULL;
}

static ALCboolean my_alcMakeContextCurrent(ALCcontext *context) {
  NSLog(@ "[WirewayFix] alcMakeContextCurrent called");
  if(original_alcMakeContextCurrent) {
    ALCboolean result = original_alcMakeContextCurrent(context);
    if(result == ALC_TRUE) {
      NSLog(@ "[WirewayFix] Successfully made context current");
    }
    return result;
  }
  return ALC_FALSE;
}

static void my_alcGetIntegerv(ALCdevice *device, ALCenum param, ALCsizei size, ALCint *values) {
  NSLog(@ "[WirewayFix] alcGetIntegerv called with param: 0x%X", param);
  if(original_alcGetIntegerv) {
    original_alcGetIntegerv(device, param, size, values);
  }
  else if(values && size > 0) {
    // Provide sensible defaults if original not available
    for(int i = 0; i < size; i++) {
      values [i] = 0;
    }
  }
}

static ALCenum my_alcGetError(ALCdevice *device) {
  if(original_alcGetError) {
    return original_alcGetError(device);
  }
  return ALC_NO_ERROR;
}

static ALCboolean my_alcCloseDevice(ALCdevice *device) {
  NSLog(@ "[WirewayFix] alcCloseDevice called");
  if(original_alcCloseDevice) {
    return original_alcCloseDevice(device);
  }
  return ALC_TRUE;
}

static ALCboolean my_alcDestroyContext(ALCcontext *context) {
  NSLog(@ "[WirewayFix] alcDestroyContext called");
  if(original_alcDestroyContext) {
    return original_alcDestroyContext(context);
  }
  return ALC_TRUE;
}

// --- AudioSession Hooks (Deprecated API, but still need to handle for old games) ---
static OSStatus my_AudioSessionSetActive(Boolean active) {
  NSLog(@ "[WirewayFix] AudioSessionSetActive called: %d", active);
  // Let the deprecated API succeed silently, but use AVAudioSession instead
  return 0;
}

static OSStatus my_AudioSessionInitialize(
  CFRunLoopRef inRunLoop,
  CFStringRef inRunLoopMode,
  AudioSessionInterruptionListener inInterruptionListener,
  void *inClientData
)
{
  NSLog(@ "[WirewayFix] AudioSessionInitialize called (deprecated API)");
  pthread_once(&audio_init_once, audio_init_routine);
  return 0;
}

static OSStatus my_AudioSessionGetProperty(AudioSessionPropertyID inID, UInt32 *ioDataSize, void *outData) {
  NSLog(
    @ "[WirewayFix] AudioSessionGetProperty called for ID: 0x%X",
    (unsigned int)inID
  );
  if(!outData || !ioDataSize)return 0;
  if(inID == kAudioSessionProperty_CurrentHardwareSampleRate) {
    if(
      *ioDataSize > = sizeof(Float64)
    )
    {
      *(Float64 *)outData = 44100.0;
      *ioDataSize = sizeof(Float64);
      NSLog(@ "[WirewayFix] -> Returning HardwareSampleRate: 44100.0");
    }
  }
  else if(inID == kAudioSessionProperty_CurrentHardwareInputNumberChannels) {
    if(
      *ioDataSize > = sizeof(UInt32)
    )
    {
      *(UInt32 *)outData = 2;
      *ioDataSize = sizeof(UInt32);
    }
  }
  else if(inID == kAudioSessionProperty_CurrentHardwareOutputNumberChannels) {
    if(
      *ioDataSize > = sizeof(UInt32)
    )
    {
      *(UInt32 *)outData = 2;
      *ioDataSize = sizeof(UInt32);
    }
  }
  return 0;
}
%ctor {
  NSLog(@ "[WirewayFix] === WirewayAudioFix Tweak Loading ===");
  // Hook OpenAL functions
  MSHookFunction(
    (void *)alcOpenDevice,
    (void *)my_alcOpenDevice,
    (void **)&original_alcOpenDevice
  );
  MSHookFunction(
    (void *)alcCreateContext,
    (void *)my_alcCreateContext,
    (void **)&original_alcCreateContext
  );
  MSHookFunction(
    (void *)alcMakeContextCurrent,
    (void *)my_alcMakeContextCurrent,
    (void **)&original_alcMakeContextCurrent
  );
  MSHookFunction(
    (void *)alcGetIntegerv,
    (void *)my_alcGetIntegerv,
    (void **)&original_alcGetIntegerv
  );
  MSHookFunction(
    (void *)alcGetError,
    (void *)my_alcGetError,
    (void **)&original_alcGetError
  );
  MSHookFunction(
    (void *)alcCloseDevice,
    (void *)my_alcCloseDevice,
    (void **)&original_alcCloseDevice
  );
  MSHookFunction(
    (void *)alcDestroyContext,
    (void *)my_alcDestroyContext,
    (void **)&original_alcDestroyContext
  );
  // Hook deprecated AudioSession API (for compatibility)
  MSHookFunction(
    (void *)AudioSessionSetActive,
    (void *)my_AudioSessionSetActive,
    NULL
  );
  MSHookFunction(
    (void *)AudioSessionInitialize,
    (void *)my_AudioSessionInitialize,
    NULL
  );
  MSHookFunction(
    (void *)AudioSessionGetProperty,
    (void *)my_AudioSessionGetProperty,
    NULL
  );
  NSLog(@ "[WirewayFix] === Tweak Loaded Successfully ===");
}
