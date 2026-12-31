TARGET := iphone:clang:13.7:7.0
ARCHS = armv7

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = RBHot2LoginFix

RBHot2LoginFix_FILES = RBHot2LoginFix.x
RBHot2LoginFix_FRAMEWORKS = Foundation UIKit Security
RBHot2LoginFix_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk
