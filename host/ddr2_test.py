"""Read the autonomous DDR2 test counters over USB-UART."""
import argparse
import struct
import time

import serial


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True)
    args = parser.parse_args()
    deadline = time.monotonic() + 15
    last = "no status frame"
    with serial.Serial(args.port, 115200, timeout=0.5, write_timeout=1) as port:
        while time.monotonic() < deadline:
            port.reset_input_buffer()
            port.write(b"?")
            frame = port.read(16)
            if len(frame) == 16 and frame[:2] == b"D2":
                state, calibrated, bursts, errors, cycles = struct.unpack("<BBIII", frame[2:])
                last = f"state={state} calibrated={calibrated} bursts={bursts} errors={errors} cycles={cycles}"
                if state == 3:
                    print(last)
                    if calibrated != 1 or bursts != 4194304 or errors or not cycles:
                        raise SystemExit("FAIL: unexpected final counters")
                    byte_count = bursts * 16
                    seconds = cycles / 75_000_000
                    print(f"PASS: {byte_count} bytes, {seconds * 1000:.3f} ms, {byte_count / seconds / 1e6:.2f} MB/s")
                    return
            time.sleep(0.10)
    raise SystemExit(f"Timeout: {last}")


if __name__ == "__main__":
    main()
