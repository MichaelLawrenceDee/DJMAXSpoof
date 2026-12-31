#import <substrate.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <OpenAL/al.h>
#import <OpenAL/alc.h>
#import <pthread.h>
#import <dlfcn.h>

// The legacy AudioSession C API (AudioSessionSetActive/Initialize/GetProperty)
// is marked unavailable/deprecated in modern iOS SDKs (incl. the 13.7 SDK used
// by Theos), so referencing the Apple-declared symbols directly causes a
// compile-time availability error. Old games like Wireway still call these at
// runtime though, so we define our own equivalent types/constants and resolve
// the real function addresses with dlsym() instead of linking against them
// directly - dlsym takes a plain string, so no availability check applies.
typedef UInt32 WAF_AudioSessionPropertyID;
typedef void (*WAF_AudioSessionInterruptionListener)(void *inClientData, UInt32 inInterruptionState);

#define WAF_kAudioSessionProperty_CurrentHardwareSampleRate 'chsr'
#define WAF_kAudioSessionProperty_CurrentHardwareInputNumberChannels 'chic'
#define WAF_kAudioSessionProperty_CurrentHardwareOutputNumberChannels 'choc'

typedef UInt32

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
  AVAudioSession *audioSession = [AVAudioSession sharedInstance];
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

static OSStatus my_AudioSessionInitialize(CFRunLoopRef inRunLoop, CFStringRef inRunLoopMode, WAF_AudioSessionInterruptionListener inInterruptionListener, void *inClientData)
{
  NSLog(@ "[WirewayFix] AudioSessionInitialize called (deprecated API)");
  pthread_once(&audio_init_once, audio_init_routine);
  return 0;
}

static OSStatus my_AudioSessionGetProperty(WAF_AudioSessionPropertyID inID, UInt32 *ioDataSize, void *outData) {
  NSLog(
    @ "[WirewayFix] AudioSessionGetProperty called for ID: 0x%X",
    (unsigned int)inID
  );
  if(!outData || !ioDataSize)return 0;
  if (inID == WAF_kAudioSessionProperty_CurrentHardwareSampleRate) {
    if(
      *ioDataSize >= sizeof(Float64)
    )
    {
      *(Float64 *)outData = 44100.0;
      *ioDataSize = sizeof(Float64);
      NSLog(@ "[WirewayFix] -> Returning HardwareSampleRate: 44100.0");
    }
  }
  else if (inID == WAF_kAudioSessionProperty_CurrentHardwareInputNumberChannels) {
    if(
      *ioDataSize >= sizeof(UInt32)
    )
    {
      *(UInt32 *)outData = 2;
      *ioDataSize = sizeof(UInt32);
    }
  }
  else if (inID == WAF_kAudioSessionProperty_CurrentHardwareOutputNumberChannels) {
    if(
      *ioDataSize >= sizeof(UInt32)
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
  // These symbols are unavailable/deprecated in the SDK used to compile this
  // tweak, so we resolve their real addresses by name at runtime via dlsym
  // instead of referencing the Apple-declared externs directly.
  void *audioSessionSetActive_addr = dlsym(RTLD_DEFAULT, "AudioSessionSetActive");
  void *audioSessionInitialize_addr = dlsym(RTLD_DEFAULT, "AudioSessionInitialize");
  void *audioSessionGetProperty_addr = dlsym(RTLD_DEFAULT, "AudioSessionGetProperty");
  if (audioSessionSetActive_addr) {
    MSHookFunction(audioSessionSetActive_addr, (void *)my_AudioSessionSetActive, NULL);
  } else {
    NSLog(@"[WirewayFix] AudioSessionSetActive not found at runtime (OK if game doesn't use it)");
  }

  if (audioSessionInitialize_addr) {
    MSHookFunction(audioSessionInitialize_addr, (void *)my_AudioSessionInitialize, NULL);
  } else {
    NSLog(@"[WirewayFix] AudioSessionInitialize not found at runtime (OK if game doesn't use it)");
  }

  if (audioSessionGetProperty_addr) {
    MSHookFunction(audioSessionGetProperty_addr, (void *)my_AudioSessionGetProperty, NULL);
  } else {
    NSLog(@"[WirewayFix] AudioSessionGetProperty not found at runtime (OK if game doesn't use it)");
  }
  
  NSLog(@ "[WirewayFix] === Tweak Loaded Successfully ===");
}
