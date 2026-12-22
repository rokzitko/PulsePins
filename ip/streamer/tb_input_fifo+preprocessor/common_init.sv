// Shared initialization, tracing, and symbolic control encodings for the combined
// input-FIFO + preprocessor testbench family.
//
// These tests focus on how ingress buffering and the store/replay preprocessor interact, so the
// common file provides the repeated clock/reset setup, DUT wiring, and debug visibility.
reg clk;
reg reset;

initial clk = 1;
always #0.5 clk = ~clk;

initial begin
  reset <= 1;
  #1 reset <= 0;
end

// Interface
// The directed vectors supply three 32-bit literals; resize only the sample.
reg [95:0] data;
wire [WIDTH_TOTAL-1:0] din = {data[95:32], WIDTH_DATA'(data[31:0])};
reg wrreq;                   // din_valid
wire full;                   // ~din_ready
wire din_ready = ~full;

wire [WIDTH_TOTAL-1:0] q;   // dout
wire empty;                  // ~dout_valid
reg rdreq;                   // dout_ready

always @(posedge clk) begin
  $strobe("t=%8.3f d=%4h wr=%b | co=%h ctr=%h d=%h din_valid=%b din_ready=%b | pass=%b di=%b store=%b replay=%b | i=%d j=%d dout=%4h valid=%h | used2=%d q=%4h rdreq=%b empty=%b", $realtime,
    data, wrreq,
    dut.proc.control, dut.proc.counter, dut.proc.data, dut.proc.din_valid, dut.proc.din_ready,
    dut.proc.pass, dut.proc.discard, dut.proc.store, dut.proc.replay,
    dut.proc.i, dut.proc.j,
    dut.proc.dout, dut.proc.dout_valid,
    dut.used2,
    q, rdreq, empty
   );
end

input_fifo dut(
.clk,
.reset,

.data(din),
.wrreq,
.full,

.q,
.empty,
.rdreq
);

localparam [31:0] PASS = 0;
localparam [31:0] NOPASS = 1 << BIT_NOPASS;
localparam [31:0] TERMINATE = 1 << BIT_TERMINATE;
localparam [31:0] STORE0 = (1 << BIT_NOPASS) + (1 << BIT_STORE) + (0 << BIT_POSITIONS_LO);
localparam [31:0] STORE1 = (1 << BIT_NOPASS) + (1 << BIT_STORE) + (1 << BIT_POSITIONS_LO);
localparam [31:0] STORE2 = (1 << BIT_NOPASS) + (1 << BIT_STORE) + (2 << BIT_POSITIONS_LO);
localparam [31:0] STORE3 = (1 << BIT_NOPASS) + (1 << BIT_STORE) + (3 << BIT_POSITIONS_LO);
localparam [31:0] REPLAY = (1 << BIT_NOPASS) + (1 << BIT_REPLAY);

task automatic check_word(input logic [31:0] control, count, input logic [WIDTH_DATA-1:0] value);
  do @(posedge clk); while (rdreq !== 1'b1);
  assert(!empty && q === {control, count, value}) else $fatal(1, "unexpected FIFO word: %h", q);
endtask

task automatic check_sequence(input int repetitions, length);
  check_word(PASS, 'hff, 'h01ff);
  check_word(PASS, 'hff, 'h03ff);
  check_word(PASS, 'hff, 'h08ff);
  check_word(PASS, 'hff, 'h09ff);
  repeat (repetitions) begin
    check_word(STORE0, 'h1234, 'h04ff);
    if (length == 4) begin
      check_word(STORE1, 'h1234, 'h05ee);
      check_word(STORE2, 'h1234, 'h06dd);
      check_word(STORE3, 'h1234, 'h07cc);
    end
  end
  check_word(PASS, 'hff, 'h0aff);
  check_word(PASS, 'hff, 'h0bff);
endtask

wire [WIDTH_TOTAL-1:0] cov_din = dut.proc.din;
wire cov_valid = dut.proc.din_valid;
wire cov_ready = dut.proc.din_ready;
wire cov_output = dut.proc.dout_valid;
wire cov_output_ready = dut.proc.dout_ready;
wire cov_active = dut.proc.active;
wire cov_infinite = dut.proc.infinite;
`include "../tb_preprocessor/scenarios.svh"
