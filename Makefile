export THEOS_PACKAGE_SCHEME = rootless
export ARCHS = arm64 arm64e
export TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = rkreader
rkreader_FILES = Tweak.xm
rkreader_CFLAGS = -fobjc-arc -Wno-unused-function -Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-but-set-variable
# Optimise the tweak in every build. The default (debug) build appends
# DEBUG.CFLAGS (-DDEBUG -O0) after the instance CFLAGS, so -O2 there would lose;
# per-file CFLAGS come last on the compiler command line, so this one wins.
# Debug info (-ggdb), -DDEBUG and packaging are unchanged.
Tweak.xm_CFLAGS = -O2
rkreader_FRAMEWORKS = Foundation UIKit QuartzCore

include $(THEOS)/makefiles/tweak.mk
