# App-injectable build: no Substrate dependency, no preferences.
export THEOS ?= $(HOME)/theos
export TARGET ?= iphone:clang:latest:15.0
export ARCHS = arm64 arm64e

TWEAK_NAME = SBTweakerLite
SBTweakerLite_FILES = Tweak.x
SBTweakerLite_CFLAGS = -fobjc-arc
SBTweakerLite_FRAMEWORKS = UIKit QuartzCore
SBTweakerLite_LOGOS_DEFAULT_GENERATOR = internal
SBTweakerLite_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk

# Copy to dist/ with a sideload-friendly install name, re-signed ad hoc.
after-all::
	@mkdir -p dist
	@cp $(THEOS_OBJ_DIR)/$(TWEAK_NAME).dylib dist/
	@install_name_tool -id @rpath/$(TWEAK_NAME).dylib dist/$(TWEAK_NAME).dylib 2>/dev/null
	@ldid -S dist/$(TWEAK_NAME).dylib
	@echo "==> dist/$(TWEAK_NAME).dylib"
