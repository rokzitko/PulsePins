# SPDX-License-Identifier: MIT
# Copyright (c) 2025 Rok Zitko

PREFIX=pulsepins
SOF=${PREFIX}.sof
RBF=${PREFIX}.rbf

TARGETHOST ?= de10nano
SCP_TARGET ?= $(TARGETHOST)
BOOT_MOUNT ?= /home/root/fat

# Quartus 24.1 matches the generated IP checked by scripts/prepare_dma.py.
QDIR ?= ${HOME}/altera_lite/24.1std/quartus/bin
QUARTUS_ROOT ?= $(abspath ${QDIR}/..)
QSYS_DIR ?= ${QUARTUS_ROOT}/sopc_builder/bin
QUARTUS_SIM_LIB ?= ${QUARTUS_ROOT}/eda/sim_lib
CHECK_QUARTUS_TIMING ?= 1

RM=rm -vf
QSYS ?= time ${QSYS_DIR}/qsys-generate
QSH ?= time ${QDIR}/quartus_sh
SOPC_CREATE_HEADER_FILES ?= ${QSYS_DIR}/sopc-create-header-files
QCPF ?= ${QDIR}/quartus_cpf

QSYSIN=base_hps.qsys
SOPC=base_hps.sopcinfo
QPF=$(abspath ${PREFIX}.qpf)
HPS=hps_0.h
IMAGE_ROOT ?= image
IMGROOT ?= ${IMAGE_ROOT}/ext/home/root
IMAGE_ROOT_ABS = $(abspath ${IMAGE_ROOT})
IMGROOT_ABS = $(abspath ${IMGROOT})
IMAGE_SUDO ?=

SOURCE=$(wildcard *.sv) $(wildcard ../IP/*.v) $(wildcard ../IP/*.sv)
IPSOURCE=$(wildcard ip/*/*.v) $(wildcard ip/*/*.vh) $(wildcard ip/*/*.sv)

# Optional local overrides
-include Makefile.local

DATA_WIDTH ?= 32
WIDTHS := 16 24 32 48 64
ifneq ($(words $(filter $(WIDTHS),$(DATA_WIDTH))),1)
$(error DATA_WIDTH must be one of $(WIDTHS))
endif
ifneq ($(words $(DATA_WIDTH)),1)
$(error Specify exactly one DATA_WIDTH)
endif
export DATA_WIDTH

ifeq ($(wildcard width.mk),)
# Keep Quartus' writable project, Platform Designer outputs and both software
# builds together. Never change the source project when switching profiles.
.DEFAULT_GOAL := all
PROFILE := .build/$(DATA_WIDTH)
GOALS := $(or $(MAKECMDGOALS),all)
.PHONY: de10-32 de10-48 width-check width-check-ip profile print-width clean
de10-32 de10-48:
	$(MAKE) DATA_WIDTH=$(@:de10-%=%) all

print-width:
	@echo $(DATA_WIDTH)

width-check width-check-ip:
	@set -e; for width in $(WIDTHS); do $(MAKE) DATA_WIDTH=$$width $(if $(filter width-check-ip,$@),check-ip,check-profile); done

clean:
	rm -rf $(PROFILE)

FORWARDED := $(filter-out de10-32 de10-48 width-check width-check-ip profile print-width clean,$(GOALS))
ifneq ($(FORWARDED),)
ifeq ($(filter $(DATA_WIDTH),32 48),)
ifneq ($(filter all $(SOF) $(RBF) copy copy_img copy_all copy_all_img copy_all_image copy_boot forcecopy board-smoke,$(FORWARDED)),)
$(error DE10-Nano supports DATA_WIDTH=32 or 48)
endif
endif
.PHONY: $(FORWARDED) run-profile
$(FORWARDED): run-profile
	@:
run-profile: profile
	$(MAKE) -C $(PROFILE) $(FORWARDED)
endif

profile:
	python3 scripts/profile.py $(DATA_WIDTH)
else
include width.mk

.PHONY: c++ board-smoke dev-check timing-check timing-sdc-check timing-matrix playback-matrix runtime-matrix
# Full hardware + host-software build. This is the main project build entry point.
all: ${HPS} ${SOF} ${RBF} c++

c++: ${HPS}
	$(MAKE) -C c++

.PHONY: check-profile check-ip check-tools python-check
check-profile:
	$(MAKE) CROSS_COMPILE= GCC_SUFFIX= USE_PREGENERATED=1 -C c++ test
	$(MAKE) -C ip decoder-icarus preprocessor-icarus combiner/tb_combiner-icarus combiner_comb/tb_combiner-icarus counter/tb_counter_if-icarus misc/tb_crc32-icarus
ifeq ($(DATA_WIDTH),48)
	SIM=icarus ip/combiner_trig/tb_combiner/run3 --define PP_DE10_48
endif
	python3 scripts/check_width.py $(DATA_WIDTH)

check-ip:
	$(MAKE) -C ip SIM=icarus QUARTUS_SIM_LIB="$(QUARTUS_SIM_LIB)" test-icarus-fifo

check-tools:
	$(MAKE) -C tools/rle32_to_vcd check
	$(MAKE) -C tools/spi_payload check-ad9959 check-spi-update-rate

python-check:
	$(MAKE) CROSS_COMPILE= GCC_SUFFIX= USE_PREGENERATED=1 -C python build
	$(MAKE) CROSS_COMPILE= GCC_SUFFIX= USE_PREGENERATED=1 -C python test-host

# Consolidated host-side contributor sanity pass. This intentionally stays in the
# host-safe lane and does not touch the FPGA toolchain or the live board.
dev-check:
	$(MAKE) CROSS_COMPILE= GCC_SUFFIX= USE_PREGENERATED=1 -C c++ host-main-compile unit_tests test
	$(MAKE) -C docs site
	$(MAKE) python-check
	python3 -m py_compile python/test.py python/test_cli.py python/test_scpi_client.py python/test_timeline.py python/pptool.py python/pulsepins/*.py python/examples/*.py tests/test2.py

timing-check:
	python3 scripts/check_quartus_timing.py --root .

timing-sdc-check:
	python3 scripts/check_quartus_timing.py --root . --sdc-only

timing-matrix: timing-sdc-check
	${QDIR}/quartus_sta -t scripts/check_runtime.tcl

playback-matrix: ${SOPC}
	python3 scripts/runtime/simulate.py . $(if $(RUNTIME_OUTPUT),"$(RUNTIME_OUTPUT)") $(if $(RUNTIME_REFERENCE),--reference "$(RUNTIME_REFERENCE)") $(if $(filter icarus,$(SIM)),--icarus "$(QUARTUS_SIM_LIB)")

# A failed timing profile must not prevent the behavioral comparisons.
runtime-matrix:
	$(MAKE) --keep-going timing-matrix playback-matrix

${SOPC}: ${QSYSIN} ${IPSOURCE} $(wildcard *_hw.tcl) pp_width.tcl scripts/prepare_dma.py
	bash -o pipefail -c '${QSYS} --synthesis=VERILOG ${QSYSIN} 2>&1 | tee build-log-qsys'
	python3 scripts/prepare_dma.py || { $(RM) $@; exit 1; }

${SOF}: ${SOPC} ${SOURCE} ${PREFIX}.qsf ${PREFIX}.tcl ${PREFIX}.sdc scripts/check_quartus_timing.py
	@test $(DATA_WIDTH) = 32 -o $(DATA_WIDTH) = 48 || { echo "DE10-Nano supports DATA_WIDTH=32 or 48"; exit 1; }
	bash -o pipefail -c '${QSH} --flow compile ${QPF} 2>&1 | tee build-log-compile'
ifeq ($(CHECK_QUARTUS_TIMING),1)
	python3 scripts/check_quartus_timing.py --root .
endif
	sha256sum ${SOF} >sha256.${SOF}

${HPS}: ${SOPC}
	QUARTUS_ROOTDIR="${QUARTUS_ROOT}" PATH="${QSYS_DIR}:${QDIR}:$$PATH" ${SOPC_CREATE_HEADER_FILES} ${SOPC} --single ${HPS} --module hps_0

${RBF}: ${SOF}
ifeq ($(CHECK_QUARTUS_TIMING),1)
	# A failed timing check leaves a fresh SOF, so a retry can skip its recipe.
	python3 scripts/check_quartus_timing.py --root .
endif
	${QCPF} -c ${PREFIX}.cof
	sha256sum ${RBF} >sha256.${RBF}

# Copy only the FPGA runtime image to a live target board.
copy: ${RBF}
	scp ${RBF} ${SCP_TARGET}:${PREFIX}.rbf

# Copy the FPGA runtime image to the boot partition path on the live target board.
copy_boot: ${RBF}
	ssh ${SCP_TARGET} 'mkdir -p "${BOOT_MOUNT}" && (mountpoint -q "${BOOT_MOUNT}" || mount "${BOOT_MOUNT}")'
	scp ${RBF} ${SCP_TARGET}:${BOOT_MOUNT}/socfpga.rbf

# Stage only the FPGA runtime image into the image tree.
copy_img: ${RBF}
	$(IMAGE_SUDO) mkdir -p ${IMGROOT}
	$(IMAGE_SUDO) cp -v ${RBF} ${IMGROOT}/${PREFIX}.rbf

# Do not check for dependences, force copying the current file
forcecopy:
	scp ${RBF} ${SCP_TARGET}:${PREFIX}.rbf

# Deploy the usual live-board runtime bundle: FPGA image, C++, Python, tests, I2C helpers,
# and shell completion support.
copy_all: copy ${HPS}
	$(MAKE) -C c++ TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy
	$(MAKE) -C c++ TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy_sources
	$(MAKE) -C python TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy_sources
	$(MAKE) -C python TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy_misc
	$(MAKE) -C tests TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy
	$(MAKE) -C I2C TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy
	$(MAKE) -C contrib/completions TARGETHOST=$(TARGETHOST) SCP_TARGET=$(SCP_TARGET) copy


# Stage the same runtime bundle into the image tree instead of pushing it to a board.
copy_all_img: copy_img ${HPS}
	$(MAKE) -C c++ IMGROOT=$(IMGROOT_ABS) IMAGE_SUDO="$(IMAGE_SUDO)" copy_img
	$(MAKE) -C c++ IMGROOT=$(IMGROOT_ABS) IMAGE_SUDO="$(IMAGE_SUDO)" copy_sources_img
	$(MAKE) -C python IMGROOT=$(IMGROOT_ABS) IMAGE_SUDO="$(IMAGE_SUDO)" copy_sources_img
	$(MAKE) -C tests IMGROOT=$(IMGROOT_ABS) IMAGE_SUDO="$(IMAGE_SUDO)" copy_img
	$(MAKE) -C I2C IMGROOT=$(IMGROOT_ABS) IMAGE_SUDO="$(IMAGE_SUDO)" copy_img
	$(MAKE) -C contrib/completions IMGROOT=$(IMAGE_ROOT_ABS)/ext IMAGE_SUDO="$(IMAGE_SUDO)" copy_img

copy_all_image: copy_all_img

# Manual live-board smoke pass against the current build artifacts.
# Use `TARGETHOST=... make board-smoke` to point it at a different board.
board-smoke:
	./scripts/board_smoke.sh "${TARGETHOST}"

# Lint only the top-level Verilog/SystemVerilog files in the repository root.
lint-verilator:
	verilator --lint-only -Wall *.sv

lint-verible:
	verible-verilog-lint --rules=-line-length,-parameter-name-style *.sv

lint: lint-verible

clean:
	${RM} ${SOF} ${RBF} ${HPS}
	${RM} ${PREFIX}*.rpt
	${RM} ${PREFIX}*.done
	${RM} ${PREFIX}*.smsg
	${RM} ${PREFIX}*.summary
	${RM} ${PREFIX}*.jdi
	${RM} ${PREFIX}*.pin
	${RM} ${PREFIX}*.qws
	${RM} ${PREFIX}*.sld
	${RM} hps_sdram_p0_summary.csv
	${RM} base_hps.sopcinfo
	${RM} c5_pin_model_dump.txt
	${RM} ${PREFIX}*_assignment_defaults.qdf
	${RM} qar_info.json
	${RM} -r incremental_db/
	${RM} -r db/
	${RM} -r hps_isw_handoff/
	${RM} -r .qsys_edit/
	${RM} -r base_hps/
	${RM} -r build-log-*
	${RM} -r sha256.pulsepins.rbf sha256.pulsepins.sof
	${RM} -r report_divclk_worst_100.rpt
	${RM} runtime_???_nets_*.rpt runtime_???_setup.rpt
	${RM} -r ip/streamer/.sim/runtime
	${MAKE} -C c++ clean
	${MAKE} -C python clean
	${MAKE} -C ip clean
endif
