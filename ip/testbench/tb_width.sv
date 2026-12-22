// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
module tb_width;
  localparam int W = `PP_DATA_WIDTH;
  localparam int B = W > 32 ? 128 : 96;
  localparam logic [W-1:0] V = W'(64'h89efabcd12345678);
  logic clk = 0, reset = 1;
  always #5 clk = ~clk;
  initial #30000 $fatal(1, "width test watchdog");

  logic in_valid = 0, in_channel, out_ready = 0;
  logic [31:0] in_data;
  wire in_ready, out_valid, out_channel;
  wire [B-1:0] out_data, decoded;
  base_hps_avalon_st_adapter_data_format_adapter_0 packer(.reset_n(!reset), .*);
  swap_endianness_words #(.WIDTH(B)) swap(.in(out_data), .out(decoded));

  task automatic send(input bit channel, input logic [31:0] word);
    in_data = {word[7:0], word[15:8], word[23:16], word[31:24]};
    in_channel = channel;
    in_valid = 1;
    do @(posedge clk); while (!in_ready);
    @(negedge clk);
    in_valid = 0;
  endtask

  wire [31:0] crc_out;
  wire crc_valid;
  crc32 #(.WIDTH(W)) crc(.clk, .reset, .data_en(out_valid && out_ready),
                          .data_in(decoded[W-1:0]), .crc_out, .crc_valid);
  wire top, bottom;
  mux32to2 #(.WIDTH(W)) select_bits(.in(decoded[W-1:0]), .sel1($clog2(W)'(W-1)),
                                   .sel2($clog2(W)'(0)), .out1(top), .out2(bottom));

  localparam int AW = W > 32 ? 5 : 4;
  logic [AW-1:0] address = 0;
  logic [31:0] data;
  logic wr = 0, rd = 0;
  wire [31:0] result;
  wire [W-1:0] combined;
  combiner dut(.clock_clk(clk), .reset_reset(reset), .clk, .clk_reset(reset),
               .avs_s0_address(address), .avs_s0_read(rd), .avs_s0_write(wr),
               .avs_s0_writedata(data), .avs_s0_readdata(result),
               .in1(V), .in2(W'(16'h2345)), .in3(W'(16'h6789)), .in4(W'(16'habcd)), .o(combined));

  task automatic write_reg(input int addr, input logic [31:0] value);
    address = addr; data = value; wr = 1;
    @(negedge clk);
    wr = 0;
  endtask
  task automatic read_reg(input int addr, input logic [31:0] expected);
    address = addr; rd = 1;
    @(negedge clk);
    rd = 0;
    if (result !== expected) $fatal(1, "MMIO %0d: got %h expected %h", addr, result, expected);
  endtask

  initial begin
    repeat (3) @(negedge clk);
    reset = 0;
    send(0, 'hbad);
    reset = 1;
    repeat (2) @(negedge clk);
    reset = 0;
    send(0, 1); send(1, 2);
    send(1, 22); send(0, 11);
    if (W > 32) begin
      send(0, 64'(V) >> 32);
      send(1, 64'(~V & {W{1'b1}}) >> 32);
    end
    send(0, V); send(1, W'(~V));
    repeat (4) begin
      @(negedge clk);
      if (in_ready || !out_valid || out_channel || decoded !== {32'd1, 32'd11, (B-64)'(V)})
        $fatal(1, "partial records mixed or output changed under stall: %h", decoded);
    end
    if (top !== V[W-1] || bottom !== V[0]) $fatal(1, "counter selection");
    out_ready = 1;
    @(negedge clk);
    if (!out_valid || !out_channel || decoded !== {32'd2, 32'd22, (B-64)'(W'(~V))})
      $fatal(1, "channel 1: %h", decoded);
    @(negedge clk);
    if (!crc_valid || crc_out !== `EXPECTED_CRC) $fatal(1, "CRC: %h", crc_out);
    @(negedge clk);
    if (crc_valid || out_valid) $fatal(1, "duplicate record");
    write_reg(0, 10); // BLOCK16
    repeat (24) @(negedge clk);
    if (combined !== W'(64'habcd678923455678)) $fatal(1, "BLOCK16: %h", combined);
    write_reg(0, 12); // SUM1234
    repeat (24) @(negedge clk);
    if (combined !== W'(V + 16'h2345 + 16'h6789 + 16'habcd)) $fatal(1, "SUM1234");
    if (W > 32) begin
      write_reg(19, 64'(V) >> 32);
      read_reg(3, 0); read_reg(19, 0); // high write alone has no effect
      write_reg(3, V); read_reg(3, V);
      write_reg(19, 0); write_reg(3, 0);
      read_reg(19, 64'(V) >> 32); // frozen with the preceding low read
      read_reg(3, 0); read_reg(19, 0);
    end
    $display("PASS: %0d-bit packing, source switching, stalls, CRC, counter, combiner and MMIO", W);
    $finish;
  end
endmodule
