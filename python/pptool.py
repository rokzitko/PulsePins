# SPDX-License-Identifier: MIT
# Copyright (c) 2025 Rok Zitko

import math
import sys

import pp
import pp_impl

import time
usleep = lambda x: time.sleep(x/1000000.0)

DEFAULT_READBACK_TIMEOUT_S = 2.0
DEFAULT_READY_TIMEOUT_S = 2.0
DEFAULT_COMPLETION_TIMEOUT_S = 10.0

class pptool:
    def __init__(self):
        self.ip = pp.InputParser( [] )
        self.dev_lw  = pp.mm(pp_impl.LWHPSFPGA_OFST, pp_impl.LWH2F_RANGE)
        self.dev_h2f = pp.mm(pp_impl.HPSFPGA_OFST,   pp_impl.H2F_RANGE)
        self.sc = pp.streamer_control(self.dev_h2f, pp_impl.ST_INTERFACE_1_BASE)
        self.fifo = pp.streamer_fifo(self.dev_h2f, pp_impl.FIFO_1_IN_BASE, pp_impl.FIFO_1_IN_CSR_BASE)
        self.initial_value = 0
        self.verbose = True
        self.v = pp.Verbosity()
        self.v.veryverbose = True
        self.v.verbosecheck = True
        self.mux = pp.StMux(self.dev_h2f, self.v, pp_impl.ST_MUX_1_BASE)
        self.fpga = pp.FPGA(self.v)
        self.fm = pp.pp_freq_meter(self.ip, self.fpga, True)
        self.fm.report();
        self.rb = pp.readback(self.fpga, self.dev_h2f, pp_impl.FIFO_RL_OUT_BASE, pp_impl.FIFO_RL_IN_CSR_BASE, pp_impl.RL_ENCODER_IF_BASE)
        self.pio0 = pp.pio_out(self.dev_lw, pp_impl.PIO_TRIG_INT_BASE)
        self.pio0.write(0)

    def init(self):
        self.mux.channel(1)
        self.sc.gating(False, False, 0)
        self.sc.set_initial_value(self.initial_value)
        self.sc.reset()
        self.rb.reset()
        self.rb.check_fill_status()

    def send_and_check(self, elements, timeout = DEFAULT_READBACK_TIMEOUT_S):
        if not math.isfinite(timeout):
            raise ValueError("Readback timeout must be finite.")
        initial_value = self.sc.get_qout_streamer()
        stream_elements, check_elements, expected_final, require_sample = pp.prepare_checked_playback(
            elements, self.ip, initial_value)
        try:
            self.fifo.send_sequence(stream_elements)
            deadline = time.monotonic() + DEFAULT_READY_TIMEOUT_S
            while self.sc.get_output_fifo_ctr_in() <= self.sc.get_output_fifo_ctr_out():
                if time.monotonic() >= deadline:
                    raise TimeoutError("Timeout waiting for streamer output FIFO data.")
                usleep(1000)
            self.sc.trigger_force()
            success = self.rb.check_playback(check_elements, timeout, require_sample)
            if not success:
                if self.rb.last_operation_timed_out():
                    raise TimeoutError("Timeout waiting for readback data.")
                raise RuntimeError("Readback check failed.")
            start = time.monotonic()
            while not self.sc.done():
                if self.sc.buffer_error():
                    raise RuntimeError("Streamer buffer error detected.")
                if DEFAULT_COMPLETION_TIMEOUT_S > 0 and (time.monotonic() - start) > DEFAULT_COMPLETION_TIMEOUT_S:
                    raise TimeoutError("Timeout waiting for streamer completion.")
                usleep(1)
            if self.sc.buffer_error():
                raise RuntimeError("Streamer buffer error detected.")
            if self.sc.get_overflow() or self.rb.overflow():
                raise RuntimeError("Streamer or readback overflow detected.")
            if self.rb.filled():
                raise RuntimeError("Unexpected readback data after streamer completion.")
            final_qout = self.sc.get_qout()
            if expected_final is not None and final_qout != expected_final:
                raise RuntimeError(f"Unexpected final qout: {final_qout}; expected {expected_final}")
            self.sc.trigger_clear()
        except BaseException:
            for action in (lambda: self.sc.stop(True), self.sc.trigger_clear, self.sc.reset_streamer):
                try:
                    action()
                except Exception as error:
                    print(f"Playback cleanup failed: {error}", file=sys.stderr)
            raise
