# SPDX-License-Identifier: MIT
"""DE10-Nano check for gaps in simultaneous, single-sample replay."""

import zlib

import pp
import pp_impl as hw


FRAMES = 128
PASSES = 8
SAMPLES = FRAMES * (1 + 8 * PASSES)
MASK = pp.DATA_MASK
CHANNEL_STRIDE = 0x100
CRC_OFFSET = 0x18


def sample(value):
    return value.to_bytes(pp.WIDTH_DATA // 8, "little")


def prepare(channel, fifo):
    # Paired complements keep SUM1234 compressible by the readback encoder
    # even though each individual stream changes on every replay clock.
    step = (0x9e3779b9, 0x85ebca6b)[channel // 2]
    pattern = [((i + 1) * step & MASK) ^ (MASK if channel % 2 else 0) for i in range(8)]
    seq = pp.Sequence()
    seq.push_back(pp.el(1, 1, True))  # shared internal trigger, bit 0
    for i, word in enumerate(pattern):
        seq.push_back(pp.el(1, word).stored_in(i))
    crc = 0
    for frame in range(FRAMES):
        marker = ((channel + 1) * 0x10000 + frame) & MASK
        seq.push_back(pp.el(1, marker))
        seq.push_back(pp.el(pp.Replay(), PASSES, len(pattern)))
        crc = zlib.crc32(sample(marker) + b"".join(map(sample, pattern)) * PASSES, crc)
    seq.push_back(pp.el(0))
    fifo.send_sequence(seq)
    return crc


def main():
    args = pp.InputParser(["-out_sum1234"])
    verbosity = pp.Verbosity()
    fpga = pp.FPGA(verbosity)
    pp.pp_freq_meter(args, fpga, True).report()
    lw = pp.mm(hw.LWHPSFPGA_OFST, hw.LWH2F_RANGE)
    bus = pp.mm(hw.HPSFPGA_OFST, hw.H2F_RANGE)
    trigger = pp.pio_out(lw, hw.PIO_TRIG_INT_BASE)
    trigger.write(0)
    pp.trigger(args, fpga)
    pp.multistreamer(args, fpga)
    pp.qout(args, verbosity, fpga)
    counters = pp.counter(args, fpga)
    rb = pp.readback(fpga, bus, hw.FIFO_RL_OUT_BASE, hw.FIFO_RL_IN_CSR_BASE, hw.RL_ENCODER_IF_BASE)
    expected = pp.Sequence()
    for frame in range(FRAMES):
        expected.push_back(pp.el(1, (0xa0000 + 4 * frame) & MASK))
        expected.push_back(pp.el(8 * PASSES, MASK - 1))
    expected.push_back(pp.el(0))

    channels = []
    for k in range(4):
        offset = k * CHANNEL_STRIDE
        base = hw.ST_INTERFACE_1_BASE + offset
        control = pp.streamer_control(bus, base)
        fifo = pp.streamer_fifo(bus, hw.FIFO_1_IN_BASE + offset, hw.FIFO_1_IN_CSR_BASE + offset)
        crc = prepare(k, fifo)
        control.trigger_enable()
        channels.append((control, bus.get_loc(base, CRC_OFFSET), crc))
    counters.reset_all()
    if not all(sc.status() & pp.ARMED and sc.get_output_fifo_ctr_in() > 0 for sc, _, _ in channels):
        raise RuntimeError("Not all four streams primed and armed")
    try:
        trigger.write(1)
        # A negative timeout also bounds the wait for the first sample.
        if not rb.check(expected, -2.0) or rb.overflow() or rb.filled():
            raise RuntimeError("Combined readback mismatch")
    finally:
        trigger.write(0)
    counters.latch_all()
    # Instrument 5 counts transitions of the combined valid signal.
    packet = pp.packet_stats(lambda half, addr: counters.read(5, half, addr))
    counts = packet.valid(), packet.pkt_begin(), packet.pkt_end(), packet.pkt_len_sum(), packet.pkt_len_sum2()
    if counts != (SAMPLES, 1, 1, SAMPLES, SAMPLES**2):
        raise RuntimeError(f"Expected one continuous packet: {packet}")
    for k, (sc, reg, crc) in enumerate(channels, 1):
        if not sc.done() or sc.get_qout() or sc.buffer_error() or sc.get_overflow():
            raise RuntimeError(f"Streamer {k} termination or buffer error")
        if (sc.get_output_fifo_ctr_in(), sc.get_output_fifo_ctr_out()) != (SAMPLES + 1, SAMPLES + 1):
            raise RuntimeError(f"Streamer {k} output FIFO count mismatch")
        actual = reg.read()
        if actual != crc:
            raise RuntimeError(f"Streamer {k} CRC {actual:08x}, expected {crc:08x}")
        print(f"Streamer {k}: {SAMPLES} samples, CRC {crc:08x} OK")
    print(f"Replay passed: {packet}")


if __name__ == "__main__":
    main()
