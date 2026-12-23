# Readback

Readback is the name of the run-length encoder subsystem connected directly to the PulsePins streamer output.

Its job is to observe streamed symbols, compress them back into `{count, value}` runs, and expose those runs to software for verification, debugging, and external-signal capture. PulsePins uses this path heavily for self-test: software can compare the observed output stream against the reference sequence sent to the streamer.

Besides verification, the readback path lets PulsePins act as a qualified-sample digital logic analyzer: it can observe activity while `qin_valid` is asserted, compress those samples on-chip, and export the captured runs as a VCD file for standard waveform viewers.

The acquired sequence uses the same top-level element format as the streamer (`control`, `counter`, `value`), but in practice the control field is always zero and software interprets the readback as plain `BITLOAD` output states.

The bus widths in [`ip/rl_encoder_if/rl_config.vh`]({{ source_file("ip/rl_encoder_if/rl_config.vh") }}) need to match those in [`ip/streamer/config.vh`]({{ source_file("ip/streamer/config.vh") }}).

For a maintainer-oriented RTL map, see [`ip/rl_encoder_if/README.md`]({{ source_file("ip/rl_encoder_if/README.md") }}).

## Architecture overview

At a high level the flow is:

1. sampled output values arrive on `qin`
2. [`rl_encoder.sv`]({{ source_file("ip/rl_encoder_if/rl_encoder.sv") }}) groups consecutive equal samples into runs
3. a dual-clock FIFO buffers those runs for ARM-side reads
4. [`rl_encoder_if.sv`]({{ source_file("ip/rl_encoder_if/rl_encoder_if.sv") }}) exposes the encoded runs on Avalon-ST and adds control/status registers
5. [`c++/readback.hh`]({{ source_file("c++/readback.hh") }}) either dumps the captured stream or compares it against a reference `Sequence`

This makes the readback path the main comparison path between the generated FPGA output and the control-software model.

## `rl_encoder` core

Inputs:

* `qin`: observed data word, usually connected to streamer `qout`
* `qin_valid`: sampled-data validity qualifier
* `qin_clk`: sampled-data clock
* `qin_strobe`: strobe signal retained for the dormant `WEIRD_CLOCK` alternate mode

Important behavior:

* equal consecutive samples are merged into one run-length element
* normal builds sample `qin` on `qin_clk` while `qin_valid` is asserted
* the strobe-clocked alternate mode is hidden unless the RTL is explicitly built with `WEIRD_CLOCK`
* when validity drops, the pending run is flushed so the final observed state is not lost
* the encoder does not record the duration of a low-validity interval; playback therefore compresses invalid gaps and omits no-strobe states
* a software timeout does not flush the active hardware run, so a constant valid level can leave no completed run to export and the run active at timeout is omitted
* overflow latches high if software is not draining the encoded FIFO fast enough

For readback sampling and FIFO latency notes, see [RTL latency and timing](latency.md).

## rl_encoder_if interface

[`rl_encoder_if.sv`]({{ source_file("ip/rl_encoder_if/rl_encoder_if.sv") }}) provides:

* Avalon-ST output carrying encoded readback elements
* Avalon-MM control/status for reset, active-mode status, FIFO-empty state, overflow, observed pulse count, and CRC32

The pulse counter and CRC are computed in the sampled-input domain, which lets software compare transport-level integrity against the transmitted reference stream.

## CRC32 integrity checks

PulsePins uses a streaming [cyclic redundancy check](https://en.wikipedia.org/wiki/Cyclic_redundancy_check) as a compact integrity check over the output words observed by the streamer and readback paths. A CRC is an error-detection value, not a cryptographic hash; here it is used to catch accidental data-path divergence alongside full readback comparison, FIFO accounting, overflow checks, and final-output checks.

The RTL helper [`ip/misc/crc32.sv`]({{ source_file("ip/misc/crc32.sv") }}) processes one valid logical sample per clock: reflected CRC-32, polynomial `0xEDB88320`, initial state `0xffffffff`, final XOR `0xffffffff`. Feed exactly `DATA_WIDTH/8` bytes per sample, low byte first, excluding transport padding, control and count. For example, a 48-bit sample `0x123456789abc` contributes `bc 9a 78 56 34 12`. In Python, start `crc = 0` and update `crc = zlib.crc32(value.to_bytes(pp.WIDTH_DATA // 8, "little"), crc)` for each qualified cycle. See the [CRC RevEng catalogue](https://reveng.sourceforge.io/crc-catalogue/all.htm#crc.cat.crc-32-iso-hdlc) for CRC parameter names.

During post-run checks, software compares the streamer-side CRC with the readback-side CRC. A mismatch means the transmitted stream and observed stream disagree at the compact integrity-check level and sets `RC_ERROR_CRC_MISMATCH`; it does not by itself identify which word differed.

## Software interface

The software interface is provided through class `readback` in [`c++/readback.hh`]({{ source_file("c++/readback.hh") }}).
The key member functions are:

* `reset`: reset the encoder and discard stale FIFO contents
* `clear_fifo`: read and discard all queued elements
* `filled`: report whether encoded elements are available
* `check_fill_status`: print FIFO status/debug information
* `read`: read one encoded element
* `read_all`: dump the captured stream until timeout or external termination
* `capture_sequence`: collect the completed runs until the capture deadline
* `check`: compare the captured stream against a reference `Sequence`
* `last_end`: report how the last operation ended (`complete`, `first_timeout`, `idle_timeout`, `total_timeout`, or `failure`)

Captured deterministic waveforms can also be turned into VCD files through the `Sequence` export path in [`c++/sequence.hh`]({{ source_file("c++/sequence.hh") }}).

At the CLI level, `ppread` can save captures as canonical PulsePins text sequences, VCD projections of the qualified runs, or current-build `.ppbin` snapshots. See [Representation fidelity](sequence_format.md#representation-fidelity) for the boundaries of each export.

`check` returns false for a mismatch, an unexpected extra run, or a deadline reached while waiting for expected data. `last_operation_timed_out()` distinguishes a timeout from a comparison failure. A deadline ends `read_all` or `capture_sequence` normally. All three operations raise `ReadbackOverflow` on data loss and propagate unexpected read failures. The shared playback defaults are 2 s for the first element and 2 s for subsequent idle gaps.

The comparison reference contains only qualified BITLOAD runs and an optional final record. The host applies each nonzero update once, including updates from replay, and tracks no-strobe changes for subsequent operations. A no-strobe interval or retrigger breaks a run. Equal values on either side remain separate. A continuous run longer than `0xffffffff` samples is split into full counts and a remainder, as in the encoder.

## Readback of external signals

If the physical output enable ``oe`` is low, the readback core is reading signals from the external
pins, i.e. all `qout` pins act as inputs, and the `streamer_qout_valid` pin starts
acting as the `qout_valid` qualifier input port. The [ppread](ppread.md) tool can be used to read the
generated data stream. One application of this tool is to troubleshoot another PulsePins board
by connecting the qout and qout_valid ports together and clocking both devices from the same clock
source. In this mode, PulsePins effectively becomes a simple external digital logic analyzer for
the qout bus and `qout_valid` qualifier.
