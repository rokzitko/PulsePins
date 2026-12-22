// Decoder reference regression: all operations, shifts through W+1, zero-length
// runs, back-to-back samples, PRNG/relative-operation composition, randomized stalls,
// reset/reload in flight.
`timescale 1ns/1ps
`include "../config.vh"
module tb_decoder_reference;
  logic clk = 0, reset = 1, reload_initial = 0;
  always #0.5 clk = ~clk;
  logic in_valid = 0, out_almost_full = 0;
  localparam logic [WIDTH_DATA-1:0] ENDS = (WIDTH_DATA'(1) << (WIDTH_DATA-1)) | 1;
  logic [31:0] in_control = 0, in_counter = 0;
  logic [WIDTH_DATA-1:0] in_data = 0, initial_data = ENDS;
  wire in_rdreq, out_wrreq;
  wire [WIDTH_DATA-1:0] out_data;
  wire [31:0] out_control;
  rl_decoder dut(.clk, .reset, .reload_initial, .in_valid, .in_data, .in_control,
    .in_counter, .in_opmode(in_control[7:4]), .in_rdreq, .out_almost_full,
    .out_data, .out_control, .out_wrreq, .initial_data);
  `include "../decoder_reference.svh"
  int received = 0, stalls = 0, resets_in_flight = 0, zero_runs = 0;
  int observed_modes [0:10];
  int prng_outputs = 0, reset_cancels = 0, reload_cancels = 0, resumed_outputs = 0;
  always @(posedge clk) begin
    if (dut.curr_cnt != 0 && reset) reset_cancels++;
    if (dut.curr_cnt != 0 && reload_initial) reload_cancels++;
  end
  bit random_stalls = 0;
  always @(negedge clk) out_almost_full = random_stalls && ($urandom_range(0, 3) == 0);
  always @(posedge clk) begin
    #1ps;
    if (!reset && !reload_initial) begin
      if (out_almost_full) begin
        assert(!out_wrreq) else $fatal(1, "decoder emitted while stalled");
        if (dut.curr_cnt != 0) stalls++;
      end
      if (out_wrreq) begin
        assert(received < reference_count) else $fatal(1, "unexpected decoder output");
        assert({out_control, out_data} === reference_words[received]) else
          $fatal(1, "decoder word %0d got=%h expected=%h", received, {out_control, out_data}, reference_words[received]);
        if (out_control[7:4] <= 10) observed_modes[out_control[7:4]]++;
        if (out_control[BIT_PRNG]) prng_outputs++;
        if (stalls > 0) resumed_outputs++;
        received++;
      end
    end
  end
  task automatic send(input logic [31:0] ctrl, count, input logic [WIDTH_DATA-1:0] data);
    reference_run(ctrl, count, data);
    @(negedge clk); in_control = ctrl; in_counter = count; in_data = data; in_valid = 1;
    do @(posedge clk); while (!in_rdreq);
    if (count == 0) zero_runs++;
    @(negedge clk); in_valid = 0;
  endtask
  task automatic drain;
    wait(received == reference_count);
    repeat (8) @(negedge clk);
  endtask
  // Keep the show-ahead input valid through every transition, including PRNG
  // to relative operations. The scoreboard above checks each word as usual.
  localparam int BURST_LENGTH = 256;
  int consecutive_samples = 0;
  task automatic single_sample_burst;
    @(negedge clk);
    for (int n = 0; n < BURST_LENGTH; n++) begin
      in_valid = 1;
      in_counter = 1;
      in_control = (n % 11) << BIT_MODE_LO;
      in_control[BIT_PRNG] = (n % 7 < 2);
      in_data = n % 11 >= 9 ? n % (WIDTH_DATA+2) : (ENDS ^ n);
      reference_run(in_control, in_counter, in_data);
      @(posedge clk);
      assert(in_rdreq) else $fatal(1, "input bubble at single-sample run %0d", n);
      @(negedge clk);
      if (n > 0) begin
        assert(out_wrreq) else $fatal(1, "output bubble at single-sample run %0d", n-1);
        consecutive_samples++;
      end
    end
    in_valid = 0;
    @(negedge clk);
    assert(out_wrreq && received == BURST_LENGTH) else $fatal(1, "missing final burst sample");
    consecutive_samples++;
  endtask
  logic [31:0] ctrl;
  logic [WIDTH_DATA-1:0] data;
  int count, old_received;
  integer fh;
  initial begin
    for (int op = 0; op <= 10; op++) observed_modes[op] = 0;
    reference_reset(initial_data);
    repeat (5) @(negedge clk); reset = 0;
    single_sample_burst();
    random_stalls = 1;
    for (int op = 0; op <= 10; op++) send(op << 4, 3, ENDS);
    for (int shift = 0; shift <= WIDTH_DATA+1; shift++) begin
      send(0, 1, ENDS); send(9 << 4, 1, shift);
      send(0, 1, ENDS); send(10 << 4, 1, shift);
    end
    for (int n = 0; n < 400; n++) begin
      ctrl = $urandom_range(0, 10) << 4;
      if (n % 11 == 0) ctrl[BIT_PRNG] = 1;
      count = $urandom_range(0, 5); data = {$urandom, $urandom};
      if (ctrl[7:4] >= 9) data = $urandom_range(0, WIDTH_DATA+1);
      send(ctrl, count, data);
    end
    drain();
    assert(reference_modes == '1 && reference_random_samples > 0 && stalls > 0 && zero_runs > 0) else
      $fatal(1, "missing decoder operation/random/stall/zero-run coverage");

    // Cancel a maximum-length PRNG run after exactly one sample. Reload must
    // neither consume the next random word nor restart the generator.
    random_stalls = 0;
    old_received = received;
    @(negedge clk);
    in_control = 1 << BIT_PRNG; in_counter = '1; in_data = 32'h1234; in_valid = 1;
    reference_run(in_control, 1, in_data);
    @(posedge clk);
    assert(in_rdreq) else $fatal(1, "maximum-length run not accepted");
    @(negedge clk); in_valid = 0;
    @(negedge clk);
    assert(out_wrreq) else $fatal(1, "missing sample before reload");
    reload_initial = 1;
    @(negedge clk);
    assert(!out_wrreq) else $fatal(1, "sample emitted during reload");
    reload_initial = 0;
    reference_previous = initial_data;
    send(1 << BIT_PRNG, 1, 32'h5678);
    drain();
    tb_require_scenario("prng_samples_across_reload", received - old_received, 2);

    for (int reload = 0; reload < 2; reload++) begin
      old_received = received;
      send(0, 100, 32'hdeadbeef);
      wait(received >= old_received + 5);
      @(negedge clk);
      if (reload) reload_initial = 1; else reset = 1;
      initial_data = 32'haaaa5500;
      reference_reset(initial_data); received = 0;
      repeat (4) @(negedge clk);
      reset = 0; reload_initial = 0;
      send(1 << 4, 2, 32'h0f);
      drain();
      assert(received == 2) else $fatal(1, "cancelled run survived reset/reload");
      resets_in_flight++;
    end
    assert(resets_in_flight == 2) else $fatal(1, "missing in-flight cancellation");
    tb_require_scenario("consecutive_single_sample_runs", consecutive_samples, BURST_LENGTH);
    for (int op = 0; op <= 10; op++) tb_require_scenario($sformatf("output_mode_%0d", op), observed_modes[op]);
    tb_require_scenario("prng_outputs_checked", prng_outputs);
    tb_require_scenario("zero_length_accepts", zero_runs);
    tb_require_scenario("stalled_active_run", stalls);
    tb_require_scenario("post_stall_outputs", resumed_outputs);
    tb_require_scenario("reset_active_run", reset_cancels);
    tb_require_scenario("reload_active_run", reload_cancels);
    $display("SUCCESS: all decoder operations, PRNG reference, zero runs, stalls and reset/reload in flight");
    fh = $fopen("SUCCESS", "w"); $fclose(fh); $finish;
  end
  initial #30000 $fatal(1, "decoder reference watchdog: %0d/%0d", received, reference_count);
  `include "../../testbench/scenario_coverage.svh"
endmodule
