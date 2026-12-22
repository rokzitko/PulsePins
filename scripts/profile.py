"""Prepare a private build directory for one PulsePins data width."""

import argparse
from pathlib import Path
import re
import struct
import subprocess


def write(path, text):
    if not path.exists() or path.read_text() != text:
        path.write_text(text)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("width", type=int, choices=(16, 24, 32, 48, 64))
    width = parser.parse_args().width
    dest = Path(".build") / str(width)
    dest.mkdir(parents=True, exist_ok=True)

    # Include local source edits and new files, excluding generated artifacts.
    # Do not let Quartus overwrite tracked files or write into another build.
    sources = subprocess.check_output([
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
        "--", "ip", "scripts", "python", "c++", "tests", "Makefile",
        "tools/rle32_to_vcd", "tools/spi_payload",
        ":(glob)*.qpf", ":(glob)*.cof", ":(glob)*.sdc", ":(glob)*.sv", ":(glob)*.tcl",
    ]).split(b"\0")
    files = [p for p in sources if p and Path(p.decode()).exists()
             and p != b"c++/third_party/asio" and p != b"pp_width.tcl"]
    files.extend(p.encode() for p in ("Makefile.local", "local.qsf") if Path(p).exists())
    # Drop deleted/renamed sources without touching the tools' generated files.
    manifest = dest / ".profile-files"
    if manifest.exists():
        for stale in set(manifest.read_bytes().split(b"\0")) - set(files):
            path = dest / stale.decode()
            if stale and path.parent.resolve().is_relative_to(dest.resolve()):
                path.unlink(missing_ok=True)
    subprocess.run(["rsync", "-a", "--from0", "--files-from=-", "./", str(dest)],
                   input=b"\0".join(files), check=True)
    manifest.write_bytes(b"\0".join(files))
    for path in ("tidbit", "docs", "image", "I2C", "contrib", "c++/third_party/asio"):
        link = dest / path
        if link.is_symlink() and link.resolve() != Path(path).resolve():
            link.unlink()
        if not link.is_symlink():
            link.symlink_to(Path(path).absolute(), target_is_directory=True)

    write(dest / "width.mk", f"override DATA_WIDTH := {width}\n")
    write(dest / "pp_width.tcl", f"set pp_width {width}\n")
    qsys = Path("base_hps.qsys").read_text()
    abi = 6 if width == 32 else (6 << 8) | width
    for key, old, new in (("id", 6, abi), ("width_data", 32, width)):
        field = f'<parameter name="{key}" value="{old}"'
        if qsys.count(field) != 1:
            raise SystemExit(f"Unexpected base_hps.qsys {key}")
        qsys = qsys.replace(field, f'<parameter name="{key}" value="{new}"')
    write(dest / "base_hps.qsys", qsys)
    qsf = Path("pulsepins.qsf").read_text()
    qsf += f"\nset_global_assignment -name VERILOG_MACRO \"PP_DATA_WIDTH={width}\"\n"
    qsf += "set_global_assignment -name SEARCH_PATH ip/combiner\n"
    if width == 48:
        qsf, count = re.subn(r"(?m)^.*WEAK_PULL_UP_RESISTOR .*GPI0TRIG\[[4-7]\]\n", "", qsf)
        if count != 4:
            raise SystemExit("Check pull-ups on the four repurposed trigger inputs")
        # Rename both location and I/O standard assignments, keeping the
        # existing package pins as the single source of board wiring.
        extra = ([f"GPI0AUX[{i}]" for i in range(8)] +
                 [f"GPI0GPIO{i}" for i in range(22, 26)] +
                 [f"GPI0TRIG[{i}]" for i in range(4, 8)])
        for bit, pin in enumerate(extra, 32):
            if qsf.count(f"-to {pin}\n") != 2:
                raise SystemExit(f"Check assignments for {pin}")
            qsf = qsf.replace(f"-to {pin}\n", f"-to GPI1Q[{bit}]\n")
        qsf += 'set_global_assignment -name VERILOG_MACRO "PP_DE10_48=1"\n'
    write(dest / "pulsepins.qsf", qsf)

    # The board regression loads this 32-bit PPBF fixture by name.
    # Adapt its sample field only; preserve flags, counts and control words.
    if width != 32:
        fixture = Path("tests/sequence.simple.ppbin")
        original = fixture.read_bytes()
        header = bytearray(original[:48])
        payload = bytearray()
        for control, count, value in struct.iter_unpack("<III", original[48:]):
            payload.extend(struct.pack("<II", control, count))
            payload.extend(value.to_bytes(width // 8, "little"))
        struct.pack_into("<H", header, 12, width)
        struct.pack_into("<Q", header, 32, len(payload))
        (dest / fixture).write_bytes(header + payload)


if __name__ == "__main__":
    main()
