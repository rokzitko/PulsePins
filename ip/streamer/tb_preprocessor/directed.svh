// The directed vectors use three 32-bit literals. Resize only the sample
// when connecting them to the logical preprocessor interface.
reg [95:0] din;
wire [WIDTH_TOTAL-1:0] cov_din = {din[95:32], WIDTH_DATA'(din[31:0])};
wire [WIDTH_TOTAL-1:0] dout;
wire dout_valid;

task automatic check_pass(input logic [WIDTH_DATA-1:0] value);
  do @(posedge clk); while (dout_valid !== 1'b1);
  assert(dout === {32'd0, 32'hff, value}) else $fatal(1, "unexpected pass word: %h", dout);
endtask

task automatic check_replay(input logic [WIDTH_DATA-1:0] value);
  do @(posedge clk); while (dout_valid !== 1'b1);
  assert(dout[WIDTH_DATA+31:0] === {32'h1234, value}) else $fatal(1, "unexpected replay word: %h", dout);
endtask

task automatic check_prefix;
  check_pass('h01ff);
  check_pass('h03ff);
  check_pass('h08ff);
  check_pass('h09ff);
endtask

task automatic check_four;
  check_replay('h04ff);
  check_replay('h05ee);
  check_replay('h06dd);
  check_replay('h07cc);
endtask
