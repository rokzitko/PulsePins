# PulsePins manual

PulsePins is an open-hardware FPGA pulse sequencer for laboratory timing and digital control. **PulsePins 2026.12** drives 32 digital outputs on the [DE10-Nano](https://www.terasic.com.tw/cgi-bin/page/archive.pl?Language=English&CategoryNo=167&No=1046) with 3.3 V LVTTL signaling and an **8 ns programmable time step**.

[Download 2026.12 and read the release notes](https://github.com/rokzitko/PulsePins/releases/tag/2026.12) · [Quick start](quick_start.md) · [Source code](https://github.com/rokzitko/PulsePins)

For a source build, [choose 32 or 48 outputs](build.md#selecting-the-data-width). Check the [48-bit pin map](de10_nano_reference.md#48-bit-output-map) before connecting equipment: the extra outputs use the AUX pins, four debug pins and external trigger inputs 4–7.

## What changed in 2026.12

The core and internal streamer now run together at **125 MHz** by default. The same FPGA image supports two validated internal clock settings:

| Internal clocks | Time per output cycle | Cycles for a 1 µs pulse |
| --------------- | --------------------- | ----------------------- |
| 125 MHz (default) | 8 ns | 125 |
| 100 MHz | 10 ns | 100 |

If you are upgrading from 2026.06, [select 100 MHz](ppreset.md#runtime-clock-settings) to keep the duration of existing cycle counts, or [convert the counts](manual/text_sequence.md) for 125 MHz. Check the `streamer_clk` reading printed by `pptool` before running an experiment.

## Start by goal

| Goal | Start with |
| ---- | ---------- |
| Set up a released image and validate a board | [Quick start](quick_start.md) |
| Resolve network, UART, or optional-hardware setup | [Hardware setup](getting_started_hardware.md) |
| Generate, capture, or measure a signal | [Choose the right tool](choose_tool.md) |
| Follow a complete laboratory workflow | [User manual](examples.md) |
| Automate an experiment | [Python API](python.md), [C++ API](cpp.md), or [SCPI server](ppscpi.md) |
| Understand the data, trigger, and timing model | [Sequencer model](sequencer_model.md) |
| Find board pins and electrical behavior | [DE10-Nano signal reference](de10_nano_reference.md) |
| Build, test, or extend the project | [Contributor overview](hacking.md) and [Build and deployment](build.md) |

## Manual sections

| Section | What it contains |
| ------- | ---------------- |
| Get started | first-board setup, tool selection, and finite user-manual procedures |
| Command line | generation, playback, capture, measurement, and diagnostic commands |
| Interfaces | C++, Python, SCPI, and browser control |
| Hardware | DE10-Nano signals and optional shield designs |
| Architecture | sequence semantics, streamer internals, clocking, routing, and measurement IP |
| Develop and test | builds, validation, extension guidance, and contribution workflows |

The [sequencer model](sequencer_model.md) explains how compact run-length-encoded elements become triggered output updates. Detailed subsystem pages then document the corresponding RTL, registers, software interfaces, timing behavior, and diagnostics.

## Related instruments

Two other projects by the same author turn FPGA boards into laboratory instruments. Each has a ready SD-card image and a web page for every instrument:

* [Red Pitaya Lab Instruments](https://auger.ijs.si/rpInstruments/) for the Red Pitaya STEMlab 125-14. Useful beside a pulse sequencer: a [time tagger](https://auger.ijs.si/rpInstruments/time-tagger/), a [photon counter](https://auger.ijs.si/rpInstruments/photon-counter/) and an [arbitrary waveform generator](https://auger.ijs.si/rpInstruments/arbitrary-waveform-generator/). A [timing controller](https://auger.ijs.si/rpInstruments/timing-controller-pulse-sequencer/) adds analog outputs, gated counting and branches on what it measured.
* [RFSoC 4x2 Lab Instruments](https://auger.ijs.si/rfsocInstruments/) for radio frequencies, among them a [pulsed RF transceiver](https://auger.ijs.si/rfsocInstruments/pulsed-rf-transceiver/) for ESR, NV centers and qubits.

![PulsePins logo](img/pulsepins.jpg){: .heartbeat style="height:100px;width:100px"}
{ .blink-img }
