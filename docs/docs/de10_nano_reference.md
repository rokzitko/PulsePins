# DE10-Nano signal reference

The diagram and base table describe the released 32-bit DE10-Nano design. For the 48-bit build, apply the [changes below](#48-bit-output-map). [`scripts/profile.py`]({{ source_file("scripts/profile.py") }}) generates each profile's `pulsepins.qsf` from the [base assignments]({{ source_file("pulsepins.qsf") }}). Use the Terasic DE10-Nano documentation for physical header pin numbers and board-level electrical limits.

## Electrical baseline and output enable

The released design uses 3.3 V LVTTL signaling on its PulsePins-facing GPIO and Arduino-header signals.

All `qout` pins use bidirectional FPGA buffers. They default to high impedance while physical output enable `oe` is low, allowing the readback and counter paths to sample externally driven levels. The same `oe` also controls the bidirectional `streamer_qout_valid` and `streamer_qout_strobe` pads. When `oe` is high, PulsePins drives these signals. Avoid connecting an enabled output to another active driver.

Use high-impedance instrument inputs on unbuffered FPGA pins. Do not apply a direct 50 ohm scope termination unless an external driver or buffer has been designed for that load.

## GPIO signal map

The main output and control signals use the two 40-pin DE10-Nano GPIO headers. The image below gives the physical overview.

![PulsePins pinout](img/PulsePins.002.png){: style="height:400px"}

Color code used in the diagram:

| Color | Meaning |
| ----- | ------- |
| <font color="orange">orange</font> | clocking |
| <font color="green">green</font> | status |
| <font color="darkblue">blue</font> | triggering |
| <font color="#FFD580">yellow</font> | AUX I/O |
| <font color="cyan">cyan</font> | external clock inputs |
| <font color="red">red</font> | output data |

The indexes below are positions in the top-level GPIO arrays, not physical connector pin numbers. GPIO0 bits 22-25 use the current `EXTRA_SETB` debug selection; an alternate build can expose streamer trigger visibility instead.

Quick connections for the first-output manual chapters:

| Signal | Logical index | DE10-Nano header pin | FPGA pin |
| ------ | ------------- | -------------------- | -------- |
| `qout[0]` | GPIO1[4] | GPIO 1 (`JP7`) pin 5 | `PIN_AG28` |
| `qout[1]` | GPIO1[5] | GPIO 1 (`JP7`) pin 6 | `PIN_AF28` |
| ground | - | GPIO 1 (`JP7`) pin 12 or pin 30 | - |

Use the numbered connector drawing above to verify orientation before attaching a probe.

| Connector | Index | Debug label | Signal | Function |
| --------- | ----- | ----------- | ------ | -------- |
| GPIO0 | 0 | D0 | `streamer_qout_strobe` | output strobe pulse |
|  | 1 | D1 | `oe` | physical output enable |
|  | 2 | D2 | `streamer_clk` | selected output clock |
|  | 3 | D3 | `streamer_qout_valid` | output sample qualifier |
|  | 4 |  | `activity` | recent output activity |
|  | 5 |  | `heartbeat` | FPGA image and reference-clock indicator |
|  | 6 | D8 | `trigger_armed` | waiting for a trigger event |
|  | 7 | D9 | `trigger_activated` | triggered and advancing output |
|  | 8 | D10 | `done` | clean stream completion |
|  | 9 | D11 | `buffer_error` | output FIFO underrun detected |
|  | 10 |  | `ext_trigger_enable` | external trigger enable input |
|  | 11 |  | `ext_trigger_force` | external trigger force input |
|  | 12 |  | `ext_trigger_reset` | external trigger reset input |
|  | 13 |  | `gate_in` | output-advancement gate input |
|  | 21:14 |  | `ext_trigger_in[7:0]` | external trigger inputs |
|  | 22 | D12 | `rnd1` | synthetic random debug output (`EXTRA_SETB`) |
|  | 23 | D13 | `rnd2` | synthetic random debug output (`EXTRA_SETB`) |
|  | 24 | D14 | `0` | constant-low debug output (`EXTRA_SETB`) |
|  | 25 | D15 | `0` | constant-low debug output (`EXTRA_SETB`) |
|  | 26 |  | I2C SDA | HPS I2C data |
|  | 27 |  | I2C SCL | HPS I2C clock |
|  | 35:28 |  | `AUX[7:0]` | auxiliary I/O |
| GPIO1 | 0 |  | `EXT_CLKp` | external streamer-clock input |
|  | 1 |  | `PPS_IN` | pulse-per-second input |
|  | 2 |  | `PPCLK1` | reserved; unconnected in the released top-level design |
|  | 3 |  | `PPCLK2` | reserved; unconnected in the released top-level design |
|  | 35:4 | D[7:4] for `qout[3:0]` | `streamer_qout[31:0]` | main output bus |

## 48-bit output map

**Disconnect external drivers on the repurposed pins before enabling `oe`.** In particular, former trigger inputs 4–7 become data outputs and lose their FPGA weak pull-ups. The indexes below increase in the same order within each row.

| Output bits | DE10-Nano GPIO indexes | 32-bit function | PP-PMOD connectors |
| ----------- | --------------------- | --------------- | ------------------ |
| 0–31 | GPIO1[4–35] | `qout[0–31]` | J3–J6 |
| 32–39 | GPIO0[28–35] | AUX[0–7] | J12 |
| 40–43 | GPIO0[22–25] | `GPI0GPIO22` through `GPI0GPIO25` | J23, J24, J28, J29 |
| 44–47 | GPIO0[18–21] | external trigger inputs 4–7 | J7 |

External trigger inputs 0–3 remain on GPIO0[14–17]. Enable, force, reset, gate and I2C retain their assignments. The logical trigger pattern and mask are still eight bits wide. Absent physical sources are excluded from AND and OR combinations, including after inversion. AUX I/O and AUX timestamp capture are unavailable.

## Arduino header

The released build also presents selected output and clock signals on the Arduino header for probing and tests:

| Arduino signal | PulsePins signal |
| -------------- | ---------------- |
| D0-D7 | `streamer_qout[7:0]` |
| D8 | `streamer_clk` |
| D9 | `core_clk` |
| D10 | `int_clk` |
| D11 | `streamer_qout[0]` |
| D12 | `streamer_qout[1]` |
| D13 | `PPS_XTAL` |
| D14-D15 | constant low |

These Arduino-header signals are direct output assignments and are not released by `oe`. Do not drive them from external logic; use high-impedance probes or connect them only to compatible inputs.

## On-board LEDs

LED0 is closest to the Ethernet connector. The LEDs are active high and show:

| LED | Signal | Meaning |
| --- | ------ | ------- |
| 0 | `trigger_armed` | waiting for a trigger |
| 1 | `trigger_activated` | trigger fired |
| 2 | `done` | clean stream completion |
| 3 | `buffer_error` | output FIFO underrun |
| 4 | `streamer_trigger_in[0]` | combined trigger input 0 |
| 5 | `streamer_trigger_in[1]` | combined trigger input 1 |
| 6 | `activity` | at least one valid output event was observed in the recent 200 ms window |
| 7 | `heartbeat` | FPGA image loaded and reference clock running |

## Manual trigger controls

The miscellaneous trigger-combiner input receives these on-board controls:

* KEY0 and KEY1 provide trigger inputs 0 and 1
* switch 0 provides trigger enable
* switch 1 provides trigger force
* switch 2 provides trigger reset
* `PPS_IN` provides miscellaneous trigger input 2

The switches are off when positioned toward the Arduino connector. See the [Combiner subsystem](combiner.md) for source selection and [`pptrig`](pptrig.md) for live diagnostics.

## Trigger monitor PIO

`pio_trig_monitor` exposes both the external trigger pins and the post-combiner signals to software.

External signals occupy the low fields:

| Bits | Signal |
| ---- | ------ |
| 7:0 | `ext_trig_in` |
| 8 | `ext_trig_enable` |
| 9 | `ext_trig_force` |
| 10 | `ext_trig_reset` |

Signals seen by the streamer occupy the upper fields:

| Bits | Signal |
| ---- | ------ |
| 23:16 | `streamer_trig_in` |
| 24 | `streamer_trig_enable` |
| 25 | `streamer_trig_force` |
| 26 | `streamer_trig_reset` |

## Auxiliary I/O

The released design exposes eight bidirectional `AUX` pins. Direction is selected independently for each bit through `pio_cfg`: `0` selects input, `1` selects output, and all bits default to input after reset. `pio_aux` holds output values and reports sampled pin levels.

[`ppaux`](ppaux.md) samples the bus but does not configure direction or drive output values. The [PP_PMOD hardware reference](pp_pmod_reference.md) documents the `J12` AUX connector.

## Related hardware pages

* [Hardware setup](getting_started_hardware.md)
* [ppboards shield overview](ppboards.md)
* [PP_PMOD overview](pp_pmod.md)
* [PP_PMOD hardware reference](pp_pmod_reference.md)
* [Readback](readback.md)
