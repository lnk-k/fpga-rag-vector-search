"""Run the StoryCut fixture through Vivado XSim on Windows."""
import argparse
import json
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def write_hex(path, values, bits):
    mask = (1 << bits) - 1
    path.write_text("".join(f"{v & mask:0{bits // 4}x}\n" for v in values), encoding="ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bram", action="store_true", help="exercise the BRAM scan controller")
    parser.add_argument("--uart", action="store_true", help="test the serial link end to end")
    parser.add_argument("--ddr2", action="store_true", help="exercise scan with stalled MIG channels")
    parser.add_argument("--ddr2-proto", action="store_true", help="test DDR2 v2 serial protocol end to end")
    parser.add_argument("--wide", action="store_true", help="test parameterized multi-lane MAC")
    parser.add_argument("--lanes", type=int, default=16, choices=[1, 4, 8, 16],
                        help="MAC lane count for --wide or --ddr2")
    args = parser.parse_args()
    bram = args.bram or args.uart
    bench = "tb_bram_search" if bram else "tb_dot_product"
    rtl = ["dot_product", "stream_top10", "dot_top10"]
    if bram:
        rtl.append("bram_search")
    data = json.loads((ROOT / "sim/storycut_day1.json").read_text(encoding="utf8"))
    rows = data["rows"]
    if args.uart:
        rtl.extend(["uart_phy", "uart_search"])
        bench = "tb_uart_search"
    if args.wide:
        rtl = ["dot_product_wide", "stream_top10", "dot_top10_wide"]
        bench = "tb_dot_wide"
    if args.ddr2:
        rtl = ["dot_product_wide", "stream_top10", "dot_top10_wide", "ddr2/ddr2_scan"]
        bench = "tb_ddr2_scan"
    if args.ddr2_proto:
        rtl = ["uart_phy", "dot_product_wide", "stream_top10", "dot_top10_wide",
               "ddr2/ddr2_scan", "ddr2/ddr2_protocol"]
        bench = "tb_ddr2_protocol"
    with TemporaryDirectory(prefix="dot_product_") as tmp:
        work = Path(tmp)
        if args.uart:
            from uart_fixture import write_transactions
            write_transactions(work / "transactions.txt", data)
        write_hex(work / "query.hex", data["query"], 8)
        write_hex(work / "rows.hex", (v for row in rows for v in row["vector"]), 8)
        write_hex(work / "scores.hex", (row["score"] for row in rows), 32)
        write_hex(work / "top_ids.hex", (item[0] for item in data["top10"]), 32)
        write_hex(work / "top_scores.hex", (item[1] for item in data["top10"]), 32)
        sv_files = [*(ROOT / "rtl" / (name + ".v") for name in rtl),
                    ROOT / "sim" / (bench + ".sv")]
        top = bench
        if args.wide or args.ddr2:
            wrapper = work / "sim_top.sv"
            wrapper.write_text(f"`timescale 1ns/1ps\nmodule sim_top; {bench} #(.LANES({args.lanes})) u(); endmodule\n",
                               encoding="ascii")
            sv_files.append(wrapper)
            top = "sim_top"
        for name, tool_args in [
            ("xvlog", ["--sv", *sv_files]),
            ("xelab", [top, "-s", "dot_sim"]),
            ("xsim", ["dot_sim", "-runall"]),
        ]:
            tool = shutil.which(name + ".bat") or Path("E:/Xilinx/Vivado/2024.2/bin") / (name + ".bat")
            subprocess.run([tool, *tool_args], cwd=work, check=True)
        marker = "PASS: BRAM scan and query reload" if bram else "PASS: StoryCut Top-10 and short query"
        if args.uart:
            marker = "PASS: serial frames and StoryCut Top-10"
        if args.wide:
            marker = f"PASS: wide MAC LANES={args.lanes} StoryCut + edge cases"
        if args.ddr2:
            marker = "PASS: DDR2 scan with backpressure"
        if args.ddr2_proto:
            marker = "PASS: DDR2 v2 protocol StoryCut Top-10 + counters"
        if marker not in (work / "xsim.log").read_text(errors="replace"):
            raise RuntimeError("Simulation ended before all rows passed")


if __name__ == "__main__":
    main()

