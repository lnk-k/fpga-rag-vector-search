"""Load the StoryCut fixture over a 115200 8N1 serial connection."""
import argparse
import json
import struct
import time
from pathlib import Path

BEGIN, ROW, QUERY, RUN = range(1, 5)
FIXTURE = Path(__file__).resolve().parents[1] / "sim/storycut_day1.json"


def crc8(data):
    crc = 0
    for value in data:
        crc ^= value
        for _ in range(8):
            crc = ((crc << 1) ^ (7 if crc & 128 else 0)) & 255
    return crc


def request(cmd, block=0, payload=bytes(64)):
    if len(payload) != 64:
        raise ValueError("Expected 64 payload bytes")
    body = struct.pack("<BH", cmd, block) + payload
    return b"\xa5" + body + bytes([crc8(body)])


def exchange(port, cmd, block=0, payload=bytes(64)):
    packet = request(cmd, block, payload)
    for attempt in range(3):
        port.reset_input_buffer()
        port.write(packet)
        port.flush()
        header = port.read(5)
        if len(header) == 5 and header[:4] == b"\x5a" + packet[1:4]:
            status = header[4]
            size = 50 if cmd == RUN and status == 0 else 0
            tail = port.read(size + 1)
            if len(tail) == size + 1 and crc8(header[1:] + tail[:-1]) == tail[-1]:
                if status == 0:
                    return tail[:-1]
                if status != 1:
                    raise RuntimeError(f"Board rejected command {cmd}, block {block}: status {status}")
        time.sleep(0.05)
    raise RuntimeError(f"No valid reply to command {cmd}, block {block} after three attempts")


def fixture_commands(data, reuse=False):
    if not reuse:
        yield BEGIN, 0, bytes(64)
        rows = bytes(v & 255 for row in data["rows"] for v in row["vector"])
        for offset in range(0, len(rows), 64):
            yield ROW, offset // 64, rows[offset:offset + 64]
    query = bytes(v & 255 for v in data["query"])
    for offset in range(0, len(query), 64):
        yield QUERY, offset // 64, query[offset:offset + 64]
    yield RUN, 0, bytes(64)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--reuse", action="store_true", help="use the previously loaded StoryCut corpus")
    args = parser.parse_args()
    import serial
    data = json.loads(FIXTURE.read_text())
    with serial.Serial(args.port, 115200, timeout=1, write_timeout=2) as port:
        for cmd, block, payload in fixture_commands(data, args.reuse):
            result = exchange(port, cmd, block, payload)
    ranks = list(struct.iter_unpack("<Bi", result))
    print("Top-10:", ranks)
    if ranks != [tuple(pair) for pair in data["top10"]]:
        raise SystemExit("Mismatch against StoryCut reference")
    print("PASS: board Top-10")


if __name__ == "__main__":
    main()
