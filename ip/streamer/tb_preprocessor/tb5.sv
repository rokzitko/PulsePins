// Independent command interpreter with randomized stalls and cancellation of
// finite/infinite replay. Expectations come only from accepted input commands.
`timescale 1ns/1ps
`include "../config.vh"
module tb_pre_reference;
  logic clk = 0, reset = 1;
  always #0.5 clk = ~clk;
  typedef logic [WIDTH_TOTAL-1:0] record_t;
  typedef logic [WIDTH_DATA-1:0] sample_t;
  record_t din = 0;
  logic din_valid = 0, dout_ready = 0;
  wire din_ready, dout_valid;
  wire [WIDTH_TOTAL-1:0] dout;
  preprocessor dut(.clk, .reset, .din, .din_valid, .din_ready, .dout, .dout_valid, .dout_ready);
  wire [WIDTH_TOTAL-1:0] cov_din = din;
  wire cov_valid = din_valid, cov_ready = din_ready, cov_output = dout_valid;
  wire cov_output_ready = dout_ready, cov_active = dut.active, cov_infinite = dut.infinite;
  `include "scenarios.svh"
  record_t memory_ref [0:7], expected [0:16383];
  int sent = 0, received = 0, stalls = 0, stores = 0, replays = 0, passes = 0, discards = 0;
  bit consume = 0, randomized = 1;
  always @(negedge clk) dout_ready = consume && (!randomized || $urandom_range(0, 3) != 0);
  always @(posedge clk) if (!reset) begin
    if (din_valid && !din_ready) stalls++;
    if (dout_valid) begin
      assert(dout_ready && received < sent) else $fatal(1, "unexpected preprocessor output");
      assert(dout === expected[received]) else $fatal(1, "preprocessor word %0d got=%h expected=%h", received, dout, expected[received]);
      received++;
    end
  end
  task automatic append(input record_t word);
    assert(sent < 16384) else $fatal(1, "reference capacity exceeded");
    expected[sent] = word; sent++;
  endtask
  task automatic send(input record_t word);
    @(negedge clk); din = word; din_valid = 1;
    do @(posedge clk); while (!din_ready);
    @(negedge clk); din_valid = 0;
  endtask
  task automatic store_word(input int position);
    record_t word;
    word = {32'((1 << BIT_NOPASS) | (1 << BIT_STORE) | (position << BIT_POSITIONS_LO)),
            $urandom(), sample_t'({$urandom(), $urandom()})};
    memory_ref[position] = word;
    send(word); stores++;
  endtask
  task automatic replay_words(input int length, repetitions);
    for (int r = 0; r < repetitions; r++)
      for (int n = 0; n < length; n++) append(memory_ref[n]);
    send({32'((1 << BIT_NOPASS) | (1 << BIT_REPLAY)), repetitions, sample_t'(length)}); replays++;
  endtask
  int rejected = 0;
  task automatic reject_replay(input int length, repetitions);
    send({32'((1 << BIT_NOPASS) | (1 << BIT_REPLAY)), repetitions, sample_t'(length)});
    repeat (3) begin
      @(posedge clk);
      assert(!dout_valid && din_ready) else $fatal(1, "invalid replay was not discarded");
    end
    rejected++;
  endtask
  int consecutive_words = 0;
  task automatic check_replay_timing(input int length, repetitions);
    record_t marker;
    replay_words(length, repetitions);
    // Keep a pass word waiting from the cycle immediately after the command.
    // The scoreboard checks the data, including each wrap back to slot zero.
    marker = {32'b0, 32'd1, sample_t'(length)};
    append(marker);
    din = marker; din_valid = 1;
    repeat (length * repetitions) begin
      @(posedge clk);
      assert(dout_valid && !din_ready) else $fatal(1, "replay bubble or early input acceptance");
      consecutive_words++;
    end
    @(posedge clk);
    assert(din_ready && dout_valid) else $fatal(1, "bubble after replay");
    @(negedge clk); din_valid = 0;
  endtask
  record_t word;
  int before_reset, length;
  integer fh;
  initial begin
    repeat (4) @(negedge clk); reset = 0; consume = 1;
    for (int n = 0; n < 8; n++) store_word(n);
    randomized = 0;
    check_replay_timing(1, 1);
    check_replay_timing(1, 257);
    check_replay_timing(8, 2);
    randomized = 1;
    for (int n = 0; n < 240; n++) begin
      case (n % 4)
        0: store_word($urandom_range(0, 7));
        1: begin
          word = {32'b0, $urandom(), sample_t'({$urandom(), $urandom()})}; append(word);
          send(word); passes++;
        end
        2: begin send({32'd1 << BIT_NOPASS, $urandom, sample_t'($urandom)}); discards++; end
        3: replay_words($urandom_range(1, 8), $urandom_range(1, 4));
      endcase
    end
    wait(received == sent);
    repeat (8) @(negedge clk);
    assert(stores > 8 && passes > 0 && discards > 0 && replays > 0 && stalls > 0) else $fatal(1, "missing preprocessor scenario");
    // Infinite replay has a bounded checked prefix; reset cancels the rest.
    for (int infinite = 0; infinite < 2; infinite++) begin
      consume = 0;
      before_reset = received;
      for (int n = 0; n < 16; n++) append(memory_ref[n % 8]);
      send({32'((1 << BIT_NOPASS) | (1 << BIT_REPLAY)), infinite ? 32'd0 : 32'd100, sample_t'(8)});
      randomized = 0; consume = 1;
      wait(received >= before_reset + 5);
      consume = 0;
      @(negedge clk); reset = 1; sent = 0; received = 0;
      repeat (4) @(negedge clk); reset = 0;
      consume = 1;
      reject_replay(1, 1); // RAM contents survived, validity must not
      store_word(0);
      store_word(2);
      reject_replay(3, 0); // infinite request with a hole in the prefix
      reject_replay(17, 1); // a high length bit must not alias slot zero
      word = {32'b0, 32'd1, sample_t'(32'hfeed0000 | 32'(infinite))};
      append(word); consume = 1;
      send(word);
      wait(received == 1);
      repeat (8) @(negedge clk);
      assert(!dout_valid) else $fatal(1, "stale replay survived reset");
      for (int n = 0; n < 8; n++) store_word(n);
    end
    tb_require_scenario("pass_commands", cov_passes, 60);
    tb_require_scenario("discard_commands", cov_discards, 60);
    tb_require_scenario("all_storage_positions", $countones(cov_positions), MEMORY_POSITIONS);
    tb_require_scenario("length_one_replay", cov_one_length);
    tb_require_scenario("maximum_length_replay", cov_max_length);
    tb_require_scenario("consecutive_replay_words", consecutive_words, 274);
    tb_require_scenario("replay_stalls", cov_replay_stalls);
    tb_require_scenario("finite_replay_words", cov_finite_words);
    tb_require_scenario("infinite_replay_words", cov_infinite_words, 5);
    tb_require_scenario("reset_during_finite_replay", cov_reset_finite);
    tb_require_scenario("reset_during_infinite_replay", cov_reset_infinite);
    tb_require_scenario("invalid_replay_discarded", rejected, 6);
    $display("SUCCESS: independent store/discard/pass/replay model, stalls, finite/infinite replay reset");
    fh = $fopen("SUCCESS", "w"); $fclose(fh); $finish;
  end
  initial #100000 $fatal(1, "preprocessor reference watchdog: %0d/%0d", received, sent);
endmodule
