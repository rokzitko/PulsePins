PulsePins combiner subsystem.

This directory and its sibling combiner blocks contain the late-stage routing logic used to merge, select, mask, invert, or override multiple streamer outputs and trigger groups without modifying the underlying sequences.

## Main files

- `combiner/combiner.sv` - registered output-data combiner used in the timed datapath
- `combiner/combiner_registers.vh` - common output register bank
- `combiner_comb/combiner_comb.sv` - purely combinational output-data variant
- `combiner_trig/combiner_trig.sv` - trigger-group combiner

## Architecture overview

The combiner sits after the streamer outputs and before the final externally visible routing.

For each input path it can:

- replace the live input with a forced value
- invert selected bits
- mask selected bits

It then applies one selected combination mode and can optionally replace the final result with a forced output value.

The registered `combiner.sv` version is the normal timed datapath block. The combinational variant exists mainly for experiments and completeness when latency matters more than clocked boundaries.

The control domain combines input forcing and inversion into an XOR bias.
The first datapath register applies the previous force/bias and the mask
being committed at that edge. The second uses the committed mode and output
controls. This preserves the two-stage latency even during live writes.
`PRECOMMIT_MASK` limits the preview after the two request flops to the
`4*WIDTH` input mask bits. The combiner always accepts and registers the masked
inputs on the commit edge. All other fields use the mailbox's committed
register directly, retaining the previous force and bias on that edge.
Runtime timing checks bound the complete paths to all masked input bits.
The mask qualifies the live-input enable and bias separately, in parallel
with selecting the streamer word. The input register captures their XOR.

The mailbox carries the forced or masked output bias and mutually exclusive
logic and sum masks. `SUM12` zeroes operands 3 and 4 on the same input
register edge as a mode commit and uses the `SUM1234` adder. Software
still reads the original mask, inversion and force registers.
The control side decodes the non-sum operations into seven selection
bits in the mailbox. Direct selections use OR with the three other
operands masked to zero. The decoder and masks change together and
leave the software-visible configuration and masks intact.
Two controls select AND or OR, and two select odd parity, even parity,
or majority. These groups apply the output bias while the adder,
packing and subtraction run in parallel. The result is captured on the
original output edge.

## Programming model

All combiner variants expose the same small Avalon-MM model:

- one configuration register for mode plus force/readback bits
- inversion registers for each input and the output
- mask registers for each input and the output
- value registers for each input and the output

At 48 and 64 bits, each output-combiner data register has a high word
16 word addresses above its low word. Write high then low to commit both
parts; read low then high to retrieve one snapshot. Trigger registers
and configuration words still take a single transfer.

This model is mirrored on the HPS side by `c++/combiner.hh`, `c++/qout.hh`, and `c++/trigger.hh`.

## Reading order for maintainers

1. `combiner.sv`
2. `combiner_trig/combiner_trig.sv`
3. `combiner_comb/combiner_comb.sv`
4. `c++/combiner.hh`
5. `c++/qout.hh`
6. `c++/trigger.hh`
7. `docs/docs/combiner.md`

## Verification and related docs

- subsystem overview: `docs/docs/combiner.md`
- HPS-side wrappers: `c++/combiner.hh`, `c++/qout.hh`, `c++/trigger.hh`
