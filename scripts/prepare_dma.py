"""Install the PulsePins host sequencer and specialize the 24.1 mSGDMA."""

import hashlib
import os
from pathlib import Path


SUB = Path("base_hps/synthesis/submodules")
HASHES = {
    "base_hps_mm_interconnect_1.v": "8d373024ec2e5483e6893c2ed02a78ac9c842f6f43b3e4ff260e8c156416ebbb",
    "base_hps_mm_interconnect_1_router.sv": "6a218af2857542057e4badd8b2fba242451896e706b8e51461cdcefc2ae59df2",
    "base_hps_mm_interconnect_2.v": "673055eb3accb6db5621e751ce293182f716a1136a5c75613a27f8c773acc386",
    "base_hps_mm_interconnect_3.v": "24f825174fb895866f7beed38ac2e11d3e7257a2143c03a096f9ba882b399d0b",
    "base_hps_mm_interconnect_4.v": "ef24f7eab3cd607ec7fd52aed1ef67b943c78aac7311ba6f3238a21012884564",
    "base_hps_mm_interconnect_5.v": "e287dc3c1c88772167320a00212cb97e759633540462a0d20a354c56b53511d9",
    "base_hps_mm_interconnect_2_router.sv": "611dac3fe1eed625cf28b5868ba53af242593af784cf09b51e22518a5689b16f",
    "base_hps_mm_interconnect_3_router.sv": "bdbf2b7e0b1a9ccb6c6f7c476b60f738d876a10d068b188edb7165d9b12dd48f",
    "base_hps_mm_interconnect_4_router.sv": "51368e2b1103db6ae11ffe9f7407b40e9f2977865676ae346f352366a9b8c101",
    "base_hps_mm_interconnect_5_router.sv": "b509d750c895085b2f434d10a8b4df78038595a8b29254dda8de42388e74f31d",
    "altera_merlin_master_agent.sv": "8e2ee4a62b897e620cce631fda0b03d441e45f18a6258f7c753710f17fdf0a69",
    "altera_merlin_master_translator.sv": "abb05e49b3a4b67228ef499fa4b4e1e2062fc8b727c77fa8c31bd855fce9439a",
    "altera_merlin_traffic_limiter.sv": "fbb75d3ae50812bfbf547a0521d6484146917425f2e2af5bebb6e622bad20af3",
    "pp_response_bridge.sv": "bd070cb5714d2249ba35d8fa017e59c2c7174af026ad35ba2946b28de8b1d128",
    "base_hps_mm_interconnect_7.v": "290a968f75b6d95152eb1dc60800e1348422995575de0e3e407c9802ccdaf196",
    "base_hps_mm_interconnect_7_router.sv": "9a1fb12aaaec5735aabe45bc6dfaed90f586dbad75769129529b9454cec1bb49",
    "base_hps_avalon_st_adapter.v": "a682299ee5f98650488fe6cb2718d9340e9ec6d718b8d0965482066cd765e4ff",
    "base_hps_avalon_st_adapter_data_format_adapter_0.sv": "4d4842bcae15cadde4f68cd0ca4c06adb4283d8cf76a36b566deef111eaff8ad",
    "base_hps_avalon_st_adapter_data_format_adapter_0_state_ram.sv": "405dfe128703332f4e761fb32b94bd8b78d37496c78e501ecd1867789dfcc94f",
    "base_hps_avalon_st_adapter_data_format_adapter_0_data_ram.sv": "0ed9c4ea812e7bcf4d14d008d3e2ba990c7deda2c3b3615b6559fc8f9177d9fc",
    "base_hps_avalon_st_adapter_007_timing_adapter_0_fifo.sv": "734da5847ca60a9e8c6897b81f8498d9792f3d619d7fbfc48000feb9d33da4e4",
    "read_master.v": "da1f6e5ff37111a5d464a462172a5d14fc7f4a18d40b0539115a738c8d8a7ff0",
    "read_burst_control.v": "2a6e90f97d4984e5d4c000b18e0fa5f693d8a51916de73e4df5bb6b1d9246c7f",
    "base_hps_msgdma_1.v": "07f4fe1284ae3d3db709715749871783ea41c32201edc5bd123747c79cd7343c",
    "altera_merlin_width_adapter.sv": "b91f390d93fd92fa5cc259994d18398e3c3c048196954df075efdee11c09bd64",
    "altera_merlin_address_alignment.sv": "147842ecbe2c9485b748c7b3e517beafe11ec3c5f7ab75c7ecb17a6b1b656cc1",
    "altera_merlin_burst_adapter_13_1.sv": "7b8e453c2284df3b48cb045cdb815ad9012e345ed66031820aa68fd2e8b93feb",
    "altera_avalon_sc_fifo.v": "b71ebd28aab28bd9393df54e92fada1d4b02d0c8817afca0d6d497871dcf8850",
}

# Quartus 24.1: one extra address bit at combiner_qout and four-word ST.
WIDE_HASHES = {
    "base_hps_mm_interconnect_3.v": "78dc7a4590fcbf6fb472670e6a39eeccd1ed79ba85cd981e7c80ed444b1b3293",
    "base_hps_mm_interconnect_3_router.sv": "df2739775d620e81ee4e345b3a44018a1dbd1e50c45c9ef936961121e1b75627",
    "base_hps_avalon_st_adapter.v": "fa45f94b394c0eda465b17c9fe31aca585d1dca11bdcbbda43adf49533360330",
    "base_hps_avalon_st_adapter_data_format_adapter_0.sv": "ad6faf30d6067859d076e63691f4e3c7dbfe12095b80c68f0caab3d66a52e8f8",
}

DECISIONS = """
  // Compare before decrement, and keep the distinction between the two
  // uncompressed states out of the compressed packet length feedback.
  wire pp_more = (source0_valid && source0_ready) ?
                 ((state == ST_UNCOMP_TRANS) ? out_byte_cnt_reg != num_symbols_sig :
                                               out_uncomp_byte_cnt_reg != num_symbols_sig) :
                 (out_uncomp_byte_cnt_reg != 0);
  wire pp_new_comp = d0_in_valid && d0_in_compressed_read;
  wire pp_keep_comp = !source0_endofpacket ||
                      (d0_in_valid && !d0_in_write && !d0_in_uncompressed_read);
  wire pp_next_comp = ((state == ST_IDLE || source0_endofpacket) && pp_new_comp) ||
                      (state == ST_COMP_TRANS && pp_keep_comp);
  // The converter clamps min(remaining, limit, optional distance) to
  // at least one word. Compare in parallel rather than after the mux.
  wire pp_final = (d0_int_bytes_remaining == num_symbols_sig) ||
                  (d0_int_bytes_remaining > num_symbols_sig &&
                   d0_int_bytes_remaining <= the_min_byte_cnt_or_num_sym &&
                   (wrap_mask[PKT_BURSTWRAP_W-1] || d0_int_bytes_remaining <= d0_int_dist));
"""


def fixed_wrap(text):
    old = "  assign d0_int_dist"
    start = text.index(old)
    stop = text.index(";", start) + 1
    original = text[start:stop]
    assert "incremented_wrap_mask - ( d0_int_nxt_addr" in original
    return text[:start] + """
  // Both HPS SDRAM adapters force every input wrap bit high. The saved
  // wrap is either reset (zero) or all ones. The minimum ignores distance
  // on all ones; on zero the address contribution vanishes identically.
  localparam PP_FIXED_WRAP = !PIPE_INPUTS && !NO_WRAP_SUPPORT &&
      PKT_BURSTWRAP_W == 8 && OUT_BURSTWRAP_W == 8 && PKT_BYTE_CNT_W == 12 &&
      BURSTWRAP_CONST_MASK == 255 && BURSTWRAP_CONST_VALUE == 255;
  assign d0_int_dist = PP_FIXED_WRAP ? incremented_wrap_mask :
""" + "                       " + original.split("=", 1)[1].strip() + text[stop:]


def decisions(text):
    start = text.index("  always_comb begin : state_transition")
    text = text[:start] + DECISIONS + text[start:]
    for expr, alternative in (("~|nxt_uncomp_subburst_byte_cnt", "!pp_more"),
                              ("|nxt_uncomp_subburst_byte_cnt", "pp_more"),
                              ("(nxt_byte_cnt == d0_int_bytes_remaining) | next_state != ST_COMP_TRANS",
                               "pp_final || !pp_next_comp")):
        if text.count(expr) != 1:
            raise SystemExit("Unexpected burst converter")
        text = text.replace(expr, alternative)
    return text


BURST = """
  // PulsePins: 32-bit full words, fixed 256-beat wrapping bursts.
  // Track (remaining >= 1024 bytes) and (address not burst-aligned)
  // alongside the original counters. The next command stays on the same
  // edge, including a one-word prefix and a short final burst.
  (* preserve *) reg pp_full_block, pp_offset;
  (* preserve *) reg pp_one_block, pp_done;
  wire pp_borrow = pp_offset ? (length_counter[9:2] == 0) : pp_full_block;
  // Mirror the full 30-bit zero test without feeding its reduction into
  // master_read, read_complete and every pending-count carry stage.
  always @(posedge clk or posedge reset) begin
    if (reset) begin
      pp_done <= 1'b1;
      pp_one_block <= 1'b0;
    end else if (length_sync_reset) begin
      pp_done <= 1'b1;
      pp_one_block <= 1'b0;
    end else if (go) begin
      pp_done <= descriptor_length[29:0] == 0;
      pp_one_block <= descriptor_length[29:10] == 20'd1;
    end else if (address_increment_enable) begin
      if (pp_borrow)
        pp_one_block <= length_counter[29:10] == 20'd2;
      if (pp_offset)
        pp_done <= !pp_full_block && length_counter[9:0] == 10'd4;
      else if (pp_full_block)
        pp_done <= pp_one_block && length_counter[9:0] == 0;
      else
        pp_done <= length_counter[1:0] == 0;
    end
  end
  always @(posedge clk or posedge reset) begin
    if (reset) begin
      pp_full_block <= 1'b0;
      pp_offset <= 1'b0;
    end else begin
      if (length_sync_reset)
        pp_full_block <= 1'b0;
      else if (go)
        pp_full_block <= |descriptor_length[29:10];
      else if (address_increment_enable && pp_borrow)
        pp_full_block <= !pp_one_block;

      if (go)
        pp_offset <= |descriptor_address[9:2];
      else if (address_increment_enable)
        pp_offset <= pp_offset ? (address_counter[9:2] != 8'hff) :
                     (!pp_full_block && |length_counter[9:2]);
    end
  end
  assign master_burstcount = pp_offset ? 9'd1 :
                             pp_full_block ? 9'd256 : {1'b0, length_counter[9:2]};
"""


PENDING = """
  // Post a burst and retire one returned word independently. A returned
  // word contributes all ones (-1). Compress all three operands before
  // the single 11-bit carry chain; preserve modulo-2048 accounting.
  wire [10:0] pp_post = read_complete ? {2'b0, master_burstcount} : 11'b0;
  wire [10:0] pp_retire = {11{master_readdatavalid}};
  wire [10:0] pp_xor = pending_reads_counter ^ pp_post;
  wire [10:0] pp_carry = (pending_reads_counter & pp_post) | (pp_xor & pp_retire);
  always @* pending_reads_mux = (pp_xor ^ pp_retire) + (pp_carry << 1);
"""


def pending(text):
    start = text.index("  always @ (master_readdatavalid or read_complete")
    stop = text.index("  assign src_valid =", start)
    return text[:start] + PENDING + text[stop:]


def fifo_status(text):
    start = text.index("   always @ (negedge reset_n, posedge clk)")
    end = text.index("   always @* begin", start)
    return text[:start] + """
   // Precompute the push-only full flag. Any pop clears full, including
   // simultaneous transfers, because a full FIFO cannot accept a push.
   wire pp_push = in_ready && in_valid;
   wire pp_pop = out_ready && out_valid;
   (* keep *) wire pp_would_fill = full || (in_valid && next_wr_addr == rd_addr);
   wire pp_last = next_rd_addr == wr_addr;
   always @ (negedge reset_n, posedge clk) begin
      if (!reset_n) begin
         wr_addr <= 0;
         rd_addr <= 0;
         empty <= 1;
         full <= 0;
         out_valid <= 0;
      end else begin
         if (pp_push)
            wr_addr <= next_wr_addr;
         if (pp_pop)
            rd_addr <= next_rd_addr;
         full <= pp_would_fill && !pp_pop;
         if (pp_push != pp_pop)
            empty <= pp_pop && (empty || pp_last);
         // Even a simultaneous refill of the final slot invalidates the
         // current RAM output until its replacement has been read.
         out_valid <= !empty && !(pp_pop && pp_last);
      end
   end

""" + text[end:]


def completion(text):
    old = "  assign done = (length_counter == 0);"
    assert text.count(old) == 1
    return text.replace(old, "  assign done = pp_done;")


def stream_ready(text, words=3):
    # Keep the generated ports. The adapter only accepts whole 32-bit words.
    start = text.index("\n);", text.index("module base_hps_avalon_st_adapter_data_format_adapter_0 (")) + 3
    return text[:start] + f"\n   localparam integer WORDS = {words};" + """
   localparam [1:0] LAST = WORDS-1;
   reg [1:0] pp_start, pp_phase0, pp_phase1, pp_phase;
   reg pp_valid, pp_channel;
   reg [31:0] pp_data;
   reg [32*(WORDS-1)-1:0] pp_prefix0, pp_prefix1;
   wire [1:0] pp_input_phase = in_channel ? pp_phase1 : pp_phase0;
   wire [32*(WORDS-1)-1:0] pp_prefix = pp_channel ? pp_prefix1 : pp_prefix0;
   wire pp_space = out_ready || !out_valid;

   // Allow two clocks to initialize, as in the state RAM. Only a valid
   // final word in the input slot can block the arrival of another word.
   always @* in_ready = pp_start[1] && (!pp_valid || pp_phase != LAST || pp_space);
   always @(posedge clk or negedge reset_n) begin
      if (!reset_n) begin
         pp_start <= 0;
         pp_phase0 <= 0;
         pp_phase1 <= 0;
         pp_phase <= 0;
         pp_channel <= 0;
         pp_valid <= 0;
         pp_data <= 0;
         out_valid <= 0;
         out_data <= 0;
         out_channel <= 0;
      end else begin
         pp_start <= {pp_start[0], 1'b1};
         if (in_ready) begin
            pp_phase <= pp_input_phase;
            pp_channel <= in_channel;
            pp_valid <= in_valid;
            pp_data <= in_data;
            if (in_valid && !in_channel)
               pp_phase0 <= pp_phase0 == LAST ? 2'd0 : pp_phase0 + 1'b1;
            if (in_valid && in_channel)
               pp_phase1 <= pp_phase1 == LAST ? 2'd0 : pp_phase1 + 1'b1;
         end
         if (pp_space) begin
            out_valid <= pp_valid && pp_phase == LAST;
            out_channel <= pp_channel;
            out_data <= pp_phase == LAST ? {pp_prefix, pp_data} : '0;
         end
      end
   end

   // Each channel retains its own partial element through arbitrary
   // source switches. Each slot is filled before the final word arrives.
   genvar i;
   generate
   for (i = 0; i < WORDS-1; i = i+1) begin : gen_prefix
      always @(posedge clk) begin
         if (pp_valid && pp_phase == i) begin
            if (pp_channel)
               pp_prefix1[32*(WORDS-2-i) +: 32] <= pp_data;
            else
               pp_prefix0[32*(WORDS-2-i) +: 32] <= pp_data;
         end
      end
   end
   endgenerate
endmodule
"""


DMA_QUEUE = """
  // 1024 words total, including the read in flight and the four local
  // slots. A write reaches the RAM, the RAM output, then the slot. These
  // are the three edges of the original registered show-ahead queue.
  (* ramstyle = "M10K, no_rw_check" *) reg [FIFO_WIDTH-1:0] pp_ram [0:1023];
  (* ramstyle = "logic" *) reg [FIFO_WIDTH-1:0] pp_slot [0:3];
  reg [FIFO_WIDTH-1:0] pp_ram_q;
  reg [9:0] pp_wr, pp_fetch_ptr;
  reg [10:0] pp_used;
  reg [2:0] pp_buffered;
  reg [1:0] pp_head, pp_dest;
  reg pp_pending, pp_valid;

  // Issue without consulting src_ready. Once stalled with all four
  // reservations taken, there are at least three visible words to drain
  // while RAM fetches restart.
  wire pp_fetch = !pp_buffered[2] && (pp_used > pp_buffered);
  (* keep *) wire [10:0] pp_more_words = pp_used + 1'b1;
  (* keep *) wire [10:0] pp_fewer_words = pp_used - 1'b1;
  always @(posedge clk) begin
    if (fifo_write)
      pp_ram[pp_wr] <= fifo_write_data;
    pp_ram_q <= pp_ram[pp_fetch_ptr];
    if (pp_pending)
      pp_slot[pp_dest] <= pp_ram_q;
  end

  always @(posedge clk or posedge reset) begin
    if (reset) begin
      pp_wr <= 0;
      pp_fetch_ptr <= 0;
      pp_used <= 0;
      pp_buffered <= 0;
      pp_head <= 0;
      pp_dest <= 0;
      pp_pending <= 0;
      pp_valid <= 0;
    end else if (flush) begin
      pp_wr <= 0;
      pp_fetch_ptr <= 0;
      pp_used <= 0;
      pp_buffered <= 0;
      pp_head <= 0;
      pp_dest <= 0;
      pp_pending <= 0;
      pp_valid <= 0;
    end else begin
      if (fifo_write)
        pp_wr <= pp_wr + 1'b1;
      if (pp_fetch)
        pp_fetch_ptr <= pp_fetch_ptr + 1'b1;
      if (fifo_write != fifo_read)
        pp_used <= fifo_write ? pp_more_words : pp_fewer_words;
      if (pp_fetch != fifo_read)
        pp_buffered <= pp_fetch ? pp_buffered + 1'b1 : pp_buffered - 1'b1;
      if (fifo_read)
        pp_head <= pp_head + 1'b1;
      pp_dest <= pp_fetch_ptr[1:0];
      pp_pending <= pp_fetch;
      pp_valid <= (|pp_buffered[2:1]) || (pp_buffered[0] && !fifo_read);
    end
  end
  assign fifo_full = pp_used[10];
  assign fifo_used = pp_used[9:0];
  assign fifo_empty = !pp_valid;
  assign fifo_read_data = pp_slot[pp_head];
"""


def dma_queue(text):
    a = text.index("  scfifo the_master_to_st_fifo (")
    b = text.index("\n", text.index("  defparam the_master_to_st_fifo.overflow_checking"))
    return text[:a] + DMA_QUEUE + text[b:]


def host_wrapper(text):
    """Keep the original ports and generate named, width-matched connections."""
    header = text[:text.index(");", text.index("module base_hps_mm_interconnect_1 (")) + 2]
    pins = [
        ".clk(pll_core_clk_outclk0_clk)",
        ".reset(h2f_pipeline_clk_reset_reset_bridge_in_reset_reset)",
    ]
    for channel, fields in (
        ("aw", "id addr len size burst valid ready"),
        ("w", "id data strb last valid ready"),
        ("b", "id resp valid ready"),
        ("ar", "id addr len size burst valid ready"),
        ("r", "id data resp last valid ready"),
    ):
        for field in fields.split():
            name = channel + field
            pins.append(f".{name}(h2f_pipeline_m0_{name})")
    for name in "address read write byteenable writedata waitrequest readdata readdatavalid writeresponsevalid response".split():
        ports = []
        for i, branch in enumerate(("control", "ingress", "playback", "capture")):
            port = f"h2f_{branch}_s0_{name}"
            if name == "address" and i != 3:
                port = f"unused[{i}], " + port
            ports.append(port)
        pins.append(f".{name}({{{', '.join(reversed(ports))}}})")
    for name in "write writedata byteenable waitrequest".split():
        pins.append(f".descriptor_{name}(msgdma_1_descriptor_slave_{name})")
    return header + "\n  wire [2:0] unused;\n  pp_host_bus host (\n    " + ",\n    ".join(pins) + "\n  );\nendmodule\n"


def light_wrapper(text):
    """Keep the original ports and the generated command demultiplexer order."""
    header = text[:text.index(");", text.index("module base_hps_mm_interconnect_7 (")) + 2]
    pll = "mm_clock_crossing_bridge_0_s0"
    adc = "adc_ltc2308_adc_slave"
    names = (adc, "sysid_control_slave", "sysid_qsys_0_control_slave",
             "sysid_qsys_1_control_slave", pll, "led_pio_s1", "pb_pio_s1", "sw_pio_s1",
             "pio_trig_int_s1", "pio_trig_monitor_s1", "pio_aux_s1", "pio_cfg_s1", "pio_elapsed_s1")
    pins = [
        ".clk(pll_core_clk_outclk0_clk)",
        ".reset(h2f_lw_pipeline_clk_reset_reset_bridge_in_reset_reset)",
        ".address(address)", ".read(rd)", ".write(wr)", ".writedata(wdata)",
        f".adc_wait({adc}_waitrequest)", f".pll_wait({pll}_waitrequest)",
        f".pll_valid({pll}_readdatavalid)", f".byteenable({pll}_byteenable)",
        ".readdata({" + ", ".join(n + "_readdata" for n in reversed(names)) + "})",
    ]
    for channel, fields in (
        ("aw", "id addr len size burst valid ready"),
        ("w", "id data strb last valid ready"),
        ("b", "id resp valid ready"),
        ("ar", "id addr len size burst valid ready"),
        ("r", "id data resp last valid ready"),
    ):
        for field in fields.split():
            name = channel + field
            pins.append(f".{name}(h2f_lw_pipeline_m0_{name})")
    lines = ["wire [129:0] address;", "wire [12:0] rd, wr;", "wire [31:0] wdata;",
             f"assign {pll}_burstcount = 1'b1;", f"assign {pll}_debugaccess = 1'b0;"]
    for i, (name, width) in enumerate(zip(names, (3, 1, 1, 1, 10, 2, 2, 2, 3, 3, 3, 3, 2))):
        offset = 10*i + (0 if name == pll else 2)
        lines.append(f"assign {name}_address = address[{offset} +: {width}];")
        if f"{name}_write," in header:
            lines.extend((f"assign {name}_write = wr[{i}];", f"assign {name}_writedata = wdata;"))
            if name in (adc, pll):
                lines.append(f"assign {name}_read = rd[{i}];")
            else:
                lines.append(f"assign {name}_chipselect = rd[{i}] | wr[{i}];")
    lines.append("pp_light_bus light (\n    " + ",\n    ".join(pins) + "\n  );")
    return header + "\n  " + "\n  ".join(lines) + "\nendmodule\n"


def single_owner(text):
    # There is at most one command on a branch until its response.
    # Suppression on a change of destination can only affect idle ready.
    field = ".ENFORCE_ORDER             (1)"
    if text.count(field) != 1:
        raise SystemExit("Unexpected branch traffic limiter")
    return text.replace(field, field.replace("(1)", "(0)"))


def main():
    host = Path("ip/pp_response_bridge/pp_host_bus.sv")
    if hashlib.sha256(host.read_bytes()).hexdigest() != "b0bd810d0b857cc1b3f476becacd21a1fedf332c5fa1305b0b6400d5d107a630":
        raise SystemExit("Recheck branch ownership for this host sequencer")
    master = SUB / "read_master.v"
    text = master.read_text()
    hashes = HASHES.copy()
    wide = int(os.environ.get("DATA_WIDTH", "32")) > 32
    if wide:
        hashes.update(WIDE_HASHES)
    for name, expected in hashes.items():
        if hashlib.sha256((SUB / name).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"Unverified DMA source or configuration: {name}. Regenerate with Quartus 24.1.")
    start = text.index("  read_burst_control the_read_burst_control (")
    stop = text.index("\n", text.index("  defparam the_read_burst_control.BURST_WRAPPING_SUPPORT"))
    master.write_text(dma_queue(completion(pending(text[:start] + BURST + text[stop:]))))
    print("PulsePins DMA registered burst selectors:", hashlib.sha256(master.read_bytes()).hexdigest())
    burst = SUB / "altera_merlin_burst_adapter_13_1.sv"
    burst.write_text(fixed_wrap(decisions(burst.read_text())))
    print("PulsePins parallel burst decisions:", hashlib.sha256(burst.read_bytes()).hexdigest())
    packer = SUB / "base_hps_avalon_st_adapter_data_format_adapter_0.sv"
    packer.write_text(stream_ready(packer.read_text(), 4 if wide else 3))
    print("PulsePins input packing phases:", hashlib.sha256(packer.read_bytes()).hexdigest())
    fifo = SUB / "base_hps_avalon_st_adapter_007_timing_adapter_0_fifo.sv"
    fifo.write_text(fifo_status(fifo.read_text()))
    print("PulsePins FIFO stream adapter:", hashlib.sha256(fifo.read_bytes()).hexdigest())
    fabric = SUB / "base_hps_mm_interconnect_1.v"
    original = fabric.read_text()
    fabric.with_suffix(".v.vendor").write_text(original)
    fabric.write_text(host_wrapper(original))
    print("PulsePins independent host sequencers:", hashlib.sha256(fabric.read_bytes()).hexdigest())
    for i in range(2, 6):
        branch = SUB / f"base_hps_mm_interconnect_{i}.v"
        original = branch.read_text()
        branch.with_suffix(".v.vendor").write_text(original)
        branch.write_text(single_owner(original))
        print("PulsePins single-owner branch", i, hashlib.sha256(branch.read_bytes()).hexdigest())
    light = SUB / "base_hps_mm_interconnect_7.v"
    original = light.read_text()
    light.with_suffix(".v.vendor").write_text(original)
    light.write_text(light_wrapper(original))
    print("PulsePins lightweight sequencers:", hashlib.sha256(light.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
