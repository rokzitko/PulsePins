# Quick start

This is the shortest path from a released SD-card image to a validated DE10-Nano and a first digital output.

**Upgrading from 2026.06:** the default internal clock changes from 100 MHz to **125 MHz**. Each output cycle now lasts **8 ns**. If your sequences depend on 10 ns cycles, [select 100 MHz](ppreset.md#runtime-clock-settings) before playing them. Keep the 2026.12 FPGA image and host tools together. Both releases report ABI 6.

## What you need

* a DE10-Nano with its power supply
* a microSD card (8 GB or larger) and card reader
* Ethernet access, or a USB mini cable for the UART console
* optionally, an oscilloscope or logic analyzer for observing the first output

No shield or external wiring is required for the baseline self-test.

## 1. Download and flash the image

Download `pulsepins_2026_12.zip` from the [2026.12 release](https://github.com/rokzitko/PulsePins/releases/tag/2026.12). Compare its SHA-256 with the value on the release page, then extract `pulsepins.img`. On Linux:

```bash
sha256sum pulsepins_2026_12.zip
unzip pulsepins_2026_12.zip
```

Back up the card first. Writing `pulsepins.img` replaces its contents. Use a tool such as BalenaEtcher, Raspberry Pi Imager, or Rufus, then insert the card into the DE10-Nano before applying power.

## 2. Boot and find the board

Connect Ethernet and power on the board. The released image requests an address using DHCP. Its default Ethernet MAC address is `D6:7D:AE:B3:0E:BA`.

Find the assigned address in your router's DHCP lease list. If Ethernet is unavailable, connect through the USB mini port marked `UART`; the [hardware setup](getting_started_hardware.md) page covers the fallback path and board-access details.

## 3. Log in

Connect over SSH, substituting the board's address:

```bash
ssh root@BOARD_IP
```

The released image initially uses:

* user: `root`
* password: `eit`

Change the default password before placing the board on an untrusted network:

```bash
passwd
```

You can also install your public SSH key with `ssh-copy-id root@BOARD_IP` from your development machine.

## 4. Validate the baseline image

Disconnect external circuits from the PulsePins output, valid, and strobe pins, or first verify that they can safely accept generated 3.3 V patterns. The self-tests enable the output drivers and exercise nonzero values even though they do not require external loopback wiring.

On the board, check the installed version and measured clocks:

```bash
pptool
```

On a fresh 2026.12 boot, expect version `2026.12`, ABI `6`, and `freq_meter:` readings near **125 MHz** for `core_clk`, `int_clk`, and `streamer_clk`. An unused `ext_clk` can read zero. If the readings differ, check the [clock settings](ppreset.md#runtime-clock-settings) before generating pulses.

Run the self-tests:

```bash
run_all_tests
```

The command uses the FPGA readback path for internal comparison. Allow several minutes for a full run. It should exit successfully and print `SUCCESS`.

If the check fails, keep the complete output and continue with [Testing procedures](testing.md).

## 5. Generate a first output

PulsePins uses 3.3 V LVTTL signals. Disconnect equipment that must not be driven, then use the [DE10-Nano signal reference](de10_nano_reference.md) or the [PP_PMOD hardware reference](pp_pmod_reference.md) to connect `qout[0]` and ground to a high-impedance scope or logic-analyzer input. Do not apply a direct 50 ohm termination to an unbuffered FPGA pin.

Generate ten 10 ms periods on `qout[0]`, returning the bus to zero afterward:

```bash
ppfg -burst 10 -period 10ms -trig -v1 0x1 -v0 0x0 -t 0x0
```

Expect ten 50% duty-cycle pulses on `qout[0]`; the other output bits remain low. `ppfg` can return to the shell before the hardware burst finishes, so observe the complete ten-period burst rather than treating the prompt as completion. The final value is zero, but the output drivers remain enabled. Follow the [manual cleanup](manual/first_output.md#cleanup) before connecting another driver.

## Optional burn-in

For a longer board check, run:

```bash
run_all_tests_forever
```

The runner stops at the first failed sweep. Current-source builds write summary and per-run logs under `/var/volatile/pulsepins-test-logs`; older images may differ. See [Testing procedures](testing.md) for current log details and reporting options.

## Where to go next

* [Choose the right tool](choose_tool.md) for a task-to-interface map
* [User manual](examples.md) for finite, source-reviewed laboratory workflows
* [Sequencer model](sequencer_model.md) for the data and trigger model
* [Hardware setup](getting_started_hardware.md) for board access and optional hardware
* [Python API](python.md), [C++ API](cpp.md), or [SCPI server](ppscpi.md) for automation
