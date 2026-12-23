PulsePins streamer subsystem.

This directory contains the RTL for the main pulse-sequence engine: it accepts encoded sequence elements on the control side, expands them into output updates, applies configured trigger and gating behavior, and emits the final `qout` stream in the selected streaming clock domain.

## Main files

- `st_interface.sv` - Avalon-ST data ingress plus Avalon-MM control/status wrapper around the streamer core
- `streamer.sv` - top-level datapath glue joining FIFOs, decoder, trigger chain, and output flow control
- `config.vh` - shared widths, control-bit definitions, register enums, and FIFO sizing parameters
- `input_fifo.sv` - control-side FIFO that buffers incoming sequence elements
- `preprocessor.sv` - optional second-level replay/store stage for short subsequences
- `rl_decoder.sv` - run-length decoder that expands encoded elements into output updates
- `output_fifo.sv` - dual-clock FIFO bridging control-side decode logic into the `streamer_clk` output domain
- `and_trigger.sv` - simple single-stage mask/pattern trigger block
- `chain_trigger.sv` - multi-stage trigger program loader and runtime trigger state machine
- `prng.sv` - pseudorandom data source used by PRNG elements

## Architecture overview

The streaming path is intentionally split into two domains:

1. control-side logic in `clk`
2. output-side logic in `streamer_clk`

At a high level the flow is:

1. HPS-side software or the DMA engine sends encoded `{control, counter, data}` elements into `st_interface.sv`
2. `st_interface.sv` byte-swaps them into the internal layout and forwards them to `streamer.sv`
3. `input_fifo.sv` absorbs bursty HPS-side traffic and provides backpressure through `asi_ready`
4. regular elements go to `rl_decoder.sv`, while trigger elements are consumed by `chain_trigger.sv`
5. decoder output is buffered by `output_fifo.sv`, which crosses into `streamer_clk`
6. `chain_trigger.sv` decides when output is allowed to advance
7. gating and stop logic further qualify output reads from the output FIFO
8. `qout`, `qout_valid`, and `qout_strobe` become the external streamer outputs

The internal `sample_data` tap equals the pre-override `qout` whenever `qout_valid`
is asserted. The CRC uses that tap with the same override as the pins. Consumers
that also observe idle or initial values must continue to use `qout`.
Each CRC byte has its own override selector registered on the same
configuration edge as the output override, independent of trigger state.

The output FIFO also stores a write-enable bit alongside each sample.
A retrigger alone holds the previous output, while a terminator updates
the pins even if its retrigger flag is set. No-strobe data still update
the pins on their ordinary consumption edge.

## Programming model

The external software-visible wrapper is `st_interface.sv`.

It exposes:

- an Avalon-ST ingress port carrying encoded sequence elements
- an Avalon-MM control/status port for trigger control, output override, gating, CRC readout, and FIFO statistics
- direct trigger and gate inputs used at runtime in the `streamer_clk` domain

The Avalon-ST ingress accepts a channel tag for integration with channel-aware width adapters. `st_interface.sv` ignores the tag after the adapter has used it to keep upstream partial elements separate.

`PP_DATA_WIDTH` selects 16, 24, 32 (default), 48 or 64 sample bits. The incoming
element contains 32-bit control and count words followed by the zero-extended
sample, high word first when wider than 32 bits. `st_interface.sv` removes the
padding. Both FIFOs and the decoder use the logical sample width. See
`docs/docs/details.md` for the wide initial-value and override register pairs.

Both encoded-input FIFOs store the tail in even and odd RAM banks. The next
two slots are fetched together so backpressure only selects which prefetched
word follows the registered head. A simultaneous write to that slot is
forwarded. Capacity includes the head; an unstalled queue can deliver one
record per clock after the original two-edge startup.
An empty or consumed head samples the prefetched data on every edge.
Only a valid tail word makes that data visible or advances the tail.
The occupancy register includes the last write. A separate bit records
the last read and immediately adjusts every flag and the visible count;
the wide counter absorbs that read on the next edge.

`rl_decoder.in_ready` reports space for a regular tuple independently
of its validity. A nonempty second queue uses the head's trigger bit to
choose between this signal and trigger FIFO space. `in_rdreq` still
reports only an actual regular transfer.

The preprocessor samples a candidate repetition count on idle edges.
Only a legal, accepted replay starts the countdown. Stalls hold the
current word and repetition; zero repetitions still mean infinite replay.
Reset clears an eight-bit slot validity mask while retaining the RAM.
Replay requires a length of 1–8 and a valid entry in every requested slot.
An invalid request is consumed without output, including an infinite request.

Important behavioral points:

- regular sequence elements describe output updates and durations
- trigger elements are intercepted before decode and loaded into the trigger chain
- `initial_value` defines the observable output before the trigger fires
- The gate and error policy qualify a read in parallel with the FIFO word check. Trigger activation uses both on the same edge; a retrigger-only word does not update the output.
- The reload hold on input ready/valid is registered on the third idle-sampling edge. A fresh `INIT_VAL` write wins over a simultaneous acknowledgement, with no change to the acceptance cycle.
- Every static commit refreshes the streamer-side reload tag. Only a change of tag raises the acknowledgement strobe.
- `qout_select` can override the normal streamer output for debugging or manual output driving
- A second raw output register follows the committing initial value until the first FIFO write. Only the per-byte override mux follows this register.
- External enable, force and reset use two direct sampling stages and a third stage that discards any sample taken before or during a reset. Their three-edge latency is unchanged.
- `sample_write` qualifies `write_data` on the same edge that updates the FIFO output, including unstrobed words and the terminator. A write takes priority over `initial_slot`. Overriding the pins never discards the raw sample.
- `gate_enable` controls whether the output-side FIFO is allowed to advance once triggering has started
- Gate and trigger pins pass through two dedicated synchronizer flops and a third sampling register. The gate decision is registered alongside the raw third sample using the mask that commits on that same edge, including a previously queued configuration.
- The static mailbox exposes the next configuration as an offer. The held and offered gate results are evaluated in parallel; the idle/reset acceptance decision selects both the configuration and its result on the same edge.
- `done` reflects successful completion of the buffered output stream
- `buffer_error` indicates output-side underrun
- static output/gating configuration written from Avalon-MM crosses into `streamer_clk` as a
  coherent CDC bundle and is applied only while the streamer is idle or in streamer reset
- live status, CRC, output value, and output-side counter readout values are control-domain snapshots
  of `streamer_clk` state, not direct asynchronous samples

## Key customization points

If you want to customize the streamer, the usual starting points are:

- register map or external control behavior - `st_interface.sv`
- encoded element semantics - `config.vh`, `rl_decoder.sv`, `preprocessor.sv`
- trigger behavior - `chain_trigger.sv`, `and_trigger.sv`
- output pacing, strobe timing, underrun behavior - `output_fifo.sv`
- buffering and throughput tradeoffs - `config.vh`, `input_fifo.sv`, `output_fifo.sv`

## Reading order for maintainers

1. `config.vh`
2. `st_interface.sv`
3. `streamer.sv`
4. `rl_decoder.sv`
5. `preprocessor.sv`
6. `output_fifo.sv`
7. `chain_trigger.sv`

That order follows the boundary from software-visible control interfaces toward the deeper implementation details.

## Verification and related docs

- run RTL tests: `make -C ip test`
- test all widths: `make width-check` and `make width-check-ip` (Quartus libraries required for the latter)
- subsystem overview: `docs/docs/streamer.md`
- low-level hardware details: `docs/docs/details.md`
- CDC and clock ownership: `docs/docs/clock_domain.md`
- readback verification path: `docs/docs/readback.md`
