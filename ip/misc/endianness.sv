// Endianness conversions
// Rok Zitko, 2025

`default_nettype none // turn off implicit data types

module swap_endianness_words #(parameter int WIDTH = 96)
(
  input wire [WIDTH-1:0] in,
  output wire [WIDTH-1:0] out
);

// Reverse bytes within each Avalon word; keep control, count and data in order.
genvar i, b;
generate
  for (i = 0; i < WIDTH/32; i = i+1) begin : gen_word
    for (b = 0; b < 4; b = b+1) begin : gen_byte
      assign out[32*i+8*b +: 8] = in[32*i+8*(3-b) +: 8];
    end
  end
endgenerate

endmodule

`default_nettype wire // turn implicit nets on again to avoid side-effects
