// SPDX-License-Identifier: MIT
// Simulate the generated HPS fabric with an AXI3 initiator and a stalled
// SDRAM responder. The mSGDMA, FIFOs, width adapters and streamers are RTL.
`timescale 1ns/1ps
`default_nettype none
`include "config.vh"
`define WIDTH_DATA `PP_DATA_WIDTH
`define WIDTH_TRIGGER 8
module playback #(parameter int MHz = 100);
  localparam realtime HALF = 500.0 / MHz;
  logic clk = 0, streamer_clk = 0, reset = 1, gate = 0;
  always #(HALF) clk = ~clk;
  initial begin
    #1.12;
    forever #(HALF) streamer_clk = ~streamer_clk;
  end
  wire clk_1_clk_clk = clk, reset_reset_n = !reset, hps_0_h2f_reset_reset_n = !reset;
  wire combiner_qout_clk_clk = streamer_clk, combiner_qout_clk_reset_reset = reset;
  wire [3:0] streamer_active_mask = 15, streamer_armed_live_mask = 15;
  `include "system.svh"
  `include "decoder_reference.svh"
  assign gate_in = gate;

  int cycle;
  always @(posedge clk) begin
    cycle++;
    if (cycle > 100000) $fatal(1, "Timeout at %0d MHz", MHz);
  end

  // Host register accesses use 32-bit lanes on the 128-bit HPS port.
  task automatic write32(input int address, value);
    @(negedge clk);
    cpu_awaddr = address;
    cpu_wstrb = 16'hf << address[3:0];
    cpu_wdata = {4{value}};
    cpu_awvalid = 1;
    cpu_wvalid = 1;
    fork
      begin
        do @(posedge clk); while (cpu_awready !== 1);
        @(negedge clk); cpu_awvalid = 0;
      end
      begin
        do @(posedge clk); while (cpu_wready !== 1);
        @(negedge clk); cpu_wvalid = 0;
      end
    join
    do @(posedge clk); while (cpu_bvalid !== 1);
    if ({cpu_bid, cpu_bresp} !== 0) $fatal(1, "Write failed at %h", address);
  endtask

  task automatic check32(input int address, value);
    @(negedge clk);
    cpu_araddr = address;
    cpu_arvalid = 1;
    do @(posedge clk); while (cpu_arready !== 1);
    @(negedge clk); cpu_arvalid = 0;
    do @(posedge clk); while (cpu_rvalid !== 1);
    if ({cpu_rid, cpu_rresp, cpu_rlast} !== 1 || cpu_rdata[8*address[3:0]+:32] !== value)
      $fatal(1, "Read %h expected %h got %h", address, value, cpu_rdata);
  endtask

  localparam int BASE = 'h1000000, PREFIX = 128, PASSES = 1024, N = PREFIX + 8*PASSES;
  logic [31:0] memory [0:4*(PREFIX+12)-1];
  int words, received, bursts, stalls;
  initial begin
    ram_awready = 0; ram_wready = 0; ram_bvalid = 0; ram_bid = 0; ram_bresp = 0;
    ram_arready = 0; ram_rvalid = 0; ram_rresp = 0; ram_rlast = 0;
    forever begin
      int length, index, stride;
      do @(posedge clk); while (ram_arvalid !== 1);
      if (ram_araddr !== BASE + 4*received || ram_arburst !== 1 || (ram_arsize !== 2 && ram_arsize !== 3))
        $fatal(1, "Unexpected SDRAM read: %h size=%d burst=%d", ram_araddr, ram_arsize, ram_arburst);
      index = received;
      length = ram_arlen + 1;
      stride = 1 << (ram_arsize-2);
      ram_rid = ram_arid;
      repeat (3) @(negedge clk);
      ram_arready = 1;
      @(negedge clk); ram_arready = 0;
      bursts++;
      for (int j = 0; j < length; j++) begin
        if (j % 5 == 0) begin
          @(negedge clk);
          stalls++;
        end
        ram_rvalid = 1;
        ram_rdata = {memory[index | 1], memory[index & ~1]};
        ram_rlast = j == length-1;
        do @(posedge clk); while (ram_rready !== 1);
        @(negedge clk); ram_rvalid = 0;
        received += stride;
        index += stride;
      end
    end
  end

  // In the long test channel 1 is DMA-fed, the other three use PIO.
  typedef logic [WIDTH_DATA-1:0] sample_t;
  task automatic record_word(input int channel, control, count, input sample_t value, input bit dma = 0);
    if (dma) begin
      memory[words++] = control;
      memory[words++] = count;
      if (WIDTH_DATA > 32) memory[words++] = 64'(value) >> 32;
      memory[words++] = value;
    end else begin
      write32('h4000 + channel*256, control);
      write32('h4000 + channel*256, count);
      if (WIDTH_DATA > 32) write32('h4000 + channel*256, 64'(value) >> 32);
      write32('h4000 + channel*256, value);
    end
  endtask

  sample_t expected [4][N];
  logic [31:0] crc [4];
  function automatic logic [31:0] update_crc(input logic [31:0] state, input sample_t value);
    for (int i = 0; i < WIDTH_DATA; i++)
      state = (state >> 1) ^ ((state[0] ^ value[i]) ? 32'hedb88320 : 0);
    return state;
  endfunction

  task automatic prepare(input int k);
    sample_t data[8];
    int control[8];
    reference_reset(0);
    record_word(k, 3, 0, 'hff5a, k == 0); // final trigger condition
    record_word(k, 'h100, 1, 'hdeadbeef, k == 0); // discard
    for (int i = 0; i < PREFIX; i++) begin
      sample_t value;
      value = sample_t'(64'h89abcdef45670000 + k*251 + i);
      record_word(k, 0, 1, value, k == 0);
      reference_run(0, 1, value);
    end
    data[0] = 32'h135799ab + k; control[0] = 0;
    data[1] = k+1;              control[1] = 'h90;
    data[2] = 2;                control[2] = 'ha0;
    data[3] = 0;                control[3] = 'h20000;
    data[4] = 32'h537abc19 + k; control[4] = 'h30;
    data[5] = 0;                control[5] = 'h40;
    data[6] = 32'h006f598d;     control[6] = 'h10;
    data[7] = 32'hcdf76321;     control[7] = 'h50;
    for (int i = 0; i < 8; i++)
      record_word(k, 'h300 | (i << 10) | control[i], 1, data[i], k == 0);
    record_word(k, 'h8100, PASSES, 8, k == 0);
    record_word(k, 4, 1, 'hface0000 + k, k == 0);
    repeat (PASSES)
      for (int i = 0; i < 8; i++) reference_run(control[i], 1, data[i]);
    if (reference_count != N) $fatal(1, "Bad reference length");
    crc[k] = '1;
    for (int i = 0; i < N; i++) begin
      expected[k][i] = reference_words[i][WIDTH_DATA-1:0];
      crc[k] = update_crc(crc[k], expected[k][i]);
    end
    if (k == 0) begin
      write32('h1100, 1); // select DMA
      write32('h2000, BASE);
      write32('h2008, 4*words);
      write32('h200c, 'h80000000); // descriptor GO
      write32('h1004, 4);
    end
  endtask

  wire [3:0][WIDTH_DATA-1:0] pins = {streamer4_qout, streamer3_qout, streamer2_qout, streamer1_qout};
  wire [3:0] valid = {streamer4_qout_valid, streamer3_qout_valid, streamer2_qout_valid, streamer1_qout_valid};
  wire [3:0] strobe = {streamer4_qout_strobe, streamer3_qout_strobe, streamer2_qout_strobe, streamer1_qout_strobe};
  wire [3:0] enables = {streamer4_strobe_enable, streamer3_strobe_enable, streamer2_strobe_enable, streamer1_strobe_enable};
  wire [3:0] errors = {streamer4_buffer_error, streamer3_buffer_error, streamer2_buffer_error, streamer1_buffer_error};
  int trace, scenario, tick;
  bit tracking;
  sample_t sum1, sum2;
  logic v1, v2;

  // The trace starts at activation, including the cycle before the first
  // sample. Keep idle, deliberately unstrobed and terminal cycles too.
  always @(negedge streamer_clk) begin
    #1ps;
    if (scenario != 0 && !tracking && |streamer_activated_vec) begin
      tracking = 1;
      tick = 0;
    end
    if (tracking) begin
      if (^{pins, valid, strobe, enables, errors, streamer_activated_vec, streamer_done_vec,
            streamer_armed_vec, streamer_qout, streamer_qout_valid, streamer_qout_strobe,
            streamer_strobe_enable, streamer_buffer_error, streamer_done,
            streamer_trigger_activated, streamer_trigger_armed} === 1'bx)
        $fatal(1, "Unknown output at tick %0d", tick);
      $fdisplay(trace, "%0d %0d %h %h %h %h %h %h %h %h %h %b", scenario, tick, pins, valid, strobe,
                enables, errors, streamer_activated_vec, streamer_armed_vec, streamer_done_vec,
                streamer_qout, {streamer_qout_valid, streamer_qout_strobe, streamer_strobe_enable,
                streamer_buffer_error, streamer_done, streamer_trigger_activated, streamer_trigger_armed});
      if (strobe !== valid || streamer_qout_strobe !== streamer_qout_valid)
        $fatal(1, "Falling-edge strobe misaligned at tick %0d", tick);
      if (streamer_qout !== sum2 || streamer_qout_valid !== v2)
        $fatal(1, "Combined data or valid misaligned at tick %0d", tick);
      if (scenario == 1) begin
        if (errors || valid !== ((tick > 0 && tick <= N) ? 4'hf : 4'h0) ||
            streamer_done_vec !== (tick > N ? 4'hf : 4'h0))
          $fatal(1, "Bubble/termination at tick %0d valid=%b errors=%b done=%b", tick, valid, errors, streamer_done_vec);
        for (int k = 0; k < 4; k++) begin
          if (valid[k] && pins[k] !== expected[k][tick-1])
            $fatal(1, "Channel %0d tick %0d expected %h got %h", k+1, tick, expected[k][tick-1], pins[k]);
          if (tick > N && pins[k] !== sample_t'('hface0000 + k)) $fatal(1, "Wrong final value");
        end
      end
      tick++;
    end
    sum2 = sum1;
    sum1 = pins[0] + pins[1] + pins[2] + pins[3];
    v2 = v1;
    v1 = |valid;
  end
  always @(posedge streamer_clk) begin
    #1ps;
    if (tracking && {strobe, streamer_qout_strobe} !== 0) $fatal(1, "Strobe high on rising edge");
  end

  task automatic restart;
    tracking = 0;
    scenario = 0;
    reset = 1;
    streamer_trigger_in = 0;
    streamer_trigger_enable = 0;
    streamer_trigger_force = 0;
    streamer_trigger_reset = 0;
    gate = 0;
    repeat (16) @(negedge clk);
    reset = 0;
    repeat (50) @(negedge clk);
    write32('h7100, 12); // SUM1234
  endtask

  task automatic check_controls;
    restart();
    for (int k = 0; k < 4; k++) begin
      write32('h601c + k*256, 3); // external gate
      record_word(k, 0, 24, 32'h12340000 + k);
      record_word(k, 8, 1, 32'h23450000 + k + (WIDTH_DATA < 32 ? 16'h1000 : 0)); // update without strobe
      record_word(k, 'h10000, 1, 0); // wait for another trigger
      record_word(k, 0, 3, 32'h34560000 + k);
      record_word(k, 4, 1, 32'h45670000 + k);
    end
    repeat (60) @(negedge streamer_clk);
    scenario = 2;
    gate = 1;
    streamer_trigger_force = 1;
    wait (tracking);
    @(negedge streamer_clk); streamer_trigger_force = 0;
    repeat (4) @(negedge streamer_clk); gate = 0;
    repeat (6) @(negedge streamer_clk);
    if (valid !== 0 || streamer_activated_vec !== 15) $fatal(1, "Gate did not pause playback");
    gate = 1;
    wait (pins[0] == sample_t'(32'h23450000 + (WIDTH_DATA < 32 ? 16'h1000 : 0)));
    @(negedge streamer_clk);
    if (valid !== 0 || enables !== 15) $fatal(1, "Unstrobed output mismatch");
    repeat (8) @(negedge streamer_clk);
    if (streamer_activated_vec !== 0 || valid !== 0 || streamer_done) $fatal(1, "Retrigger did not wait");
    streamer_trigger_force = 1;
    wait (valid == 15);
    repeat (3) begin
      @(negedge streamer_clk);
      if (valid !== 15 || pins[0] !== sample_t'(32'h34560000)) $fatal(1, "Retrigger payload mismatch");
    end
    repeat (6) @(negedge streamer_clk);
    if (!streamer_done || errors || pins[0] !== sample_t'(32'h45670000)) $fatal(1, "Retrigger did not terminate");
    $display("CHECK gate, no-strobe, retrigger and termination");
    restart();
    for (int k = 0; k < 4; k++) begin
      write32('h6000 + k*256, (k%2) << 6); // alternate stop-on-error policy
      record_word(k, 0, 8, 32'h12345678);
    end
    repeat (60) @(negedge streamer_clk);
    scenario = 3;
    streamer_trigger_force = 1;
    wait (tracking);
    repeat (18) @(posedge streamer_clk);
    if (errors !== 15 || streamer_activated_vec !== 5 || streamer_done_vec !== 0 || !streamer_buffer_error)
      $fatal(1, "Underrun handling mismatch");
    $display("CHECK both underrun policies");
  endtask

  // Called once; keep the two detached observers in a static task for Icarus.
  task static check_order;
    bit ack, overtaken;
    int start;
    restart();
    write32('h1100, 1); // DMA selected, so the real PIO FIFO cannot drain
    while (!fifo_1.avalonmm_write_slave_waitrequest) write32('h4000, 0);
    start = cycle;
    // Same AXI ID; even wait for B before issuing the next command. No
    // peripheral is allowed to see the later write while FIFO 1 is blocked.
    fork
      begin
        write32('h4000, 'h12345678);
        ack = 1;
        $display("CHECK blocked FIFO write returned B after %0d cycles", cycle-start);
        write32('h6118, 'hbadc0de);
      end
      begin
        wait (st_interface_2.avs_s0_write === 1);
        overtaken = 1;
        $display("CHECK subsequent streamer CSR reached the slave after %0d cycles", cycle-start);
      end
    join_none
    repeat (100) @(negedge clk);
    disable fork;
    if (fifo_1.avalonmm_write_slave_waitrequest !== 1) $fatal(1, "FIFO did not stay full");
    if (ack || overtaken) $fatal(1, "Posted FIFO write: early B=%b, CSR overtook=%b", ack, overtaken);
    reset = 1;
    repeat (16) @(negedge clk);
    $display("CHECK full FIFO held the response and prevented a subsequent CSR write");
  endtask

  initial begin
    trace = $fopen($sformatf("trace-%0d.txt", MHz), "w");
    if (!trace) $fatal(1, "Cannot open trace");
    cpu_awid = 0; cpu_awlen = 0; cpu_awsize = 2; cpu_awburst = 1; cpu_awvalid = 0;
    cpu_awcache = 0; cpu_awprot = 0; cpu_awlock = 0; cpu_awaddr = 0;
    cpu_wid = 0; cpu_wvalid = 0; cpu_wlast = 1; cpu_wstrb = 0; cpu_wdata = 0; cpu_bready = 1;
    cpu_arid = 0; cpu_arlen = 0; cpu_arsize = 2; cpu_arburst = 1; cpu_arvalid = 0;
    cpu_arcache = 0; cpu_arprot = 0; cpu_arlock = 0; cpu_araddr = 0; cpu_rready = 1;
    restart();
    for (int k = 0; k < 4; k++) prepare(k);
    repeat (4500) @(negedge clk); // let even the last channel fill and throttle
    if (received != words || bursts < 2 || !stalls) $fatal(1, "Incomplete DMA: %0d/%0d", received, words);
    check32('h1108, words);
    if (streamer_armed_vec !== 15 || valid !== 0) $fatal(1, "Trigger did not arm");
    $display("CHECK DMA %0d words, %0d SDRAM bursts with %0d stalls; four channels armed", words, bursts, stalls);
    scenario = 1;
    streamer_trigger_in = 'h5a;
    streamer_trigger_enable = 1;
    wait (tracking);
    fork
      begin
        repeat (N+8) @(posedge streamer_clk);
        if (!streamer_done) $fatal(1, "Missing combined done");
        tracking = 0;
        scenario = 0;
      end
      for (int j = 0; j < 256; j++) check32('h6014 + (j%4)*256, 0);
    join
    repeat (50) @(negedge clk);
    for (int k = 0; k < 4; k++) begin
      check32('h6000 + k*256, 2);
      check32('h6010 + k*256, sample_t'('hface0000 + k));
      check32('h6018 + k*256, ~crc[k]);
      check32('h6048 + k*256, N+1);
    end
    $display("CHECK 4 x %0d consecutive samples, trigger latency 1, combined latency 3, CRCs and counts", N);
    check_controls();
    $fclose(trace);
    check_order();
    $display("TEST PASS: %0d MHz AXI3, DMA and four-streamer replay", MHz);
    $finish;
  end
endmodule
`default_nettype wire
