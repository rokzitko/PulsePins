// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// https://prng.di.unimi.it/: A PRNG Shootout

`default_nettype none

module prng64_xorshift (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,          // advance when 1
    input  wire        reseed,      // load seed when 1
    input  wire [63:0] seed,        // must be non-zero
    output reg [63:0] rnd
);
    logic [63:0] x;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x <= 64'h1;  // safe non-zero default
        end else if (reseed) begin
            x <= (seed == 64'h0) ? 64'h1 : seed;
        end else if (en) begin
            x <= x ^ (x << 13);
            x <= x ^ (x >> 7);
            x <= x ^ (x << 17);
        end
    end

    assign rnd = x;
endmodule

module prng_xoroshiro128plus (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,          // advance when 1
    input  wire        reseed,      // load new seed when 1
    input  wire [127:0] seed,       // must be non-zero
    output logic [63:0] rnd
);
    localparam logic [63:0] RESET_S0 = 64'h0123456789ABCDEF;
    localparam logic [63:0] RESET_S1 = 64'hFEDCBA9876543210;
    logic [63:0] s0, s1;

    // rotate-left function
    function automatic logic [63:0] rotl64 (
        input logic [63:0] x,
        input int unsigned k
    );
        rotl64 = (x << k) | (x >> (64 - k));
    endfunction

    function automatic logic [127:0] step(input logic [63:0] a, b);
        logic [63:0] mixed;
        mixed = a ^ b;
        step = {rotl64(a, 55) ^ mixed ^ (mixed << 14), rotl64(mixed, 36)};
    endfunction

    wire [63:0] seed0 = (seed[63:0] == 64'h0) ? 64'h1 : seed[63:0];
    wire [63:0] seed1 = (seed[127:64] == 64'h0) ? 64'h2 : seed[127:64];

    // rnd is the sample ready for consumption. Keep the state one step ahead
    // so the adder and state transition run in parallel, even on consecutive reads.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rnd <= RESET_S0 + RESET_S1;
            {s0, s1} <= step(RESET_S0, RESET_S1);
        end else if (reseed) begin
            rnd <= seed0 + seed1;
            {s0, s1} <= step(seed0, seed1);
        end else if (en) begin
            rnd <= s0 + s1;
            {s0, s1} <= step(s0, s1);
        end
    end

endmodule
