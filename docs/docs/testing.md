# Testing procedures

PulsePins was designed from the start to support a high degree of internal self-testing. For this
reason, the FPGA fabric includes a run-length encoder for reading back the generated stream and
comparing it against expected results. These tests are performed with the [pptest](pptest.md)
tool. A collection of shell scripts can be found in the [`tests/`]({{ source_file("tests/") }}) subdirectory. To start one sweep
of the test battery, run [`run_all_tests`]({{ source_file("tests/run_all_tests") }}). If any error is encountered, testing stops immediately.
Successful completion is reported by printing the message ``SUCCESS``.

The hardware tests enable output drivers and exercise nonzero 3.3 V patterns. Disconnect external circuits from driven PulsePins signals, or verify that they can safely accept those patterns, before starting a sweep.

Run `pptool` first and record the bitstream timestamp, ABI and measured clocks. On the 2026.12 image, expect ABI 6 and about **125 MHz** on `core_clk`, `int_clk` and `streamer_clk` after boot. An S2F reset during the sweep can restore those clocks. For a sweep held at 100 MHz or a comparison of both validated rates, use the [runtime clock procedure](build.md#comparing-runtime-clock-profiles).

One can run the tests continuously using [`run_all_tests_forever`]({{ source_file("tests/run_all_tests_forever") }}) to perform intensive
stress testing. Current-source builds collect logs under `/var/volatile/pulsepins-test-logs` for inspection:
`report` records the `pptest` version, bitstream timestamp, and successful-run timestamps, while
`report.run_N` files contain per-run output. Pass `-no-report-files` to avoid writing the
accumulating `report.run_N` files during long burn-in runs. The runner exits with failure on the
first failed sweep, including child processes killed by signals.

## Testing different sample widths

Run `make width-check` for all five widths with a host C++ compiler and Icarus. The checks include sample bounds, sequence files, word order and padding, independent CRC vectors, stalls, FIFO/DMA source switching, shifts, replay and combiner operations. `make width-check-ip` adds the Quartus simulation libraries for the FIFO, wrapper, trigger and readback benches. To test one build use `make DATA_WIDTH=48 check-profile check-ip python-check check-tools`.

For each DE10-Nano build, run the [timing and playback checks](build.md#comparing-runtime-clock-profiles), then verify the matching ABI (6 at 32 bits, 1584 at 48 bits) and physical wiring before a board sweep. On the 48-bit build, check the [repurposed pins](de10_nano_reference.md#48-bit-output-map) with a high-impedance probe and test external triggers 0–3. The 32-bit AUX and external trigger 4–7 wiring procedures do not apply.

## Wiring up for testing

Recommended color coding for connecting the DE10-Nano to a Saleae logic analyzer is provided in
the comments in the [`pulsepins.sv`]({{ source_file("pulsepins.sv") }}) design file.

The image below shows a testing jig. It uses custom cables to connect the logic
analyzer to both GPIO ports. Eight bits of qout on the Arduino port are connected to LEDs.
An oscilloscope is connected to clock signals on the Arduino port. Some wires for hooking up
external clock sources are also visible.

![PulsePins testing jig](img/testing_jig.jpeg){: style="width:800px"}

## Arduino header

Selected output and clock signals are brought out on the Arduino header for probing and tests. See the [DE10-Nano signal reference](de10_nano_reference.md#arduino-header) for the current mapping.


## Manual testing

Some test procedures require additional external test equipment or external wiring.

### Manual board smoke

For a quick hand-run live-board regression check from the repository root, use:

```bash
make board-smoke
```

This is intentionally smaller and faster than [`run_all_tests`]({{ source_file("tests/run_all_tests") }}): it redeploys the locally built FPGA image and board executables, reloads the FPGA, runs a few finite `pptool` checks, and exercises both `ppscpi` and `ppwebgui` over the network. Override the target board with `TARGETHOST=...` if needed.

Before touching the board, run the local checks:

```bash
make dev-check
```

Use the three levels like this:

* `make dev-check` - local build and test checks
* `make board-smoke` - fast manual live-board regression test
* [`run_all_tests`]({{ source_file("tests/run_all_tests") }}) - intensive target-board validation sweep

### Random number generator

The built-in random number generator can be tested by running ``pptest 19``. By connecting
an output signal to a spectrum analyzer, one can examine the whiteness of the spectrum.
When Q0 or Q1 is suitable, use the buffered SMA outputs on the [PP_PMOD board](ppboards.md);
use appropriate external buffering or probing for other outputs.
