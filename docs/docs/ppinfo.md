# ppinfo

Run `ppinfo` on the board to compare the **running FPGA** with the installed `pptool` binary. It reads the FPGA identification registers directly. Copying a new `pulsepins.rbf` to disk leaves the reported FPGA width unchanged until you load the image.

For example, a matching 48-bit installation reports:

```text
Software: PulsePins 2026.12, 48-bit, ABI 1584
FPGA data width: 48 bits
FPGA ABI version: 1584 (matches software)
Bitstream timestamp: Dec 22 2026 12:10:31
```

The timestamp comes from the FPGA system ID and uses the board's local time zone.

## Detail levels

| Command | Information added |
| --- | --- |
| `ppinfo` | Software version and width, running FPGA width, ABI comparison and bitstream timestamp |
| `ppinfo -v` | Git commit, compilation time, design ID, streamers, external trigger count, AUX availability, data mask and bytes per element |
| `ppinfo -vv` | Clock source, PLL locks, output enable, seconds since reset and the latest frequency-meter readings |
| `ppinfo -vvv` | Raw system IDs, ABI register address and value, numeric timestamp, FPGA manager status, GPIO and configuration registers |

You can repeat `-v` or `--verbose`: `ppinfo -v -v` is equivalent to `ppinfo -vv`. Three levels give the full report. `-h` and `--help` show usage without accessing the hardware.

`ppinfo` uses read-only register mappings and bypasses the [shared startup sequence](pptool.md#dispatch-model). It leaves playback, triggers, clocks and outputs alone. Shared startup flags are rejected and environment settings such as `PP_RESET_FPGA` are ignored.

Clock readings use the current gate length and the nominal 50 MHz reference. If the meter is disabled, `ppinfo` reports that state and leaves it disabled. Use [ppfreq](ppfreq.md) when you want to start a new measurement.

## If the widths differ

ABI `6` identifies the original 32-bit design. ABI `1584` (`0x630`) identifies the 48-bit design. See [all supported widths](build.md#selecting-the-data-width).

On an ABI mismatch, `ppinfo` prints `MISMATCH`, skips device-specific status reads and exits with [code 4](return_codes.md). An unrecognized ABI gives `FPGA data width: unknown`. Check that the software and loaded image belong to the same build profile. Before loading a 48-bit image, check the [repurposed pins](de10_nano_reference.md#48-bit-output-map).
