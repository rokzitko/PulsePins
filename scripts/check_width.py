"""Vendor-independent regression for the actual adapter specialization and sample path."""

import argparse
from pathlib import Path
import subprocess
import zlib

from prepare_dma import stream_ready


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("width", type=int, choices=(16, 24, 32, 48, 64))
    width = parser.parse_args().width
    work = Path("ip/streamer/.sim") / f"width-{width}"
    work.mkdir(parents=True, exist_ok=True)
    bits = 128 if width > 32 else 96
    # This is the generated port list consumed by prepare_dma.stream_ready.
    packer = work / "packer.sv"
    packer.write_text(stream_ready(f"""
module base_hps_avalon_st_adapter_data_format_adapter_0 (
  input clk, reset_n, in_valid, in_channel, out_ready,
  input [31:0] in_data,
  output reg in_ready, out_valid, out_channel,
  output reg [{bits-1}:0] out_data
);
""", bits // 32))
    vector = bytes.fromhex("78563412cdabef89")[:width // 8]
    crc = zlib.crc32(vector + bytes(x ^ 255 for x in vector))
    image = work / "width.vvp"
    subprocess.run(["iverilog", "-g2012", "-Iip/combiner", "-DIVERILOG", f"-DPP_DATA_WIDTH={width}",
                    f"-DEXPECTED_CRC=32'h{crc:08x}", "-s", "tb_width", "-o", image, packer,
                    "ip/misc/endianness.sv", "ip/misc/crc32.sv", "ip/misc/cdc.sv",
                    "ip/combiner/combiner.sv", "ip/counter/mux32to2.sv",
                    "ip/testbench/tb_width.sv"], check=True)
    subprocess.run(["vvp", image], check=True, timeout=30)


if __name__ == "__main__":
    main()
