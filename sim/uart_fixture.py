"""Generate byte-level UART transactions using the actual PC protocol encoder."""
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "host"))
from uart_search import BEGIN, QUERY, ROW, RUN, crc8, fixture_commands, request


def write_transactions(path, data):
    transactions = []

    def add(cmd, block=0, payload=bytes(64), status=0, corrupt=False):
        packet = request(cmd, block, payload)
        if corrupt:
            packet = packet[:-1] + bytes([packet[-1] ^ 1])
        body = packet[1:4] + bytes([status])
        if cmd == RUN and status == 0:
            body += b"".join(struct.pack("<Bi", *pair) for pair in data["top10"])
        reply = b"\x5a" + body + bytes([crc8(body)])
        transactions.append(f"{len(reply)} {reply.hex(' ')} {packet.hex(' ')}")

    add(RUN, status=3)
    add(BEGIN)
    add(ROW, block=256, status=2)
    add(ROW, block=1, status=2)
    add(ROW, status=1, corrupt=True)
    add(ROW, block=1, status=2)
    for cmd, block, payload in fixture_commands(data):
        add(cmd, block, payload)
    add(QUERY, 0)
    add(RUN, status=3)
    for cmd, block, payload in fixture_commands(data, reuse=True):
        add(cmd, block, payload)
    path.write_text("\n".join([str(len(transactions)), *transactions]), encoding="ascii")
