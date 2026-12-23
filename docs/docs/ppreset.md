# ppreset

`ppreset` pulses the FPGA S2F reset and resets streamer 1 through the normal single-streamer bring-up path.

Use it when you want to return the primary streamer to a known idle state after an aborted run, an infinite/retriggered sequence, a manual trigger experiment, or a command that intentionally skipped normal cleanup.

## Syntax

```bash
ppreset [options]
```

## What It Does

`ppreset` uses the same shared startup path as the other `pptool`-family commands, then constructs the standard single-streamer helper.

The command:

* always performs an FPGA S2F reset during startup, equivalent to passing `-reset_FPGA`
* selects the requested clock source, then applies any requested PLL profiles
* programs the streamer initial output value, defaulting to `0`
* asserts the physical output enable (`oe`)
* selects FIFO input on streamer 1 and disables output gating
* restores the streamer's software-visible control word to its persistent defaults
* pulses the streamer reset bit, invalidating all replay slots

This is a streamer/runtime reset, not a bitstream reload. It does not reprogram `pulsepins.rbf`, and it does not directly reset readback or counter state.

`ppreset` is not a high-impedance operation: it asserts physical output enable and actively drives the selected `-i` value. To stop the streamer at zero and then release the bidirectional `qout`, `qout_valid`, and `qout_strobe` pins before connecting another driver, use:

```bash
ppreset -i 0x0
ppread -oe 0 -hard-timeout 100ms
```

The bounded `ppread` invocation changes `oe` to input mode and exits after the hard timeout; power-down is an alternative when changing wiring.

## Common Options

Streamer reset options:

* `-i VALUE`: set the idle/initial output value used after reset

Shared startup options that are often relevant before a reset:

* `-core_pll PROFILE`: configure `core_clk`
* `-int_pll PROFILE`: configure the internal candidate streamer clock
* `-int_clk`: select the internal streamer clock path
* `-ext_clk`: select the external streamer clock path
* `-clk N`: select a raw clock mux value
* `-reset_FPGA`: accepted for consistency; `ppreset` performs this reset even when the option is omitted
* `-dark_mode`: disable status LEDs during startup

## Runtime clock settings

PulsePins 2026.12 starts at **125 MHz (8 ns per cycle)**. With the internal source selected, `streamer_clk` follows `int_clk`. An S2F reset, including an explicit source selection, can restore either PLL to 125 MHz. Stop playback before changing clocks. `ppreset` drives the outputs, so disconnect any conflicting drivers first.

`PP_CORE_PLL` and `PP_INT_PLL` supply default profiles for every invocation. To select the internal source and slow both clocks to 100 MHz once, lower the streamer clock before the core clock:

```bash
unset PP_CORE_PLL PP_INT_PLL PP_RESET_FPGA PP_INT_CLK PP_EXT_CLK PP_CLK
ppreset -int_clk
pptool -int_pll 100M
pptool -core_pll 100M
pptool
```

For **100 MHz (10 ns per cycle)**, all three `freq_meter:` readings (`core_clk`, `int_clk`, `streamer_clk`) should now be close to 100 MHz. Check the `core_clk=` and `int_clk=` register readbacks too. After another reset, reapply any profiles that reverted and check again before running a workload.

To return to **125 MHz**, with the overrides above still unset, raise the core clock first:

```bash
pptool -core_pll 125M
pptool -int_pll 125M
pptool
```

Verify that all three clocks read 125 MHz. Both [presets](pllcalc.md#cli-pll-options) use the same FPGA image. A sequence written in raw cycles runs for 80% of its 100 MHz duration at 125 MHz. See the [text sequence example](manual/text_sequence.md) for converting counts.

A [PLL profile](pllcalc.md) error occurs before reset. If the [FPGA-manager lock check](clock_domain.md#pll-programming) times out, `ppreset` exits with `RC_TIMEOUT` (64) and reports the status word. Restore the boot image and clear the overrides before retrying.

## Expected Output

On success, `ppreset` prints the usual startup/version and frequency-meter information, then exits with the shared success return code:

```text
All done, exiting with return code 0
```

If `-i` is set to a non-zero value, the command also reports the configured initial value before pulsing reset.

## Troubleshooting

Use `ppreset` when trigger force/enable state, qout override state, or streamer status appears stale after manual experiments.

If the streamer still does not return to a usable state, reload the FPGA image with `FPGA-writeConfig -f pulsepins.rbf`.

If outputs come up at the wrong idle value, pass the intended pattern explicitly with `-i VALUE`.

For follow-up diagnosis, use:

* [`pptrig - trigger debugging tool`](pptrig.md)
* [`ppqout - output combiner inspection`](ppqout.md)
* [`pphelloworld - quick output smoke test`](pphelloworld.md)
* [`pptest - self-tests`](pptest.md)
* [Testing procedures](testing.md)
