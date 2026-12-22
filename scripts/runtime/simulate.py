"""Exercise a generated PulsePins system at both internal clock rates."""

import argparse
from datetime import datetime
from pathlib import Path
import re
import subprocess


HERE = Path(__file__).resolve().parent
RATES = (100, 125)


def system(project):
    """Keep the generated connections, including the full-bus branch bridges."""
    top = (project / "pulsepins.sv").read_text()
    qsys = (project / "base_hps/synthesis/base_hps.v").read_text()
    instances = {m[2]: m[0] for m in re.finditer(
        r"^\t(\w+) (?:#\(.*?^\t\) )?(\w+) \(\n.*?^\t\);", qsys, re.M | re.S)}
    selected = ["h2f_pipeline", "msgdma_1", "st_mux_1", "combiner_qout"]
    selected.extend(name for name, body in instances.items()
                    if name == "reset_bridge_0" or
                    (name.startswith("rst_controller") and "(clk_1_clk_clk)" in body))
    for i in range(1, 5):
        selected.extend([f"fifo_{i}", f"st_interface_{i}"])
    selected.extend(name for name, body in instances.items()
                    if "altera_avalon_mm_bridge #(" in body or "pp_response_bridge #(" in body
                    or ("altera_axi_bridge #(" in body and name not in ("h2f_pipeline", "h2f_lw_pipeline"))
                    or (name.startswith("avalon_st_adapter") and
                        re.search(r"\((fifo_[1-4]_out|msgdma_1_st_source|st_mux_1_avalon)", body)))
    masters = [name + "_m0_" for name in selected] + ["msgdma_1_mm_read_"]
    selected.extend(name for name, body in instances.items()
                    if name.startswith("mm_interconnect_") and any(m in body for m in masters))
    body = "\n".join(instances[name] for name in selected)
    # Connect the exported streamer conduits as in the fitted top level.
    for port, net in re.findall(r"\.(st_interface_\d_conduit_end_\w+)\((\w+)\)", top):
        body = body.replace(f"({port})", f"({net})")
    # The SDRAM interconnect number changes when another bridge is inserted.
    def rename(text):
        text = text.replace("hps_0_h2f_axi_master_", "cpu_")
        return re.sub(r"mm_interconnect_\d+_hps_0_f2h_sdram0_data_", "ram_", text)

    declarations = [f"logic {width} {name};" for width, name in
                    re.findall(r"^\s*wire\s+(\[\d+:0\])?\s*(\w+);", qsys, re.M)
                    if f"({name})" in body]
    outputs = top[top.index("// Combined signals"):top.index("logic [`WIDTH_TRIGGER_ALL-1:0] combiner_trig_in_in1")]
    combine = top[top.index("assign combiner_qout_in_in1"):top.index("`else", top.index("`ifdef QOUT_COMBINER"))]
    return rename("\n".join(declarations + [outputs, body, combine, "`endif"]))


def sources(project):
    sub = project / "base_hps/synthesis/submodules"
    patterns = ("base_hps_mm_interconnect_*.*v", "altera_merlin_*.*v", "altera_*burst_converter.sv",
                "altera_avalon_s*.*v", "altera_avalon_mm_bridge.v", "altera_axi_bridge.sv", "pp_response_bridge.sv",
                "altera_reset_*.v", "pp_core_reset.sv", "altera_std_synchronizer*.v", "base_hps_avalon_st_adapter*.*v",
                "base_hps_fifo_1.v", "st_mux_if.sv", "combiner.sv", "base_hps_msgdma_1.v",
                "dispatcher.v", "descriptor_buffers.v", "fifo_with_byteenables.v", "read_*.v",
                "write_signal_breakout.v", "response_block.v", "csr_block.v", "MM_to_ST_Adapter.v")
    files = sorted({f for pattern in patterns for f in sub.glob(pattern)})
    hw = (project / "st_interface_hw.tcl").read_text().split("add_fileset SIM_VERILOG")[0]
    for name, path in re.findall(r"add_fileset_file (\S+) SYSTEMVERILOG PATH (\S+)", hw):
        if (sub / name).read_bytes() != (project / path).read_bytes():
            raise ValueError(f"Stale generated RTL: {path}")
        files.append(sub / name)
    return [*files, project / "ip/misc/delay.sv", project / "ip/pp_response_bridge/pp_host_bus.sv"]


def icarus_sources(project, out):
    """Translate two Quartus 24.1 constructs only in the simulation directory."""
    for path in sources(project):
        if path.name in ("altera_merlin_axi_master_ni.sv", "altera_std_synchronizer.v"):
            # Unused AXI master; altera_mf already provides the synchronizer.
            continue
        if path.name == "altera_merlin_axi_slave_ni.sv":
            # Overlapping implications: check on the same rising edge.
            text, n = re.subn(
                r"ERROR_\w+:\s*assert property \( @\(posedge aclk\)\s*"
                r"disable iff \(areset\) \((\S+) \|-> (\S+)\)\s*\);",
                r"always @(posedge aclk) if (!areset && (\1) && !(\2)) "
                r'$fatal(1, "AXI response FIFO assertion failed");', path.read_text())
            if n != 5:
                raise ValueError(f"Unexpected AXI assertions: {path}")
        elif path.name == "altera_merlin_width_adapter.sv":
            text, n = re.subn(r"(\w+_array)\s+= '\{RATIO \{0\} \};",
                              r"for (int i=0; i<RATIO; i++) \1[i] = 0;", path.read_text())
            if n != 2:
                raise ValueError(f"Unexpected width adapter: {path}")
        else:
            yield path
            continue
        copy = out / path.name
        copy.write_text(text)
        yield copy


def run(out, log, command):
    with (out / log).open("w") as stream:
        result = subprocess.run(command, cwd=out, stdout=stream, stderr=subprocess.STDOUT, timeout=600)
    text = (out / log).read_text(errors="replace")
    if result.returncode or re.search(r"\*\* (Error|Fatal)", text):
        raise RuntimeError(f"{out / log}:\n{text[-1600:]}")
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, help="directory containing the generated base_hps system")
    parser.add_argument("output", type=Path, nargs="?", help="isolated simulation directory")
    parser.add_argument("--reference", type=Path, help="previous simulation directory for cycle comparison")
    parser.add_argument("--icarus", type=Path, metavar="QUARTUS_SIM_LIB", help="use Icarus with Quartus simulation libraries")
    args = parser.parse_args()
    project = args.project.resolve()
    stamp = datetime.now().astimezone().strftime("%Y%m%d-%H%M%S-%f%z")
    out = (args.output or project / "ip/streamer/.sim/runtime" / stamp).resolve()
    if args.reference and args.reference.resolve() == out:
        parser.error("Choose an output directory separate from the reference")
    out.mkdir(parents=True, exist_ok=False)
    print("Runtime logs and traces:", out, flush=True)
    (out / "system.svh").write_text(system(project))
    width = int((project / "pp_width.tcl").read_text().split()[-1])
    if args.icarus:
        lib = args.icarus.resolve()
        rtl = list(icarus_sources(project, out))
    else:
        run(out, "vlib.log", ["vlib", "work"])
        run(out, "vlog.log", ["vlog", "-sv", f"+define+PP_DATA_WIDTH={width}",
                              f"+incdir+{project}/ip/streamer", f"+incdir+{project}/ip/combiner", f"+incdir+{out}",
                              *sources(project), HERE / "playback.sv"])
    failures = []
    for rate in RATES:
        print(datetime.now().astimezone().isoformat(timespec="seconds"), project, rate, "MHz", flush=True)
        trace = out / f"trace-{rate}.txt"
        try:
            if args.icarus:
                run(out, f"iverilog-{rate}.log", [
                    "iverilog", "-g2012", "-gsupported-assertions", "-DIVERILOG", f"-DPP_DATA_WIDTH={width}",
                    "-s", "playback", f"-Pplayback.MHz={rate}", "-o", "simulation",
                    f"-I{project}/ip/streamer", f"-I{project}/base_hps/synthesis/submodules",
                    *rtl, HERE / "playback.sv", "-l", lib / "altera_mf.v", "-l", lib / "220model.v"])
                text = run(out, f"vvp-{rate}.log", ["vvp", "-N", "simulation"])
            else:
                text = run(out, f"vsim-{rate}.log", [
                    "vsim", "-c", "-t", "1ps", "-L", "altera_mf_ver", "-L", "lpm_ver",
                    "-do", "onbreak {quit -code 1}; onerror {quit -code 1}; run -all; quit -code 0",
                    f"-gMHz={rate}", "playback"])
            if "TEST PASS:" not in text or not trace.is_file() or not trace.stat().st_size:
                raise RuntimeError(f"Incomplete run for {rate} MHz")
            print("\n".join(line for line in text.splitlines() if "CHECK " in line or "TEST PASS:" in line))
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            print(error, flush=True)
            failures.append(rate)
        # A later bus-ordering failure should not hide a completed trace.
        if trace.is_file() and trace.stat().st_size:
            ref = args.reference / trace.name if args.reference else out / f"trace-{RATES[0]}.txt"
            if ref != trace:
                if not ref.is_file() or trace.read_bytes() != ref.read_bytes():
                    print(f"Missing or mismatched reference: {trace} vs {ref}")
                    if rate not in failures:
                        failures.append(rate)
                else:
                    print("Matched", ref)
    if failures:
        raise SystemExit(f"Simulation failed at {failures} MHz")


if __name__ == "__main__":
    main()
