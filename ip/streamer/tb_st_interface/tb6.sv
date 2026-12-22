// Purpose: split-clock CDC regression for `st_interface` static configuration updates.
//
// Writes qout override configuration while playback is active. The override must not affect
// qout_valid samples from the active run; it may commit only after the streamer returns idle.

`timescale 1ns/1ps

`include "../config.vh"

`default_nettype none

module tb_st_if_6;

logic clk = 1'b1;
logic streamer_clk = 1'b1;
always #0.5 clk = ~clk;
always #0.7 streamer_clk = ~streamer_clk;

logic reset;
initial begin
  reset <= 1;
  #5 reset <= 0;
end

wire [WIDTH_TRANSPORT-1:0] asi_data;
wire        asi_valid;
wire        asi_ready;
wire        src_sop;
wire        src_eop;

logic [4:0] avs_s0_address;
logic       avs_s0_read;
logic       avs_s0_write;
wire [31:0] avs_s0_readdata;
logic [31:0] avs_s0_writedata;

logic [WIDTH_TRIGGER-1:0] trigger_in;
logic trigger_enable_ext;
logic trigger_force_ext;
logic trigger_reset_ext;
logic gate_in;

wire trigger_armed;
wire trigger_activated;
wire [WIDTH_DATA-1:0] qout;
localparam logic [WIDTH_DATA-1:0] OVERRIDE_VALUE = WIDTH_DATA'(64'h76543210_a5a5a5a5);
wire qout_valid;
wire qout_strobe;
wire strobe_enable;
wire done;
wire buffer_error;

st_interface dut (
  .clk,
  .reset,
  .asi_data,
  .asi_valid,
  .asi_channel(1'b0),
  .asi_ready,
  .avs_s0_address,
  .avs_s0_read,
  .avs_s0_write,
  .avs_s0_readdata,
  .avs_s0_writedata,
  .streamer_clk,
  .qout,
  .qout_valid,
  .qout_strobe,
  .strobe_enable,
  .done,
  .buffer_error,
  .trigger_in,
  .trigger_enable_ext,
  .trigger_force_ext,
  .trigger_reset_ext,
  .trigger_armed,
  .trigger_activated,
  .gate_in
);

avalon_st_source_bfm #(
  .AVALON_ST_DATA_WIDTH(WIDTH_TRANSPORT)
) src_bfm (
  .clk,
  .reset,
  .src_data(asi_data),
  .src_valid(asi_valid),
  .src_ready(asi_ready),
  .src_sop,
  .src_eop
);

task avmm_write(input logic [4:0] addr, input logic [31:0] data);
  begin
    @(negedge clk);
    avs_s0_address = addr;
    avs_s0_writedata = data;
    avs_s0_write = 1'b1;
    @(negedge clk);
    avs_s0_write = 1'b0;
  end
endtask

task avmm_read(input logic [4:0] addr);
  begin
    @(negedge clk);
    avs_s0_address = addr;
    avs_s0_read = 1'b1;
    @(posedge clk);
    @(negedge clk);
    avs_s0_read = 1'b0;
  end
endtask

task automatic wait_qout_readback(input logic [31:0] expected);
  integer i;
  bit matched;
  begin
    matched = 1'b0;
    i = 0;
    while ((i < 40) && !matched) begin
      avmm_read(QOUT);
      matched = (avs_s0_readdata == expected);
      if (!matched)
        @(posedge clk);
      i = i + 1;
    end
    assert(matched) else $fatal(1, "QOUT readback did not snapshot override");
  end
endtask

initial begin
  avs_s0_address <= '0;
  avs_s0_read <= 1'b0;
  avs_s0_write <= 1'b0;
  avs_s0_writedata <= '0;
  trigger_in <= '0;
  trigger_enable_ext <= 1'b0;
  trigger_force_ext <= 1'b0;
  trigger_reset_ext <= 1'b0;
  gate_in <= 1'b0;

  wait(!reset);
  src_bfm.init();

  //                                  control   counter   data
  src_bfm.set_transaction_data(96'h00000000_14000000_11000000);
  src_bfm.set_transaction_sop(1);
  src_bfm.set_transaction_eop(1);
  src_bfm.push_transaction();

  src_bfm.set_transaction_data(96'h00000000_14000000_22000000);
  src_bfm.set_transaction_sop(1);
  src_bfm.set_transaction_eop(1);
  src_bfm.push_transaction();

  src_bfm.set_transaction_data(96'h04000000_01000000_33000000);
  src_bfm.set_transaction_sop(1);
  src_bfm.set_transaction_eop(1);
  src_bfm.push_transaction();

  repeat (8) @(posedge streamer_clk);
  trigger_force_ext <= 1'b1;

  wait(qout_valid);
  if (WIDTH_DATA > 32) avmm_write(OVERRIDE_H, 64'(OVERRIDE_VALUE) >> 32);
  avmm_write(QOUT_OVERRIDE, OVERRIDE_VALUE);
  avmm_write(IF_CTRL, 32'h20); // request qout_select while playback is active
end

integer sample_idx = 0;
int active_override_requests = 0;
always @(posedge clk) if (!reset && avs_s0_write && avs_s0_address == IF_CTRL &&
                         avs_s0_writedata[5] && dut.st0.stream_active) active_override_requests++;

always @(posedge streamer_clk) begin
  if (qout_valid) begin
    assert(qout != OVERRIDE_VALUE) else $fatal(1, "override affected active playback");
    if (sample_idx < 20)
      assert(qout == 32'h00000011) else $fatal(1, "first payload mismatch");
    else if (sample_idx < 40)
      assert(qout == 32'h00000022) else $fatal(1, "second payload mismatch");
    else
      $fatal(1, "too many qout_valid samples");
    sample_idx <= sample_idx + 1;
  end
end

integer fh;

initial begin
  wait(done);
  repeat (20) @(posedge streamer_clk);
  assert(sample_idx == 40) else $fatal(1, "sample count mismatch");
  assert(buffer_error == 0) else $fatal(1, "unexpected buffer_error");
  assert(qout == OVERRIDE_VALUE) else $fatal(1, "pending override did not commit when idle");

  repeat (20) @(posedge clk);
  wait_qout_readback(OVERRIDE_VALUE);

  tb_require_scenario("override_requested_during_playback", active_override_requests);
  tb_require_scenario("payload_samples_checked", sample_idx, 40);
  tb_require_scenario("override_visible_after_completion", done && qout === OVERRIDE_VALUE);
  tb_require_scenario("override_readback_checked", avs_s0_readdata === 32'(OVERRIDE_VALUE));
  if (WIDTH_DATA > 32) begin
    // Change the live value between the low and high reads.
    avmm_write(OVERRIDE_H, 0);
    repeat (20) @(posedge streamer_clk);
    assert(qout === OVERRIDE_VALUE) else $fatal(1, "high word alone changed override");
    avmm_write(QOUT_OVERRIDE, 1);
    wait(dut.qout_clk === 1);
    avmm_read(QOUT_H);
    assert(avs_s0_readdata === (64'(OVERRIDE_VALUE) >> 32)) else $fatal(1, "torn QOUT snapshot");
    avmm_read(QOUT);
    assert(avs_s0_readdata === 1) else $fatal(1, "wrong new QOUT low word");
    avmm_read(QOUT_H);
    assert(avs_s0_readdata === 0) else $fatal(1, "stale QOUT high word");
  end
  $display("SUCCESS");
  fh = $fopen("SUCCESS", "w");
  $fclose(fh);
`ifndef VERILATOR
`ifndef IVERILOG
  $set_coverage_db_name("run_st_if_6.ucdb");
`endif
`endif
  $finish;
end

initial begin
  #1000 $fatal(1, "timeout");
end

`include "../../testbench/scenario_coverage.svh"
endmodule: tb_st_if_6

`default_nettype wire
