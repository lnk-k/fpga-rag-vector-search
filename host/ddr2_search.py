"""Host client and benchmark for the variable-row 512-dim DDR2 FPGA vector search engine (v2 protocol)."""
import argparse
import json
import random
import statistics
import struct
import time
from pathlib import Path

BEGIN_LOAD, WRITE_ROW, WRITE_QUERY, RUN, STATUS, WRITE_BATCH = range(1, 7)
FIXTURE = Path(__file__).resolve().parents[1] / "sim/storycut_day1.json"
DIM = 512
UI_CLK_HZ = 75_000_000
MAX_BATCH_ROWS = 64

# Precomputed 256-entry CRC-8/ATM lookup table for fast 32 KiB batch framing.
_CRC8_TABLE = []
for _b in range(256):
    _c = _b
    for _ in range(8):
        _c = ((_c << 1) ^ (7 if _c & 128 else 0)) & 255
    _CRC8_TABLE.append(_c)


def crc8(data: bytes) -> int:
    crc = 0
    table = _CRC8_TABLE
    for value in data:
        crc = table[crc ^ value]
    return crc


def make_frame(cmd: int, arg: int = 0, payload: bytes = b"") -> bytes:
    if cmd in (WRITE_ROW, WRITE_QUERY):
        if len(payload) != DIM:
            raise ValueError(f"Expected {DIM}-byte payload, got {len(payload)}")
    elif cmd == WRITE_BATCH:
        count = (arg >> 17) & 0x7F
        if count < 1 or count > MAX_BATCH_ROWS or len(payload) != count * DIM:
            raise ValueError(f"Invalid batch count={count} payload={len(payload)}")
    elif payload:
        raise ValueError(f"Command {cmd} takes no payload")
    body = struct.pack("<BI", cmd, arg) + payload
    return b"\xa5" + body + bytes([crc8(body)])


def exchange(port, cmd: int, arg: int = 0, payload: bytes = b"", retries: int = 3) -> bytes:
    packet = make_frame(cmd, arg, payload)
    expected_prefix = b"\x5a" + packet[1:6]
    for _ in range(retries):
        port.reset_input_buffer()
        port.write(packet)
        port.flush()
        header = port.read(7)
        if len(header) == 7 and header[:6] == expected_prefix:
            status = header[6]
            resp_len = 93 if (cmd == RUN and status == 0) else (16 if (cmd == STATUS and status == 0) else 0)
            tail = port.read(resp_len + 1)
            if len(tail) == resp_len + 1 and crc8(header[1:] + tail[:-1]) == tail[-1]:
                if status == 0:
                    return tail[:-1]
                if status != 1:
                    raise RuntimeError(f"Board rejected cmd={cmd} arg={arg}: status={status}")
        time.sleep(0.02)
    raise RuntimeError(f"No valid reply to cmd={cmd} arg={arg} after {retries} attempts")


def parse_run_response(resp: bytes):
    valid_count = resp[0]
    ranks = list(struct.iter_unpack("<Ii", resp[1:81]))[:valid_count]
    scan_cycles, wait_cycles, read_bursts = struct.unpack("<III", resp[81:93])
    return ranks, scan_cycles, wait_cycles, read_bursts


def parse_status_response(resp: bytes):
    target_rows, loaded_rows, flags, last_scan_cycles = struct.unpack("<IIII", resp)
    return {
        "target_rows": target_rows,
        "loaded_rows": loaded_rows,
        "committed": bool(flags & 1),
        "query_loaded": bool(flags & 2),
        "lanes": (flags >> 8) & 0xFF,
        "last_scan_cycles": last_scan_cycles,
    }


def upload_rows(port, row_bytes_list, batch_rows: int = MAX_BATCH_ROWS):
    n = len(row_bytes_list)
    t0 = time.perf_counter()
    exchange(port, BEGIN_LOAD, n)
    idx = 0
    next_report = 10000 if n >= 20000 else 2000
    while idx < n:
        count = min(batch_rows, n - idx)
        if count == 1:
            exchange(port, WRITE_ROW, idx, row_bytes_list[idx])
        else:
            arg = (count << 17) | idx
            payload = b"".join(row_bytes_list[idx:idx + count])
            exchange(port, WRITE_BATCH, arg, payload)
        idx += count
        if n >= 1000 and (idx >= next_report or idx == n):
            dt = time.perf_counter() - t0
            print(f"  uploaded {idx}/{n} rows ({dt:.1f}s, {idx * DIM / dt / 1024:.1f} KB/s)", flush=True)
            next_report += 10000 if n >= 20000 else 2000
    return time.perf_counter() - t0


def run_query(port, query_bytes: bytes):
    t0 = time.perf_counter()
    exchange(port, WRITE_QUERY, 0, query_bytes)
    resp = exchange(port, RUN, 0)
    rtt_s = time.perf_counter() - t0
    ranks, scan_cycles, wait_cycles, read_bursts = parse_run_response(resp)
    return ranks, scan_cycles, wait_cycles, read_bursts, rtt_s


def ref_topk(rows_int8, query_int8, k=10):
    # Fast pure-Python / NumPy integer reference matching hardware tie-break (higher score, smaller row_id).
    try:
        import numpy as np
        scores = rows_int8.astype(np.int32) @ query_int8.astype(np.int32)
        # Lexicographic sort: (-score, row_id)
        order = np.lexsort((np.arange(len(scores), dtype=np.int32), -scores))[:min(k, len(scores))]
        return [(int(i), int(scores[i])) for i in order]
    except ImportError:
        scored = []
        for idx, row in enumerate(rows_int8):
            s = sum(a * b for a, b in zip(row, query_int8))
            scored.append((-s, idx, s))
        scored.sort()
        return [(idx, s) for _, idx, s in scored[:min(k, len(scored))]]


def gen_synthetic_corpus(num_rows: int, num_queries: int, seed: int = 2026):
    try:
        import numpy as np
        rng = np.random.default_rng(seed)
        rows = rng.integers(-64, 65, size=(num_rows, DIM), dtype=np.int8)
        queries = rng.integers(-64, 65, size=(num_queries, DIM), dtype=np.int8)
        # Plant a few near-identical matches so Top-10 has strong positive peaks.
        for q in range(num_queries):
            target = (q * 97 + 13) % num_rows
            rows[target] = queries[q]
        row_bytes = [rows[i].tobytes() for i in range(num_rows)]
        query_bytes = [queries[q].tobytes() for q in range(num_queries)]
        return rows, queries, row_bytes, query_bytes
    except ImportError:
        rng = random.Random(seed)
        rows = [[rng.randint(-64, 64) for _ in range(DIM)] for _ in range(num_rows)]
        queries = [[rng.randint(-64, 64) for _ in range(DIM)] for _ in range(num_queries)]
        for q in range(num_queries):
            target = (q * 97 + 13) % num_rows
            rows[target] = list(queries[q])
        row_bytes = [bytes(v & 255 for v in r) for r in rows]
        query_bytes = [bytes(v & 255 for v in q) for q in queries]
        return rows, queries, row_bytes, query_bytes


def format_metrics(scan_cycles, wait_cycles, read_bursts):
    scan_ms = scan_cycles / UI_CLK_HZ * 1e3
    wait_pct = (wait_cycles / scan_cycles * 100.0) if scan_cycles else 0.0
    bw_mbs = (read_bursts * 16) / (scan_cycles / UI_CLK_HZ) / 1e6 if scan_cycles else 0.0
    return f"scan={scan_cycles} cyc ({scan_ms:.3f} ms), wait={wait_cycles} ({wait_pct:.1f}%), bursts={read_bursts}, eff_bw={bw_mbs:.1f} MB/s"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--baud", type=int, default=1_500_000)
    parser.add_argument("--status", action="store_true", help="query board status only")
    parser.add_argument("--reuse", action="store_true", help="reuse corpus already in DDR2")
    parser.add_argument("--rows", type=int, default=0,
                        help="synthetic benchmark row count (0 = StoryCut 32-row fixture)")
    parser.add_argument("--queries", type=int, default=10,
                        help="number of queries for synthetic benchmark")
    parser.add_argument("--seed", type=int, default=2026)
    args = parser.parse_args()

    import serial
    with serial.Serial(args.port, args.baud, timeout=2, write_timeout=2) as port:
        if args.status:
            st = parse_status_response(exchange(port, STATUS))
            print("STATUS:", st)
            return

        if args.rows == 0:
            data = json.loads(FIXTURE.read_text(encoding="utf8"))
            row_bytes = [bytes(v & 255 for v in row["vector"]) for row in data["rows"]]
            query_bytes = bytes(v & 255 for v in data["query"])
            if not args.reuse:
                up_s = upload_rows(port, row_bytes)
                print(f"Uploaded 32 StoryCut rows in {up_s:.3f} s")
            ranks, cyc, wcyc, bursts, rtt_s = run_query(port, query_bytes)
            print("Top-10:", ranks)
            print(f"Counters: {format_metrics(cyc, wcyc, bursts)}, host_rtt={rtt_s * 1e3:.2f} ms")
            expected = [tuple(pair) for pair in data["top10"]]
            if ranks != expected:
                raise SystemExit(f"Mismatch against StoryCut reference: got {ranks}, exp {expected}")
            print("PASS: board Top-10 (StoryCut 32x512)")
            return

        # Synthetic large-scale benchmark (e.g., 10,000 or 100,000 rows)
        print(f"Generating {args.rows} x {DIM} INT8 corpus and {args.queries} queries (seed={args.seed})...", flush=True)
        rows, queries, row_bytes, query_bytes = gen_synthetic_corpus(args.rows, args.queries, args.seed)
        if not args.reuse:
            up_s = upload_rows(port, row_bytes)
            print(f"Uploaded {args.rows} rows ({args.rows * DIM / 1e6:.2f} MB) in {up_s:.2f} s "
                  f"({args.rows * DIM / up_s / 1024:.1f} KB/s)", flush=True)

        rtts_ms, scans_ms, waits_pct, bws = [], [], [], []
        for q in range(args.queries):
            ranks, cyc, wcyc, bursts, rtt_s = run_query(port, query_bytes[q])
            expected = ref_topk(rows, queries[q], k=10)
            if ranks != expected:
                raise SystemExit(f"Mismatch on query {q}: board={ranks[:3]} exp={expected[:3]}")
            rtts_ms.append(rtt_s * 1e3)
            scans_ms.append(cyc / UI_CLK_HZ * 1e3)
            waits_pct.append(wcyc / cyc * 100.0 if cyc else 0.0)
            bws.append((bursts * 16) / (cyc / UI_CLK_HZ) / 1e6 if cyc else 0.0)
            if q == 0 or (q + 1) % 25 == 0 or q + 1 == args.queries:
                print(f"  query {q + 1}/{args.queries}: PASS | {format_metrics(cyc, wcyc, bursts)} | rtt={rtt_s * 1e3:.2f} ms",
                      flush=True)

        p50_rtt = statistics.median(rtts_ms)
        p95_rtt = sorted(rtts_ms)[int(0.95 * (len(rtts_ms) - 1))]
        p50_scan = statistics.median(scans_ms)
        print(f"PASS: {args.queries}/{args.queries} queries exact match on {args.rows} x {DIM} DDR2 corpus")
        print(f"  Board scan median: {p50_scan:.3f} ms | avg wait: {statistics.mean(waits_pct):.1f}% | "
              f"avg eff BW: {statistics.mean(bws):.1f} MB/s")
        print(f"  Host RTT p50: {p50_rtt:.2f} ms | p95: {p95_rtt:.2f} ms | QPS: {1000.0 / statistics.mean(rtts_ms):.1f}")


if __name__ == "__main__":
    main()
