TARGET := iphone:clang:13.7:4.0
ARCHS = arm64 armv7

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = WirewayAudioFix

WirewayAudioFix_FILES = WirewayAudioFix.x
WirewayAudioFix_FRAMEWORKS = AudioToolbox OpenAL AVFoundation CoreAudio
WirewayAudioFix_CFLAGS = -fobjc-arc -fno-modules -std=c99

include $(THEOS_MAKE_PATH)/tweak.mk
