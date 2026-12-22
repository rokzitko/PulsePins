NR = 35
-include ../width.mk
DATA_WIDTH ?= 32
TARGETHOST ?= de10nano
SCP_TARGET ?= $(TARGETHOST)
TIDBIT_DIR ?= ../tidbit

# Embed the current short git hash into host-side binaries for version/status reporting.
GIT_HASH := $(shell git rev-parse --short HEAD)

# Lua source directory
LUA_DIR := third_party/lua

ALT_DEVICE_FAMILY ?= soc_cv_av
SOCEDS_ROOT ?= $(SOCEDS_DEST_ROOT)
HWLIBS_ROOT ?= $(SOCEDS_ROOT)/ip/altera/hps/altera_hps/hwlib

# Note: gcc-7 does not support the C++ filesystem library
#TOOLCHAIN ?= $(HOME)/gcc-linaro-7.5.0-2019.12-x86_64_arm-linux-gnueabihf
#CROSS_COMPILE ?= $(TOOLCHAIN)/bin/arm-linux-gnueabihf-

CROSS_COMPILE ?= arm-linux-gnueabihf-
GCC_SUFFIX ?= -10

# `SYSROOT` is only meaningful for the ARM cross-build. Leaving it empty allows host-side
# compile checks without emitting a broken `--sysroot=` flag.
ifneq ($(strip $(SYSROOT)),)
CROSSCFLAGS = --sysroot=$(SYSROOT)
CROSSCXXFLAGS = --sysroot=$(SYSROOT)
else
CROSSCFLAGS =
CROSSCXXFLAGS =
endif

BUILD ?= RELEASE

ifeq ($(BUILD),DEBUG)
 OPTIMFLAGS = -g -O3 -Wall -Wextra -fno-omit-frame-pointer -fno-inline \
  -DPPWEBGUI_ENABLE_BACKTRACE -DPP_DEBUG_LOC_BOUNDS
 LINKFLAGS = -g -rdynamic
 # For low-level troubleshooting:
 # DEBUG_FPGA_IO enables tracing out of all memory-mapped I/O to FPGA.
 # DEBUG_CONSTR enables traceing out class constructors.
 #HW_DEBUG += -DDEBUG_FPGA_IO
 #HW_DEBUG += -DDEBUG_CONSTR
else ifeq ($(BUILD),RELEASE)
 OPTIMFLAGS = -O3 -Wall
 LINKFLAGS =
endif

CFLAGS   = $(OPTIMFLAGS) -fPIC
CXXFLAGS = $(OPTIMFLAGS) -DTIDBITNR=${NR} \
  -DPP_DATA_WIDTH=$(DATA_WIDTH) \
  -D$(ALT_DEVICE_FAMILY) \
  -DGIT_HASH=$(GIT_HASH) \
  -I$(TIDBIT_DIR) -I$(LUA_DIR) \
  -I$(HWLIBS_ROOT)/include/ -I$(HWLIBS_ROOT)/include/$(ALT_DEVICE_FAMILY) \
  -I./third_party/hwlib/include/ -I./third_party/hwlib/include/$(ALT_DEVICE_FAMILY) \
  -I./third_party/asio/include -I./third_party \
  -Wformat=0 -std=c++17 -Wno-psabi -Wno-cpp $(HW_DEBUG)
LDFLAGS = $(LINKFLAGS) -Wall -pthread

CXX = $(CROSS_COMPILE)g++$(GCC_SUFFIX)
CC = $(CROSS_COMPILE)gcc$(GCC_SUFFIX)
AR = $(CROSS_COMPILE)ar
RANLIB = $(CROSS_COMPILE)ranlib

ARCH = arm

ifneq ($(MAKECMDGOALS),lint-whitespace)
GCC_VERSION := $(shell $(CXX) -dumpversion | cut -f1 -d.)

# Supported from gcc-8 onwards
ifeq ($(GCC_VERSION),8)
    FSLIB = -lstdc++fs
    LDFLAGS += $(FSLIB)
endif
endif

USE_PREGENERATED ?= 0
# Native and staged builds have width.mk beside their generated header.
HPS_DIR := $(if $(wildcard ../width.mk),..,../.build/$(DATA_WIDTH))

ifeq ($(USE_PREGENERATED),1)
  HPSFILE := artifacts/hps_0.h
  CXXFLAGS += -Iartifacts/
else
  HPSFILE := $(HPS_DIR)/hps_0.h
  CXXFLAGS += -I$(HPS_DIR)
endif

# Main host-tools build. `pptool`, `ppscpi`, `ppwebgui`, and `pllcalc` are cross-compiled for the board, while
# `unit_tests` is intentionally built with the host compiler for fast syntax/API checking.
build: pptool ppscpi ppwebgui pllcalc unit_tests

# Whitespace policy check for project-owned C++ sources.
lint-whitespace:
	python3 ../scripts/check_cpp_whitespace.py .

# Lua core sources
LUA_CORE_SRC := \
  $(LUA_DIR)/lapi.c $(LUA_DIR)/lcode.c $(LUA_DIR)/lctype.c $(LUA_DIR)/ldebug.c \
  $(LUA_DIR)/ldo.c $(LUA_DIR)/ldump.c $(LUA_DIR)/lfunc.c $(LUA_DIR)/lgc.c \
  $(LUA_DIR)/llex.c $(LUA_DIR)/lmem.c $(LUA_DIR)/lobject.c $(LUA_DIR)/lopcodes.c \
  $(LUA_DIR)/lparser.c $(LUA_DIR)/lstate.c $(LUA_DIR)/lstring.c $(LUA_DIR)/ltable.c \
  $(LUA_DIR)/ltm.c $(LUA_DIR)/lundump.c $(LUA_DIR)/lvm.c $(LUA_DIR)/lzio.c \
  $(LUA_DIR)/lauxlib.c $(LUA_DIR)/lbaselib.c $(LUA_DIR)/lcorolib.c $(LUA_DIR)/ldblib.c \
  $(LUA_DIR)/liolib.c $(LUA_DIR)/lmathlib.c $(LUA_DIR)/loslib.c $(LUA_DIR)/lstrlib.c \
  $(LUA_DIR)/ltablib.c $(LUA_DIR)/lutf8lib.c $(LUA_DIR)/loadlib.c $(LUA_DIR)/linit.c

LUA_CORE_OBJ := $(LUA_CORE_SRC:.c=.o)
LUA_LIB      := $(LUA_DIR)/liblua.a

# Build static Lua library
$(LUA_LIB): $(LUA_CORE_OBJ)
	$(AR) rcs $@ $^
	$(RANLIB) $@

$(LUA_DIR)/%.o: $(LUA_DIR)/%.c
	$(CC) $(CROSSCFLAGS) $(CFLAGS) -c $< -o $@

# Targets that run on DE10 board
TARGETS = pptool ppscpi ppwebgui pllcalc

# Multi-call command entry points created as symlinks to `pptool` on the target.
SYMLINKS = pptest ppmstest ppdmatest ppfg ppreset pptrig ppdelay ppqout ppaux ppcounter ppts \
           ppgpsdo pptemp ppfreq ppread ppplay ppvcd pphelloworld ppinfo

PPTOOL_OBJS = pptool.o pptool_streaming.o pptool_measurement.o

pptool: $(PPTOOL_OBJS) $(LUA_LIB)
	$(CXX) $(LDFLAGS)   $^ -o $@ $(FSLIB) $(LUA_LIB)

ASIO_DIR := third_party/asio
ASIO_HEADER := $(ASIO_DIR)/include/asio.hpp

$(ASIO_HEADER):
	git -C "$$(git rev-parse --show-toplevel)" submodule update --init --recursive c++/$(ASIO_DIR)

ppscpi: ppscpi.o
	$(CXX) $(LDFLAGS)   $< -o $@ $(FSLIB)

PPWEBGUI_OBJS = ppwebgui_main.o ppwebgui_app.o ppwebgui_server.o ppwebgui_service.o ppwebgui_service_api.o ppwebgui_json.o ppwebgui_http.o ppwebgui_assets.o ppwebgui_config.o ppwebgui_bootstrap.o
HOST_MAIN_SRCS = $(PPTOOL_OBJS:.o=.cc) ppscpi.cc $(PPWEBGUI_OBJS:.o=.cc) pllcalc.cc
HOST_CHECK_DIR ?= .host-check/$(DATA_WIDTH)
HOST_MAIN_OBJS = $(addprefix $(HOST_CHECK_DIR)/,$(HOST_MAIN_SRCS:.cc=.o))

ppwebgui: $(PPWEBGUI_OBJS)
	$(CXX) $(LDFLAGS)   $^ -o $@ $(FSLIB)

pllcalc: pllcalc.o
	$(CXX) $(LDFLAGS)   $< -o $@ $(FSLIB)

HEADERS = $(wildcard *.hh) $(wildcard *.h) $(wildcard $(TIDBIT_DIR)/*.hh) $(wildcard $(TIDBIT_DIR)/*.h) $(HPSFILE)

# Also rebuild on width switches in a standalone checkout (outside .build).
WIDTH_STAMP = .host-check/width-$(DATA_WIDTH)
$(WIDTH_STAMP):
	mkdir -p .host-check
	rm -f .host-check/width-*
	touch $@
$(PPTOOL_OBJS) $(PPWEBGUI_OBJS) ppscpi.o pllcalc.o unit_tests: $(WIDTH_STAMP)

unit_tests: unit_tests.cc ppwebgui_http.cc ppwebgui_json.cc $(HEADERS) $(ASIO_HEADER)
	g++ $(CXXFLAGS) $(LDFLAGS) unit_tests.cc -o $@

# Host-safe compile-only check for the main board-facing executables.
host-main-compile: $(HOST_MAIN_OBJS)

$(HOST_CHECK_DIR):
	mkdir -p $@

$(HOST_CHECK_DIR)/%.o: %.cc $(HEADERS) $(ASIO_HEADER) | $(HOST_CHECK_DIR)
	$(CXX) $(CROSSCXXFLAGS) $(CXXFLAGS) -c $< -o $@

pptool.o : pptool.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS) $(CXXFLAGS) -c $< -o $@

pptool_streaming.o : pptool_streaming.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

pptool_measurement.o : pptool_measurement.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppscpi.o : ppscpi.cc $(HEADERS) $(ASIO_HEADER)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_main.o : ppwebgui_main.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_service.o : ppwebgui_service.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_service_api.o : ppwebgui_service_api.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_json.o : ppwebgui_json.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_http.o : ppwebgui_http.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_assets.o : ppwebgui_assets.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_config.o : ppwebgui_config.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_bootstrap.o : ppwebgui_bootstrap.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_app.o : ppwebgui_app.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

pllcalc.o : pllcalc.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

ppwebgui_server.o : ppwebgui_server.cc $(HEADERS)
	$(CXX) $(CROSSCXXFLAGS)  $(CXXFLAGS) -c $< -o $@

.PHONY: test clean copy lint-whitespace host-main-compile

test: unit_tests
	./unit_tests

clean:
	rm -rf $(TARGETS) unit_tests *.a *.o .host-check *~
	$(MAKE) -C third_party clean

# Copy the built executables to a live board and recreate the usual `pptool` symlink family.
copy: $(TARGETS)
	scp $(TARGETS) $(SCP_TARGET):
	ssh $(SCP_TARGET) 'for L in $(SYMLINKS); do ln -sf pptool $$L; done'

IMGROOT ?= ../image/ext/home/root
IMAGE_SUDO ?=

# Stage the same executables into the image tree.
copy_img: $(TARGETS)
	$(IMAGE_SUDO) mkdir -p $(IMGROOT)
	$(IMAGE_SUDO) cp -v $(TARGETS) $(IMGROOT)
	for L in $(SYMLINKS); do \
	    $(IMAGE_SUDO) ln -sf pptool "$(IMGROOT)/$$L"; \
	done

# Copy source files to the DE10-Nano for local compilation. This is useful because the board can
# build Python bindings natively and can also rebuild the C++ tools from source when needed.
CPPDIR=c++/
SOURCES=$(HEADERS) $(wildcard *.cc)
MISCFILES=Makefile
copy_sources: $(HPS_DIR)/hps_0.h $(HPS_DIR)/width.mk
	ssh $(SCP_TARGET) mkdir -p $(CPPDIR)
	scp $(SOURCES) $(MISCFILES) $(SCP_TARGET):$(CPPDIR)
	scp $(HPS_DIR)/hps_0.h $(HPS_DIR)/width.mk $(SCP_TARGET):
	$(MAKE) -C third_party/lua clean
	ssh $(SCP_TARGET) "mkdir -p $(CPPDIR)/third_party"
	scp -r third_party/lua-5.5.0 $(SCP_TARGET):$(CPPDIR)/third_party
	ssh $(SCP_TARGET) "cd c++/third_party && ln -fs lua-5.5.0 lua"
	scp -r third_party/asio $(SCP_TARGET):$(CPPDIR)/third_party
	scp third_party/httplib.h $(SCP_TARGET):$(CPPDIR)/third_party
	ssh $(SCP_TARGET) "mkdir -p $(CPPDIR)/third_party/hwlib"
	scp -r third_party/hwlib/include $(SCP_TARGET):$(CPPDIR)/third_party/hwlib
	scp -r include/ $(SCP_TARGET):$(CPPDIR)
	scp -r unit_tests_input/ $(SCP_TARGET):$(CPPDIR)

# Stage the same source bundle into the image tree for image-based rebuild workflows.
copy_sources_img: $(HPS_DIR)/hps_0.h $(HPS_DIR)/width.mk
	$(IMAGE_SUDO) mkdir -p $(IMGROOT)/$(CPPDIR) $(IMGROOT)/$(CPPDIR)/third_party
	$(IMAGE_SUDO) cp -v $(SOURCES) $(MISCFILES) $(IMGROOT)/$(CPPDIR)
	$(IMAGE_SUDO) cp -v $(HPS_DIR)/hps_0.h $(HPS_DIR)/width.mk $(IMGROOT)
	$(MAKE) -C third_party/lua clean
	$(IMAGE_SUDO) cp -r third_party/lua-5.5.0 $(IMGROOT)/$(CPPDIR)/third_party
	$(IMAGE_SUDO) ln -sfn lua-5.5.0 $(IMGROOT)/$(CPPDIR)/third_party/lua
	$(IMAGE_SUDO) cp -r third_party/asio/. $(IMGROOT)/$(CPPDIR)/third_party/asio
	$(IMAGE_SUDO) cp third_party/httplib.h $(IMGROOT)/$(CPPDIR)/third_party
	$(IMAGE_SUDO) mkdir -p $(IMGROOT)/$(CPPDIR)/third_party/hwlib
	$(IMAGE_SUDO) cp -rf third_party/hwlib/include $(IMGROOT)/$(CPPDIR)/third_party/hwlib
	$(IMAGE_SUDO) cp -r include/ $(IMGROOT)/$(CPPDIR)
	$(IMAGE_SUDO) cp -r unit_tests_input/ $(IMGROOT)/$(CPPDIR)
