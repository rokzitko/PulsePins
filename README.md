# PulsePins Pulse Sequencer

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.17903233.svg)](https://doi.org/10.5281/zenodo.17903233)
[![CI](https://github.com/rokzitko/PulsePins/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/rokzitko/PulsePins/actions/workflows/ci.yml)

PulsePins is an open-hardware FPGA pulse sequencer for laboratory timing and digital control. **PulsePins 2026.12 runs at 125 MHz by default**, giving all 32 digital outputs on the DE10-Nano an **8 ns programmable time step**. Use it for triggers, gates and digital buses, or control an external DAC or DDS to generate analog or RF waveforms.

[Download the 2026.12 SD-card image](https://github.com/rokzitko/PulsePins/releases/tag/2026.12) · [Quick start](docs/docs/quick_start.md) · [Release notes](RELEASE-2026.12.md)

The same FPGA image supports [100 MHz operation](docs/docs/ppreset.md#runtime-clock-settings) for existing sequences written for 10 ns cycles. At 125 MHz, a 1 µs pulse takes 125 cycles. At 100 MHz, it takes 100.

From source, use `make de10-32` (default) or `make de10-48` to build matching FPGA and ARM binaries in `.build/32/` or `.build/48/`. **Check the [48-bit pin map](docs/docs/de10_nano_reference.md#48-bit-output-map) before connecting equipment:** the extra outputs replace AUX, four debug signals and external trigger inputs 4–7. The [build guide](docs/docs/build.md#selecting-the-data-width) also covers 16-, 24- and 64-bit development builds.

## Start here

Choose the path that matches what you want to do first:

| Goal | Start here |
| ---- | ---------- |
| Bring up a DE10-Nano | [Quick start](docs/docs/quick_start.md) |
| Choose a command or API | [Tool chooser](docs/docs/choose_tool.md) |
| Follow a complete lab workflow | [Worked examples](docs/docs/examples.md) |
| Understand the sequencer | [Sequencer model](docs/docs/sequencer_model.md) |
| Modify or extend PulsePins | [Hacking guide](HACKING.md) and [extension cookbook](docs/docs/extension_cookbook.md) |

## At a glance

| Item | Released DE10-Nano design |
| ---- | ------------------------- |
| Digital output | 32-bit bus, 3.3 V LVTTL |
| Internal timing | 125 MHz (8 ns per cycle) by default; 100 MHz (10 ns) selectable at runtime |
| Sequence delivery | HPS-driven FIFO or memory-backed DMA transfers up to 512 MB |
| Control | Command-line tools, C++, Python, SCPI-style TCP, and a browser interface |
| Checks | FPGA readback encoder, CRC and FIFO diagnostics, and board self-tests |
| Design files | SystemVerilog/Verilog RTL, software, and KiCad sources under the MIT License |

## Documentation

[User and reference manual](https://auger.ijs.si/pulsepins/site/) ([source](docs/docs/index.md))

Useful contributor documents:

* [Hacking guide](HACKING.md)
* [Contribution guide](CONTRIBUTING.md)
* [Build and deployment](docs/docs/build.md)
* [Development guide](docs/docs/hacking.md)

## Recipes

Reusable command examples for the PulsePins command-line tools are stored in [`recipes/`](recipes/).
These files are separate from `tests/` so test executables and example command invocations are easier to find.

## Related instruments

Two other projects by the same author turn FPGA boards into laboratory instruments. Each has a ready SD-card image and a web page for every instrument:

* [Red Pitaya Lab Instruments](https://auger.ijs.si/rpInstruments/) for the Red Pitaya STEMlab 125-14. Useful beside a pulse sequencer: a [time tagger](https://auger.ijs.si/rpInstruments/time-tagger/), a [photon counter](https://auger.ijs.si/rpInstruments/photon-counter/) and an [arbitrary waveform generator](https://auger.ijs.si/rpInstruments/arbitrary-waveform-generator/). A [timing controller](https://auger.ijs.si/rpInstruments/timing-controller-pulse-sequencer/) adds analog outputs, gated counting and branches on what it measured.
* [RFSoC 4x2 Lab Instruments](https://auger.ijs.si/rfsocInstruments/) for radio frequencies, among them a [pulsed RF transceiver](https://auger.ijs.si/rfsocInstruments/pulsed-rf-transceiver/) for ESR, NV centers and qubits.

## License

This project is released under the MIT License. You may use, copy, modify, merge, publish, distribute, sublicense,
and/or sell the software and FPGA firmware (including RTL sources and generated bitstreams), including in commercial
and closed-source products. The only conditions are that you preserve the original copyright and license notice in all
substantial portions of the software/firmware, and that the software and firmware are provided “as is”, without any
warranty or liability on the part of the authors.

If you use PulsePins in scientific work, please cite:

> R. Žitko, *PulsePins: Open-hardware digital pulse sequencer for time-resolved experiments*, Zenodo (2025), [doi:10.5281/zenodo.17903233](https://doi.org/10.5281/zenodo.17903233).

### BibTeX

```bibtex
@misc{pulsepins_1_0,
  author       = {Žitko, Rok},
  title        = {PulsePins: Open-hardware digital pulse sequencer for time-resolved experiments},
  year         = {2025},
  publisher    = {Zenodo},
  version      = {1.0},
  doi          = {10.5281/zenodo.17903233},
  url          = {https://doi.org/10.5281/zenodo.17903233}
}
```

## Acknowledgments

This project incorporates code from the project [rsyocto](https://github.com/robseb/rsyocto) (c) Robin Sebastian, licensed under the MIT License.
See `third_party/rsyocto/LICENSE` for details.


[Rok Zitko](http://auger.ijs.si/nano), [rok.zitko@ijs.si](mailto:rok.zitko+pulsepins@ijs.si), 2025
