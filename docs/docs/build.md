## Build and deployment

PulsePins is built as a combined FPGA hardware, ARM software, and optional image-assembly project.

The main build entry point is the repository root [`Makefile`]({{ source_file("Makefile") }}).

### Selecting the data width

Each build has one sample width. Select it with `DATA_WIDTH` on the command line or in `Makefile.local`. The default is 32. The two DE10-Nano shortcuts build the complete FPGA and ARM software together:

```bash
make de10-32                    # make DATA_WIDTH=32 all
make de10-48                    # make DATA_WIDTH=48 all
make DATA_WIDTH=48 timing-matrix
make DATA_WIDTH=48 SIM=icarus playback-matrix
```

**Check the [pin map](de10_nano_reference.md#48-bit-output-map) before enabling outputs.** The 48-bit design drives 16 pins previously used for other functions. Both designs retain four streamers, 32-bit counts and eight logical trigger bits.

| `DATA_WIDTH` | FPGA ABI | FIFO/DMA bytes per element | `.ppbin` bytes per element | DE10-Nano pin map |
| ---: | ---: | ---: | ---: | --- |
| 16 | 1552 | 12 | 10 | — |
| 24 | 1560 | 12 | 11 | — |
| 32 | 6 | 12 | 12 | original |
| 48 | 1584 | 16 | 14 | expanded |
| 64 | 1600 | 16 | 16 | — |

Use `make DATA_WIDTH=24 hps_0.h c++` or `make DATA_WIDTH=64 check-profile` for development without a board pin map. Only 32 and 48 support DE10-Nano bitstream generation. Width is fixed at compile time. The 32-bit ABI stays at 6; the others use `(6 << 8) | DATA_WIDTH`. The host checks the FPGA ID and ABI at startup.

Run top-level commands from a Git checkout with Python 3 and `rsync`. [`scripts/profile.py`]({{ source_file("scripts/profile.py") }}) stages working sources, including local edits, in `.build/<width>/`. It specializes the writable Qsys and Quartus projects, `pp_width.tcl` and `width.mk`. `PP_DATA_WIDTH` selects the same sample width in SystemVerilog and C++; `PP_DE10_48` selects the board wiring. For example, the 48-bit outputs are `.build/48/pulsepins.rbf`, `.build/48/hps_0.h` and `.build/48/c++/pptool`. Edit the source tree and rerun the top-level command to refresh the staged files. Switching widths needs no clean.

Use the same selection for deployment, e.g. `make DATA_WIDTH=48 copy_all`. It installs `width.mk` alongside `hps_0.h` so native builds pick up the correct width. Reload the FPGA and rebuild the Python modules on the board after changing widths. The image staging tree is shared by default; set an absolute `IMAGE_ROOT` per image if keeping both.

Run [ppinfo](ppinfo.md) on the board to verify the running FPGA width and compare its ABI with the installed executable.

### Top-level build flow

Running `make` at the repository root performs these steps:

1. Generate `base_hps.sopcinfo` from [`base_hps.qsys`]({{ source_file("base_hps.qsys") }})
2. Generate the top-level HPS header `hps_0.h` for compilation; the checked-in pregenerated copy is [`c++/artifacts/hps_0.h`]({{ source_file("c++/artifacts/hps_0.h") }})
3. Compile the [Quartus Prime](https://www.altera.com/products/development-tools/quartus) project into `pulsepins.sof`
4. Run the Quartus timing/report checker
5. Convert the SOF bitstream into `pulsepins.rbf`
6. Build the ARM C++ programs in [`c++/`]({{ source_file("c++/") }})

Relevant targets in [`Makefile`]({{ source_file("Makefile") }}):

* `all` - full hardware + C++ build
* `dev-check` - consolidated local checks
* `check-profile` / `width-check` - C++ tests and vendor-independent RTL checks at the selected width / all five widths
* `check-ip` / `width-check-ip` - Icarus streamer, FIFO and readback tests with the Quartus simulation libraries at the selected width / all five widths
* `python-check` / `check-tools` - native Python binding and client tests / VCD and SPI tool checks for the selected width
* `timing-check` - parse existing Quartus reports and enforce timing signoff checks
* `timing-sdc-check` - parse existing Quartus reports and check only project SDC handling
* `runtime-matrix` - run `timing-matrix` and `playback-matrix` at 100 and 125 MHz on the same generated design
* `board-smoke` - fast manual live-board smoke pass against local build outputs
* `copy` - copy `pulsepins.rbf` to the target board
* `copy_boot` - copy the RBF to the boot partition path
* `copy_all` - copy hardware, C++, Python, tests, and I2C helpers to the target board
* `copy_all_img` / `copy_all_image` - stage the same content into the image tree
* `lint` - run Verible lint on top-level SystemVerilog/Verilog RTL
* `clean` - remove only `.build/$(DATA_WIDTH)`; for example, `make DATA_WIDTH=48 clean`

For a quick manual live-board regression pass after the build outputs already exist, use `make board-smoke`. That target wraps [`scripts/board_smoke.sh`]({{ source_file("scripts/board_smoke.sh") }}), redeploys the local `pulsepins.rbf` bitstream and `pptool`, `ppscpi`, and `ppwebgui` binaries, reloads the FPGA, and runs a small finite smoke sequence against the board plus the two network services, including a few selected failure-path checks (`ppscpi` error queue, `ppwebgui` HTTP `400`, and `ppwebgui` HTTP `504`). It does not rebuild those build outputs first. Override the target board with `TARGETHOST=...` when needed.

For the normal local contributor checks, use:

```bash
make dev-check
```

That target runs C++, documentation, and Python checks without running the FPGA build or accessing a live board.

### FPGA hardware build

The experimental DMA build registers burst selection alongside the mSGDMA
length and address counters. Use `make hps_0.h` to generate the system before
simulation or fitting. After a manual Platform Designer regeneration, run
`DATA_WIDTH=48 python3 scripts/prepare_dma.py` once on fresh generated sources inside `.build/48/` (substitute the selected width). The helper
checks the exact Quartus 24.1 modules and configured parameters, and rejects
unknown versions. The 256-beat boundary rule, address progression and transfer
length range are the same as in the original full-word reader. The pending
read count compresses posted words and a simultaneous return before one
11-bit addition. Throttling still uses the updated count on the same edge.
The reader tracks zero remaining bytes alongside the original length
register, accounting separately for a single-word prefix, a full block
and a short final burst. Completion and descriptor acceptance retain
their original cycles, including reset and flush.
The 1024-word DMA output buffer prefetches into four rotating slots inside
that capacity. An accepted write takes three edges to become visible in
an empty queue. Downstream stalls now stop the local head without driving
the M10K read address or the memory output enable.

The same preparation step binds the full 128-bit HPS AXI3 pipeline to
`ip/pp_response_bridge/pp_host_bus.sv` after checking the generated
interconnect and router. The original fabric is saved with a `.v.vendor`
suffix. The independent read and write sequencers serialize beats within
each direction, so a busy FIFO can still coexist with reads on other
branches. Peripheral commands use byte addresses and 32-bit subwords.
Descriptor writes use the original 128-bit port and all 16 byte enables.
On the four ordinary branches the write response waits for the downstream
completion, including the last enabled word in a burst. The descriptor
slave completes on acceptance. This trades more host cycles for simpler
routing and leaves the DMA payload path separate.

Each ordinary branch has a single registered command slot. The bridge
holds address, enables and data stable until the slave accepts the
command and stalls the upstream port while occupied. The sequencer
waits for the separate response before issuing another command there.
This also serializes target changes on that branch. The preparation
step checks the sequencer, bridge and generated components before setting
`ENFORCE_ORDER=0` on those four traffic limiters. Their destination
comparison cannot stall a valid command when only one can be outstanding.
Recheck this property before changing the number of owners or in-flight
commands. The response pipeline and its backpressure remain in use.

The 32-bit lightweight HPS pipeline uses `pp_light_bus.sv` behind the same
AXI3 channel buffers. The sequencers retain one burst per direction and
arbitrate only for the same peripheral. PIO and system ID reads have one
wait cycle. The ADC uses its wait request, and the PLL read response is
captured on data valid. The address map, peripheral widths, and default
route through the PLL bridge follow the checked 24.1 router.

The generated 13.1 burst converters compare uncompressed lengths before
decrement and calculate the final segment in parallel with the byte-count
mux. The packet boundaries, data, wrap rules and backpressure are preserved.
The two HPS SDRAM adapters have an all-ones constant input wrap field.
Their segment length uses the reset or disabled distance case without a
second address subtraction. The address update itself remains intact.

The two-channel Avalon-ST packer assembles three 32-bit words per element
through 32-bit data, or four words for 48- and 64-bit data. A registered
flag identifies the input slot that needs the next output slot. Each
source retains its own partial element across switches. The input and output slots preserve the generated
handshake, word order and two-cycle reset initialization.

The CPU FIFO source adapter computes its push-only full flag in parallel
with downstream ready. A simultaneous transfer retains the original fill
level and the adapter still reloads its synchronous RAM after the last word.

The FPGA build depends on:

* top-level project files at the repository root
* generated Platform Designer/Qsys outputs
* IP sources under [`ip/`]({{ source_file("ip/") }})
* `*_hw.tcl` integration files used by the Quartus system description

Platform Designer/Qsys is Intel/Altera's system-integration tool for assembling FPGA IP blocks, interconnects, clocks, resets, and HPS-to-FPGA interfaces into the generated hardware system.

Important outputs in `.build/<width>/`:

* `base_hps.sopcinfo` - system description generated from [`base_hps.qsys`]({{ source_file("base_hps.qsys") }})
* top-level generated `hps_0.h` - HPS/FPGA address map header consumed by normal hardware/C++ builds; the checked-in pregenerated copy is [`c++/artifacts/hps_0.h`]({{ source_file("c++/artifacts/hps_0.h") }})
* `pulsepins.sof` - SRAM Object File; Quartus-generated volatile FPGA programming image used for direct FPGA programming/debug loading
* `pulsepins.rbf` - Raw Binary File; compact FPGA configuration bitstream used for boot/runtime deployment, including `FPGA-writeConfig` and boot-partition workflows

`QDIR` defaults to `~/altera_lite/24.1std/quartus/bin`. Override it on the `make` command line or in `Makefile.local` for another Quartus 24.1 installation. Qsys tools are resolved from the sibling `sopc_builder/bin` directory through `QUARTUS_ROOT` and `QSYS_DIR`, so the FPGA build does not rely on global `PATH` for Quartus tools. By default, the top-level FPGA build runs [`scripts/check_quartus_timing.py`]({{ source_file("scripts/check_quartus_timing.py") }}) after Quartus compilation and before RBF conversion, including on retries that reuse an existing SOF. A failed check leaves any previous RBF in place. Use `make CHECK_QUARTUS_TIMING=0` only for local/debug builds where timing signoff should be skipped deliberately.

Clocking is a central part of the hardware build. The hardware design uses PLL-generated `core_clk` and `int_clk`, a
selectable `streamer_clk` path, and explicit top-level timing constraints in [`pulsepins.sdc`]({{ source_file("pulsepins.sdc") }}). For the detailed clocking
model and software clock control, see `clock_domain.md`.

After a Quartus build, run `make timing-check` from the repository root to re-check existing reports without rebuilding. The checker verifies the native periods of both PLL outputs and the internal streamer clock after the mux. It reports the worst setup slack for the core and streamer across four corners. Ignored project SDC constraints, missing generated clocks, PLL clock cross-check warnings, unconstrained paths or negative slack fail the check. Use `make timing-sdc-check` for just the SDC and clock checks.

Both PLLs start at **125 MHz (8 ns)**. To leave room for future logic, the fitter
targets 1 ns of extra setup margin within `core_clk` and `STREAMER_FROM_INT`.
TimeQuest reports the actual slack with normal PLL-derived uncertainty. Check
both margins after each fit; the fitter target is not a guaranteed minimum.

For detailed post-fit diagnostics, run `quartus_sta -t report_divclk.tcl` from the fitted `.build/<width>/` directory. `report_divclk_worst_100.rpt` lists up to 100 distinct setup and recovery endpoints per slow corner for the core PLL and the internal streamer clock after the clock mux. It also reports the worst setup path into the decoder, replay preprocessor, output combiner, CRC and selected counters even when other logic dominates the clock-wide reports.

### Comparing runtime clock profiles

After each full fit, run `make DATA_WIDTH=48 runtime-matrix` (or use 32). It needs the Quartus
database and matching `base_hps/synthesis` output. Playback defaults to Questa with `altera_mf_ver` and
`lpm_ver` mapped. `SIM=icarus` uses the Quartus Verilog libraries in `QUARTUS_SIM_LIB`
(default `$(QUARTUS_ROOT)/eda/sim_lib`) and adapts unsupported vendor syntax only in the simulation directory.
The two checks run independently, so a failing timing profile still
gets a playback test. The target exits nonzero if either check fails.

* `make timing-matrix` checks the project SDC and runs
  [`scripts/check_runtime.tcl`]({{ source_file("scripts/check_runtime.tcl") }}).
  It analyzes the native 125 MHz clocks first, then applies 100 MHz (`N,M,C = 5,40,4`)
  to both PLLs in memory. PLL ratio cross-check warnings are expected only during
  the 100 MHz override. It verifies the core, internal and muxed streamer periods
  and prints the four-corner minimum slacks in ns. Negative slack includes the number
  of failing endpoints and total negative slack per corner, counting each endpoint once.
  `runtime_<MHz>_setup.rpt` lists failing setup paths; `runtime_<MHz>_nets_*.rpt`
  includes the 128 [reload acknowledgement bits](clock_domain.md).
  `quartus_sta -t scripts/check_runtime_125.tcl` still checks just 125 MHz.
  Use `make timing-check` for native build signoff, including unconstrained paths.
* `make playback-matrix` runs the [generated-system bench]({{ source_file("scripts/runtime/playback.sv") }}).
  An AXI3 host drives the generated fabric, one streamer via mSGDMA with a stalled SDRAM
  model and three via FIFO writes. The bench checks 8,320 consecutive samples per
  channel against an independent decoder, the combined output, strobe timing, CRCs,
  gate pauses, retrigger, termination, underrun policies and write ordering with a full FIFO.
  It records each cycle from trigger activation and compares the two traces. These
  are functional simulations; the physical timing margins come from STA.

Save traces in a new directory for the reference fit, then point the next fit at it:

```bash
make runtime-matrix RUNTIME_OUTPUT=/path/to/reference-traces
# In the next fitted project:
make runtime-matrix RUNTIME_REFERENCE=/path/to/reference-traces
```

By default the bench prints a fresh directory under `.build/<width>/ip/streamer/.sim/runtime/`.
`RUNTIME_REFERENCE` compares each rate with its corresponding reference, allowing
setup transactions to take different numbers of clocks before activation.

For physical validation, copy [`board.sh`]({{ source_file("scripts/runtime/board.sh") }})
and [`replay.py`]({{ source_file("scripts/runtime/replay.py") }}) together to the
DE10-Nano. Run the script from a bundle containing one RBF, matching ARM tools and
command links, and a `SHA256SUMS` manifest. Supply the `SYSID_TIMESTAMP` from that
fit's `hps_0.h` as an epoch value. For example, with the matching header in the bundle:

```bash
stamp=$(awk '$2 == "SYSID_TIMESTAMP" {print $3}' hps_0.h)
./board.sh "$stamp" all
./board.sh "$stamp" 125 setup-only
# For a 48-bit bundle instead:
DATA_WIDTH=48 ./board.sh "$stamp" all
```

`all` runs 100 MHz followed by 125 MHz. Each rate reloads the same image, selects
the internal clock, checks the timestamp and ABI, programs the internal PLL before
the core PLL when slowing down, and verifies both register readbacks and all three
frequency meters after S2F reset. `setup-only` stops there. Full sweeps use the
board's Python bindings to trigger four streams together. Complementary replay words
keep the combined readback short while every channel changes on each sample. The test
checks each channel's CRC and FIFO counts, the combined values, and exactly one
8,320-clock packet with no gap. It then runs `/home/root/run_all_tests`, restoring the
requested rate when `testqout` calls `ppreset`. Logs and test reports are saved under
`/var/volatile/pp-<MHz>.*`. A failed test makes the sweep exit nonzero after the remaining
rates. The last selected rate stays active.

### C++ build

The ARM software lives in [`c++/`]({{ source_file("c++/") }}).

Use `make DATA_WIDTH=48 c++` from the repository root to generate the header and build the ARM programs in `.build/48/c++/`. Direct `make -C c++` and `make -C python` builds in a checkout use `.build/<width>/hps_0.h` unless `USE_PREGENERATED=1` is given. Pass `DATA_WIDTH` explicitly to subdirectory builds; `Makefile.local` applies to root commands. On the board, `width.mk` selects the installed width.

Key targets in [`c++/Makefile`]({{ source_file("c++/Makefile") }}):

* `build` - build `pptool`, `ppscpi`, `ppwebgui`, `pllcalc`, and `unit_tests`
* `copy` - copy the executables to the target board and create the usual symlinks to `pptool`
* `copy_sources` - copy source files for target-board rebuilds
* `copy_img` / `copy_sources_img` - stage executables or sources into the image tree

The build expects:

* top-level generated `hps_0.h` from the hardware build; builds on a development machine use the checked-in pregenerated [`c++/artifacts/hps_0.h`]({{ source_file("c++/artifacts/hps_0.h") }}) with `USE_PREGENERATED=1`
* SoC EDS / hwlib headers
* the Lua sources vendored under [`c++/third_party/lua`]({{ source_file("c++/third_party/lua/") }})

The DMA-backed streamer uses the FPGA design's Intel/Altera Modular Scatter-Gather DMA block through the HPS-side [`streamer_dma.hh`]({{ source_file("c++/streamer_dma.hh") }}) wrapper, so DMA support depends on both the generated hardware address map and the SoC EDS / hwlib-facing build environment.

By default the build is cross-compiling for ARM, but the sources are also structured so they can be copied to the board and built there.

`ppwebgui` and `pllcalc` are standalone executables like `ppscpi`, not `pptool` symlink modes. They are included in the normal `build` and `copy` targets.

The C++ side also participates in clock configuration. The `FPGA` wrapper and PLL helper classes can reconfigure the
internal PLLs and switch the active streamer clock source, so clocking should be thought of as a hardware/software
boundary rather than a purely RTL concern.

The C++ ownership split is deliberate:

* [`c++/startup.hh`]({{ source_file("c++/startup.hh") }}) applies the common startup behavior
* [`c++/options.hh`]({{ source_file("c++/options.hh") }}) resolves CLI/environment clocking choices into typed policy objects
* [`c++/fpga.hh`]({{ source_file("c++/fpga.hh") }}) owns top-level source switching and shared hardware state
* [`c++/pll_clk.hh`]({{ source_file("c++/pll_clk.hh") }}) owns PLL reconfiguration wrappers

### Python bindings

The Python bindings live in [`python/`]({{ source_file("python/") }}) and are built with CMake and nanobind. A board-native build needs both `pytest` and `nanobind` installed in the active Python environment.

Production Python builds are expected to happen on the DE10-Nano board itself.
Development-machine builds are useful for syntax/import/API testing, but true Python cross-
compilation is not supported.

The [`python/Makefile`]({{ source_file("python/Makefile") }}) provides:

* `build` - configure and build the extension modules under `python/build`
* `test` - run the full Python test suite, including board-backed tests
* `test-host` - run only the Python tests that do not require a board (`-m "not hardware"`)
* `copy_sources` / `copy_misc` - copy sources to the target board
* `copy_sources_img` - stage the sources into the image tree

The CMake configuration builds two modules:

* `pp`
* `pp_impl`

The `pp` module is split across multiple translation units: [`python/pp.cc`]({{ source_file("python/pp.cc") }}) contains the nanobind module entry point, while the actual bindings live in [`python/pp_bind_*.cc`]({{ source_file("python/") }}).

### IP-level simulation/testbenches

[`ip/Makefile`]({{ source_file("ip/Makefile") }}) delegates to IP subdirectories and is mainly used for RTL testbenches.

Running `make -C ip test` executes the integrated per-IP test targets for directories such as:

* `combiner`
* `combiner_comb`
* `combiner_trig`
* `counter`
* `rl_encoder_if`
* `st_mux`
* `streamer`
* `ts_core`

### Image assembly

The `image/` directory stages files into an SD-card image tree for the DE10-Nano.

The top-level `copy_all_img` target populates `image/ext/home/root/` with:

* the FPGA RBF image
* C++ executables and source trees
* Python sources
* tests
* I2C helpers

The image workflow expects an external base image and additional binary assets that are not stored in this repository.
Set `DATA_WIDTH` in `Makefile.local` or export it to the shell before running the [image scripts]({{ source_file("image/README.md") }}). For 48 bits, `4b_copy_python` uses `$HOME/yocto/48/python/`; skip that step and rebuild on the board if you lack matching binaries. `C_copy_rbf` uses the selected profile for the boot partition.

For 2026.12, the boot partition's `socfpga.rbf` and `/home/root/pulsepins.rbf` are identical. The matching `/home/root/hps_0.h` identifies the fit with `SYSID_TIMESTAMP` `1797929460` and ABI 6. The [release notes]({{ source_file("RELEASE-2026.12.md") }}) list the ZIP and bitstream checksums. A new fit will have its own timestamp and checksums.

Use `IMAGE_ROOT=/path/to/image make copy_all_img` to stage into a different image tree. `IMGROOT` remains the home-root staging path and defaults to `$(IMAGE_ROOT)/ext/home/root`.

### Recommended workflows

Hardware + software build:

```bash
make
```

Copy the complete board bundle to the target board:

```bash
make copy_all
```

`make copy_all` copies the new bitstream and software but does not program the FPGA. From the root home directory on the board, load the copied bitstream before testing the updated software:

```bash
FPGA-writeConfig -f pulsepins.rbf
```

Treat this reload as required after `make copy_all`; otherwise the new executables may run against a stale or ABI-incompatible FPGA image. Then run the appropriate checks from [Testing procedures](testing.md).

Deployment targets use `TARGETHOST` as the board host name and `SCP_TARGET` as the exact ssh/scp destination. By default `SCP_TARGET=$(TARGETHOST)`; override `SCP_TARGET=user@host` when the copy user or ssh destination differs from the board host name.

This also installs the Bash-completion file for the `pptool` command family onto the live board under `/etc/profile.d/pulsepins-completion.sh`.

Install Bash completion for the `pptool` command family on the live board:

```bash
sudo ./scripts/install_bash_completion.sh
```

The prepackaged quick-start SD-card images already ship with this completion installed, so the installer is only needed for manually provisioned systems.

If you stage a board image through the repository Makefiles, `make copy_all_img` (or `make copy_all_image`) also stages the same completion file into `image/ext/etc/profile.d/pulsepins-completion.sh`.

Build only the Python bindings:

```bash
make -C python USE_PREGENERATED=1 build
```

`USE_PREGENERATED=1` selects the checked-in pregenerated [`c++/artifacts/hps_0.h`]({{ source_file("c++/artifacts/hps_0.h") }}) instead of the top-level generated header; use it when the generated header is unavailable.

Run RTL testbenches:

```bash
make -C ip test
```
