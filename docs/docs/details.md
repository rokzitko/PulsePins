# Implementation details

This page collects lower-level implementation notes that complement the subsystem overviews.

For the maintainer-oriented architectural view of the output engine, start with `streamer.md` and use this page as the lower-level reference for control bits, trigger details, and internal implementation facts. The user-facing record grammar is documented in [PulsePins text sequence format](sequence_format.md).

## Streamer core

### Configuration file

[`ip/streamer/config.vh`]({{ source_file("ip/streamer/config.vh") }}) - this file defines the bit widths of various registers (data, counter, control)

`WIDTH_COUNTER`: run lengths and replay counts use 32 bits at every sample width.

`WIDTH_DATA`: logical sample width selected by `PP_DATA_WIDTH`. `WIDTH_TOTAL` is `64 + WIDTH_DATA` bits. `WIDTH_TRANSPORT` rounds the sample up to the next whole 32-bit word for [FIFO and DMA transfers](sequencer_model.md#sequence-elements).

`WIDTH_CONTROL`: number of bits in the register that controls the streamer core. Fixed to 32.

`WIDTH_TRIGGER`: number of trigger inputs. Defaults to 8. Both the trigger pattern and the trigger mask are of this length.

`WIDTH_TRIGGER_CONTROL`: number of bits in the trigger control register. Fixed to 16.

`P_FIFO_TRIGGER`: exponent p that fixes the length 2^p of the FIFO buffer for trigger conditions (pattern and mask pairs) for
complex serial trigger sequences.

`P_FIFO_IN1`, `P_FIFO_IN2`: exponents p that fix the lengths 2^p of the two input FIFO buffers for
(control,count,value) triplets received from the software. These buffers should be large enough so that they
never underflow during the streaming process. Underflows are possible if there are long sequences of elements with
very short lengths. Used in [`input_fifo.sv`]({{ source_file("ip/streamer/input_fifo.sv") }}).

`P_FIFO_OUT`: exponent p that fixes the length 2^p of the output FIFO buffer for the output data. This size is not
critical. Used in [`output_fifo.sv`]({{ source_file("ip/streamer/output_fifo.sv") }}).

`MEMORY_POSITIONS`: number of elements that can be stored in the preprocessor for replays


### Streamer control registers

Note that the addresses are given in 32-bit word steps (multiply by 4 to get an actual address in units of bytes).

Write:

| Name          | Address     | Description      |
| ------------- | ----------- | ---------------- |
| IF_CTRL       | b000        | Control register |
| INIT_VAL      | b100        | Initial value    |
| QOUT_OVERRIDE | b110        | Override value for the output register |
| GATING_W      | b111        | Gating control register (mask, gate_in enable, gating enable) |
| INIT_VAL_H    | b10100      | Staged initial value bits above bit 31 (wide builds) |
| OVERRIDE_H    | b10101      | Staged override bits above bit 31 (wide builds) |

Read:


| Name          | Address     | Description                        |
| -------       | ----------- | ---------------------------------- |
| IF_STATUS     | b000        | Status register                    |
| EXT_TRIG_IN   | b001        | External trigger inputs            |
| QOUT_STREAMER | b010        | Current value at the streamer port |
| EXT_TRIG_CTRL | b011        | External trigger control signals   |
| QOUT          | b100        | Current value at the output        |
| OVERFLOW      | b101        | Overflow / error counter           |
| CRC32         | b110        | CRC32 of streamed data             |
| GATING_R      | b111        | Gating signals and control         |
| ST_INF1_IN_L  | b1000       | Input-FIFO 1 statistics, low word  |
| ST_INF1_IN_H  | b1001       | Input-FIFO 1 statistics, high word |
| ST_INF1_OUT_L | b1010       | Input-FIFO 1 output stats, low word |
| ST_INF1_OUT_H | b1011       | Input-FIFO 1 output stats, high word |
| ST_INF2_IN_L  | b1100       | Input-FIFO 2 statistics, low word  |
| ST_INF2_IN_H  | b1101       | Input-FIFO 2 statistics, high word |
| ST_INF2_OUT_L | b1110       | Input-FIFO 2 output stats, low word |
| ST_INF2_OUT_H | b1111       | Input-FIFO 2 output stats, high word |
| ST_OUTF_IN_L  | b10000      | Output FIFO input stats, low word  |
| ST_OUTF_IN_H  | b10001      | Output FIFO input stats, high word |
| ST_OUTF_OUT_L | b10010      | Output FIFO output stats, low word |
| ST_OUTF_OUT_H | b10011      | Output FIFO output stats, high word |
| QOUT_H        | b10100      | High word captured by reading `QOUT` |
| QOUT_RAW_H    | b10101      | High word captured by reading `QOUT_STREAMER` |

For 48- and 64-bit samples, write the high word first. The low write commits both halves together. Read the low word first to latch the matching high word, then read the high word. Serialize these pairs when sharing an interface. The output combiner uses the same protocol for invert, mask and value registers, with the corresponding high word at the low index plus 16 (64 bytes). Its address span grows from 64 to 128 bytes. Configuration and trigger registers stay single-word.

Streamer-domain readback registers are synchronized snapshots in the Avalon/control clock domain.
Static streamer configuration writes (`INIT_VAL`, `QOUT_OVERRIDE`, `QOUT_SELECT` and
`STOP_ON_BUFFER_ERROR` through `IF_CTRL`, and `GATING_W`) update the active streamer-clock shadow
configuration only while the streamer is idle or held in streamer reset.

The `OVERFLOW` readback bits are invariant diagnostics for input FIFO conditions that should be
impossible by construction. Normal ready/backpressure behavior must not set them.



Signals in the status (read) register

| Bit   | Name                 | Description |
| ----- | ----                 | ----------- |
| 0     | buffer_error         | Error occurred during streaming   |
| 1     | done                 | Streaming completed without error |
| 2     | trigger_activated    | Trigger circuit fired and the data is streaming out |
| 3     | trigger_armed        | Waiting for a trigger event to begin streaming      |


Signals in the control (write) register

| Bit   | Name | Description |
| ----- | ---- | ----------- |
| 0     | stop               | Interrupt streaming                                                                  |
| 1     | trigger_force_int  | Forces triggering from software (this is or'd with an external force trigger signal) |
| 2     | trigger_enable_int | Enables trigger circuit                                                              |
| 3     | reset_streamer     | Forces reset of the streamer circuit, erases FIFO buffers                            |
| 4     | trigger_reset_int  | Resets the trigger circuit; the trigger will be deactivated and streaming will stop  |
| 5     | qout_select        | Select the output: streamer or override value                                        |
| 6     | stop_on_buffer_error | Stop output advancement if `buffer_error` is set; commits only while idle/reset    |


## Triggering mechanism

### Simple trigger

Implemented in [`ip/streamer/and_trigger.sv`]({{ source_file("ip/streamer/and_trigger.sv") }}). The masked bits are compared against the trigger pattern. The high bits
in the mask indicate the active positions in the input port. The trigger is synchronous with the output clock, i.e.,
the trigger inputs are compared against the pattern when the clock is asserted.

The trigger is sensitive to the inputs only if the enable signal ``en`` is high. This signal is defined by or'ing together
internal and external trigger enable signals.

The output of the simple trigger is latched. When the output is asserted, it can only be deasserted by a reset
signal.

### Chain trigger

The trigger is implemented as a state machine with the following states:

* ``IDLE``: initial state after a reset, waiting for trigger configuration data
* ``LOAD``: load pattern and mask data from the trigger FIFO
* ``WAIT``:  pattern and mask are defined using the data from the FIFO, trigger is armed, we are waiting for the trigger event
* ``TRIGGERED``: all events were detected (or the trigger has been forced), output from trigger is activated

State changes are synchronous with clock or asynchronous (reset, trigger reset, trigger force).

The trigger can be forced by internal or external force trigger signals even if the trigger is not enabled; this is
because the enable signal is only relevant for the trigger-input detection circuit, force signal overrides that circuit
altogether.
