// SPDX-License-Identifier: MIT
// 32-to-2 Multiplexer

`default_nettype none

module mux32to2 #(parameter int WIDTH = 32) (
    input  logic [WIDTH-1:0] in,
    input  logic [$clog2(WIDTH)-1:0] sel1,
    input  logic [$clog2(WIDTH)-1:0] sel2,
    output logic        out1,   // output 1
    output logic        out2    // output 2
);

    assign out1 = sel1 < WIDTH && in[sel1];
    assign out2 = sel2 < WIDTH && in[sel2];

endmodule

`default_nettype wire
