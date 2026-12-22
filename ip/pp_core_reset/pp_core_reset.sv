// SPDX-License-Identifier: MIT
// Same three release edges as a depth-two Platform Designer synchronizer:
// only its final register is replicated, never the metastability stages.
module pp_core_reset (
  input  wire clk,
  input  wire in_reset,
  output wire out_reset,
  output wire lw_reset,
  output wire control_reset,
  output wire ingress_reset,
  output wire playback_reset,
  output wire capture_reset,
  output wire dma_reset,
  output wire board_reset,
  output wire io_reset,
  output wire config_reset,
  output wire counter_reset,
  output wire aux_reset,
  output wire encoder_reset,
  output wire trig_reset,
  output wire qout_reset,
  output wire stream1_reset,
  output wire stream2_reset,
  output wire stream3_reset,
  output wire stream4_reset
);
  (* preserve, dont_merge *) logic [1:0] sync_r;
  (* preserve, dont_merge *) logic [9:0] fabric_r;
  (* preserve, dont_merge *) logic [8:0] local_r;

  always_ff @(posedge clk or posedge in_reset) begin
    if (in_reset) begin
      sync_r   <= '1;
      fabric_r <= '1;
      local_r  <= '1;
    end else begin
      sync_r   <= {sync_r[0], 1'b0};
      fabric_r <= {10{sync_r[1]}};
      local_r  <= {9{sync_r[1]}};
    end
  end

  assign {config_reset, io_reset, board_reset, dma_reset, capture_reset,
          playback_reset, ingress_reset, control_reset, lw_reset, out_reset} = fabric_r;
  assign {qout_reset, trig_reset, encoder_reset,
          stream4_reset, stream3_reset, stream2_reset, stream1_reset,
          aux_reset, counter_reset} = local_r;
endmodule
