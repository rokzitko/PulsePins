// Combinational output combiner.
//
// This block implements the same programming model and combination semantics as the main
// registered combiner, but leaves the output path combinational. It is mainly useful when
// latency is more important than clocked datapath boundaries.
// Architectural overview lives in `ip/combiner/README.md` and `docs/docs/combiner.md`.

`ifndef PP_DATA_WIDTH
`define PP_DATA_WIDTH 32
`endif
module combiner_comb #(
 parameter int WIDTH = `PP_DATA_WIDTH
)(
 input  wire [(WIDTH > 32 ? 5 : 4)-1:0] avs_s0_address,
 input  wire             avs_s0_read,
 output reg  [31:0]      avs_s0_readdata,
 input  wire             avs_s0_write,
 input  wire [31:0]      avs_s0_writedata,
 input  wire             clock_clk,         // clock in the control domain
 input  wire             reset_reset,
 input  wire             clk,               // clock in the signal domain
 input  wire [WIDTH-1:0] in1,
 input  wire [WIDTH-1:0] in2,
 input  wire [WIDTH-1:0] in3,
 input  wire [WIDTH-1:0] in4,
 output wire [WIDTH-1:0] o
);

logic [31:0] cfg; // configuration register

localparam WIDTH_MODE = 4;
logic [WIDTH_MODE-1:0] mode; // selected input in multiplexer mode or some combining operation
assign mode = cfg[WIDTH_MODE-1:0];

localparam [WIDTH_MODE-1:0] SEL1 = 4'd0, SEL2 = 4'd1, SEL3 = 4'd2, SEL4 = 4'd3,         // select
                            AND = 4'd4, OR = 4'd5, XOR = 4'd6, XNOR = 4'd7, MAJ = 4'd8, // logic operation
                            BLOCK8 = 4'd9, BLOCK16 = 4'd10,                             // blocking
                            SUM12 = 4'd11, SUM1234 = 4'd12,                             // algebraic sum
                            DIFF12 = 4'd13;                                             // algebraic difference

`define B_FORCEo 16
`define B_FORCE1 17
`define B_FORCE2 18
`define B_FORCE3 19
`define B_FORCE4 20

// true = put the value in valueo on the output port o instead of the computed value
logic forceo;
assign forceo = cfg[`B_FORCEo];

// true = use the value in value? instead of the value in the input port in?
logic force1, force2, force3, force4;
assign force1 = cfg[`B_FORCE1];
assign force2 = cfg[`B_FORCE2];
assign force3 = cfg[`B_FORCE3];
assign force4 = cfg[`B_FORCE4];

`define B_RBo 24
`define B_RB1 25
`define B_RB2 26
`define B_RB3 27
`define B_RB4 28

// false = read the value in value?
// true = read the value in the in/out port
logic rbo, rb1, rb2, rb3, rb4;
assign rbo = cfg[`B_RBo];
assign rb1 = cfg[`B_RB1];
assign rb2 = cfg[`B_RB2];
assign rb3 = cfg[`B_RB3];
assign rb4 = cfg[`B_RB4];

logic [WIDTH-1:0] inverto, invert1, invert2, invert3, invert4; // inversion patterns
logic [WIDTH-1:0] masko, mask1, mask2, mask3, mask4;           // filter masks
logic [WIDTH-1:0] valueo, value1, value2, value3, value4;      // override values

logic cfg_update;
wire [WIDTH-1:0] o_clock = o, in1_clock = in1, in2_clock = in2, in3_clock = in3, in4_clock = in4;
`include "../combiner/combiner_registers.vh"

// Apply input forcing first, then inversion.
logic [WIDTH-1:0] x1, x2, x3, x4;

assign x1 = (force1 ? value1 : in1) ^ invert1;
assign x2 = (force2 ? value2 : in2) ^ invert2;
assign x3 = (force3 ? value3 : in3) ^ invert3;
assign x4 = (force4 ? value4 : in4) ^ invert4;

// Apply input masks after forcing and inversion.
logic [WIDTH-1:0] y1, y2, y3, y4;
assign y1 = x1 & mask1;
assign y2 = x2 & mask2;
assign y3 = x3 & mask3;
assign y4 = x4 & mask4;

function automatic logic [WIDTH-1:0] majority4 (
 input logic [WIDTH-1:0] a,
 input logic [WIDTH-1:0] b,
 input logic [WIDTH-1:0] c,
 input logic [WIDTH-1:0] d
);
// At each bit position: majority = 1 if at least 3 inputs are 1
majority4 = (a & b & c) |
            (a & b & d) |
            (a & c & d) |
            (b & c & d);
endfunction

logic [WIDTH-1:0] z;
always_comb begin
  unique case (mode)
    SEL1:    z = y1;
    SEL2:    z = y2;
    SEL3:    z = y3;
    SEL4:    z = y4;
    AND:     z = y1 & y2 & y3 & y4;
    OR:      z = y1 | y2 | y3 | y4;
    XOR:     z = y1 ^ y2 ^ y3 ^ y4;
    XNOR:    z = y1 ~^ y2 ~^ y3 ~^ y4;
    MAJ:     z = majority4(y1, y2, y3, y4);
    BLOCK8:  z = { y4[7:0], y3[7:0], y2[7:0], y1[7:0] };
    BLOCK16: z = { y4[15:0], y3[15:0], y2[15:0], y1[15:0] };
    SUM12:   z = y1+y2;
    SUM1234: z = y1+y2+y3+y4;
    DIFF12:  z = y1-y2;
    default: z = '0;
  endcase
end

// Output forcing bypasses the normal output inversion/masking path.
assign o = (forceo ? valueo : (z ^ inverto) & masko);

endmodule
