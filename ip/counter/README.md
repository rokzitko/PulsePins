PulsePins counter subsystem.

This directory contains the on-chip measurement blocks used to inspect streamed or external digital signals. The counter subsystem acts as a shared measurement backplane: software selects one or more observed channels, chooses an instrument, latches a consistent snapshot, and reads the resulting statistics through a single Avalon-MM programming interface.

## Main files

- `counter_if.sv` - top-level Avalon-MM wrapper and instrument multiplexer
- `basic_counter.sv` - total/high/low/edge statistics for one selected channel
- `runs_counter.sv` - run-length statistics for high and low runs
- `packet_stats.sv` - valid/idle and packet-length statistics
- `seq_counter.sv` - histogram of short bit sequences
- `autocorrelation.sv` - lag-based autocorrelation counters for one channel
- `crosscorrelation.sv` - lag-based correlation counters for two selected channels (enabled if COUNTER_CC is defined)
- `time_counter.sv` - elapsed-time capture between start and stop edges
- `mux32to1.sv`, `mux32to2.sv` - channel selectors used by the wrapper
- `cdc.v` - local CDC helpers

## Architecture overview

`counter_if.sv` is the software-visible interface.

Its job is to:

1. receive a wide sampled input bus `d`
2. choose one or two channels of interest through selector registers
3. feed those selected channels into several instruments in parallel
4. latch or reset the instrument bank on request
5. multiplex the chosen instrument result onto a single Avalon-MM read port

The subsystem therefore favors a compact control interface over independent per-instrument bus wrappers.

## Programming model

Software controls the subsystem by programming a small set of selector registers in `counter_if.sv`:

- choose the instrument number
- choose low/high 32-bit word when reading 64-bit counters
- choose the instrument-local result address
- choose `sel0`, `sel1`, and `sel2` channel indices
- pulse `latch_all` or `reset_all`

This model is shared by the C++ wrapper in `c++/counter.hh` and by the `ppcounter` command documented in `docs/docs/ppcounter.md`.

The integrated histogram uses `ONEHOT_ROWS`: the wrapper captures one
select per row alongside the ordinary address register. It captures the
half-word separately. Four local read groups sample the current snapshot
on the usual result edge, including when a new snapshot commits. Their
bitwise OR is the result. Standalone instances default to binary addressing.

## Correlation depth

The integrated `counter_if.sv` instance currently sets autocorrelation/crosscorrelation lag depth to `c_len = 3`.
Software-visible correlation addresses are therefore address 0 for the total valid-sample count and addresses 1..3 for lag accumulators.
The standalone correlation modules are parameterized, but changing the integrated depth requires keeping `counter_if.sv`, `c++/counter.hh`, and `docs/docs/counter.md` synchronized.

## Channel selection model

The wrapper exposes three channel selectors. Each accepts bit indices
from zero through `width_data - 1`, including the highest bit of a 48- or
64-bit data bus. Result register widths are independent of this setting.

- `sel0` - primary single-bit observation channel used by most instruments
- `sel1`, `sel2` - secondary channel pair used by two-input measurements and timing capture

Most instruments use `sel0`, while correlation and elapsed-time paths consume `sel1` and `sel2` as well.
The control domain converts `sel0` to a one-hot mask. The mask and both
secondary selectors cross together; the reset mask selects channel zero.
The current and newly written primary channels are decoded in parallel.
Only writes to the three selector addresses update the mailbox.
The basic and packet instruments keep local copies of the readout address
and half-word selector, updated on the same writes as the shared registers.
The committing mask qualifies four-bit groups of the incoming word on
the input sampling edge. Their OR selects the primary level at the same
time as both secondary levels, including during a live selector write.

## Clocking and latching

The subsystem spans two clock domains:

- `clk` - Avalon-MM control and readout domain
- `d_clk` - sampled data domain

Important maintenance facts:

- live counting happens in `d_clk`
- `reset_all` and `latch_all` are synchronized into `d_clk`
- channel selector updates cross into `d_clk` through a coherent latest-value CDC update before driving data-domain muxes
- readout happens from the control side after a latch operation
- `cdc_bus_update` with `BANKED=1` holds each captured snapshot in the bank
  selected by its request phase. The other bank can take a newer latch while
  the receiver is busy. Local phase copies steer 64-bit groups on the same
  latch. Only the common request crosses to the receiver, which commits the
  requested bank on the same
  edge as the ordinary latest-value handshake. The two sides share a logical
  global reset; resetting the working counters leaves this handshake intact.
- the time-counter path is slightly different: it converts selected channel edges into asynchronous start/stop events and measures elapsed time back in `clk`

See also `README.clock_domains` and `docs/docs/clock_domain.md`.

## Reading order for maintainers

1. `counter_if.sv`
2. `basic_counter.sv`
3. `runs_counter.sv`
4. `packet_stats.sv`
5. `seq_counter.sv`
6. `autocorrelation.sv`
7. `crosscorrelation.sv`
8. `time_counter.sv`

That order starts from the programming interface and then moves through the individual measurement families.

## Verification and related docs

- run RTL tests: `make -C ip test`
- architecture page: `docs/docs/counter.md`
- tool entry point: `docs/docs/ppcounter.md`
- CDC notes: `docs/docs/clock_domain.md`
- HPS-side wrapper: `c++/counter.hh`

Every counter bench requires named scenario reports before finishing. Directed
tests count sampled levels/transitions, packet boundaries, snapshot requests,
and successfully checked readout addresses. Correlation tests require all lag
readbacks; randomized cases additionally require both levels on each input.
The asynchronous regressions require live snapshots/resets, high-word readback,
natural overflow boundaries, and the selected instrument/feature cases. Counts
and requirements are retained in each run's `run.json`; see
`../testbench/README.md` for the reporting contract.
