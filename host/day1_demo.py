"""Generate a small, deterministic reference fixture for the first RTL simulation."""
import json
import math
from pathlib import Path


def quantize(vector):
    norm = math.sqrt(sum(value * value for value in vector))
    return [round(127 * value / norm) for value in vector]


def main():
    # Rotate in two dimensions so the first score is easy to check by hand.
    query = quantize([1, 0] + [0] * 382)
    rows = []
    for row_id in range(32):
        angle = math.tau * row_id / 32
        vector = quantize([math.cos(angle), math.sin(angle)] + [0] * 382)
        score = sum(a * b for a, b in zip(query, vector))
        rows.append(dict(row_id=row_id, vector=vector, score=score))

    ranked = sorted(rows, key=lambda row: (-row["score"], row["row_id"]))
    top10 = [(row["row_id"], row["score"]) for row in ranked[:10]]
    output = Path(__file__).resolve().parents[1] / "sim" / "day1_fixture.json"
    output.parent.mkdir(exist_ok=True)
    output.write_text(json.dumps(dict(query=query, rows=rows, top10=top10)), encoding="utf-8")
    print("Top-10 (row_id, score):", top10)
    print("Saved:", output)


if __name__ == "__main__":
    main()
