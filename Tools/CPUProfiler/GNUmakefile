#
# ProjectCenter CPU Profiler
#
ifeq ($(GNUSTEP_MAKEFILES),)
 GNUSTEP_MAKEFILES := $(shell gnustep-config --variable=GNUSTEP_MAKEFILES 2>/dev/null)
endif
include $(GNUSTEP_MAKEFILES)/common.make

APP_NAME = CPUProfiler
CPUProfiler_OBJC_FILES = CPUProfiler_main.m PCProfile.m PCProfileRecorder.m

GNUSTEP_APPLICATION_THEME ?= GTK4Native
include $(GNUSTEP_MAKEFILES)/application.make
