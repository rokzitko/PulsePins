# PulsePins 2026.12

**125 MHz is now the default on the DE10-Nano.** All 32 digital outputs have an **8 ns programmable time step**, down from 10 ns in 2026.06. Both 125 MHz and 100 MHz are validated on the same FPGA design. You can switch between them without reloading the bitstream.

## Upgrading from 2026.06

A sequence of 100 cycles now takes 800 ns instead of 1 µs. To keep the original duration, [select 100 MHz](https://auger.ijs.si/pulsepins/site/ppreset/#runtime-clock-settings) or [convert the timed runs](https://auger.ijs.si/pulsepins/site/manual/text_sequence/#converting-a-100-mhz-sequence) to 125 MHz. For example, `d 125 0x1` holds bit 0 high for 1 µs at 125 MHz.

- Use `125M` or `100M` for both PLLs in the command-line tools or the [web interface](https://auger.ijs.si/pulsepins/site/ppwebgui/). Stop playback before switching. Check `core_clk`, `int_clk` and `streamer_clk` with `pptool` after a reset.
- Live Python timelines query the board. For an [offline preview](https://auger.ijs.si/pulsepins/site/python/#timing-and-vcd-previews) at 125 MHz, pass `--clock-hz 125000000`.
- The host/FPGA ABI remains **6**. Keep the FPGA image and software from this release together.

## Other changes

- The streamer and DMA paths meet the faster clock target while preserving playback cycle counts. PLL configuration now checks the fitted VCO divider and waits for lock before register access.
- The [AD9959 examples](https://github.com/rokzitko/PulsePins/blob/2026.12/tools/spi_payload/README) cover four-channel DDS programming, measured sweeps and SPI burst tests. Use the 100 MHz streamer setting to reproduce those timings.
- RTL tests now check that required scenarios actually ran. The [runtime checks](https://auger.ijs.si/pulsepins/site/build/#comparing-runtime-clock-profiles) compare playback at both rates.

## DE10-Nano SD-card image

Download [pulsepins_2026_12.zip](https://github.com/rokzitko/PulsePins/releases/download/2026.12/pulsepins_2026_12.zip), verify its SHA-256, then extract `pulsepins.img` and write it to a microSD card (8 GB or larger). Follow the [quick start](https://auger.ijs.si/pulsepins/site/quick_start/) for login, self-tests and a first finite pulse.

- ZIP SHA-256: `c91e91f467dcce3cdfe52cd85b77e9d90d7e7ee5cdc2b278d0e3ca1c266ebf9c`
- Extracted image SHA-256: `5001d15f6ab461834f197af36979709f26d94cb88acc99e041a96ce18406df75`
- FPGA bitstream SHA-256: `b96da27dc3eb14256892b47bae30dbf6f4576195fe54f277d7ceaf8980520048`
- Bitstream timestamp: `1797929460` (2026-12-22 08:51:00 UTC)
- ARM tools and Python 3.8 bindings: [51b5d7c](https://github.com/rokzitko/PulsePins/commit/51b5d7c26fc5e7c6a7292557ef8d67e51a10807e)

## Validation

The packaged FPGA fit passed four-corner timing checks at 125 MHz. Worst setup slack was **+0.456 ns** for the core and **+1.041 ns** for the internal streamer. Generated-system simulations at both rates matched the [reference design](https://github.com/rokzitko/PulsePins/commit/072f435ba78323abf87450ddf91831631c7b2cb5) cycle for cycle, including trigger and gate behavior, retriggering, no-strobe records, termination, underruns, pseudo-random data, variable shifts and combined output.

The SD image uses the original rsyocto base, support packages from the checksum-verified 2026.06 image and newly built ARM tools and Python bindings. Offline checks covered both filesystems, the boot and runtime bitstreams, and the ZIP contents. All 200 C++ tests passed on the host. All 106 non-hardware Python tests passed on the host and under ARM emulation with the release filesystem.

The assembled image has not been boot-tested on a board. It retains rsyocto's small FAT32 boot partition. `fsck.fat` reports a low cluster count on both the original and release images and completes successfully.
