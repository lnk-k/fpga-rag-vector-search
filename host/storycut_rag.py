"""FPGA-accelerated StoryCut semantic retriever and FP32/FAISS/INT16/INT8 evaluation harness.

Connects StoryCut (lnk-k/video-agent-lab, BAAI/bge-small-zh-v1.5, 512-dim) directly to
the Nexys A7-100T DDR2 vector search engine via host/ddr2_search.py (v2 protocol).
"""
import argparse
import json
import os
import statistics
import time
import urllib.request
from pathlib import Path

import numpy as np

from ddr2_search import UI_CLK_HZ, format_metrics, ref_topk, run_query, upload_rows

ROOT = Path(__file__).resolve().parents[1]
STORYCUT_DIR = ROOT / "bench/video-agent-lab-4296d1e7b40d4f368c6f2a8a345f74e0c7972846"
DEFAULT_CORPUS = STORYCUT_DIR / "evals/multisource_v1/corpus.json"
DEFAULT_DATASET = STORYCUT_DIR / "evals/multisource_v1/dataset.json"
MODEL_CACHE = ROOT / "bench/models"

MODEL = "BAAI/bge-small-zh-v1.5"
REVISION = "7999e1d3359715c523056ef9478215996d62a620"
INSTRUCTION = "为这个句子生成表示以用于检索相关文章："


def l2_normalize(vectors: np.ndarray) -> np.ndarray:
    norms = np.linalg.norm(vectors, axis=-1, keepdims=True)
    if not np.all(np.isfinite(vectors)) or np.any(norms == 0):
        raise ValueError("Non-finite or zero-norm vector detected")
    return vectors / norms


def quantize_int8(vectors: np.ndarray) -> np.ndarray:
    normed = l2_normalize(vectors.astype(np.float64))
    return np.clip(np.rint(normed * 127.0), -127, 127).astype(np.int8)


def quantize_int16(vectors: np.ndarray) -> np.ndarray:
    normed = l2_normalize(vectors.astype(np.float64))
    return np.clip(np.rint(normed * 32767.0), -32767, 32767).astype(np.int16)


class StoryCutEncoder:
    """Matches video_agent/semantic.py preprocessing (OpenCC t2s + BGE query instruction)."""

    def __init__(self, cache_dir: Path = MODEL_CACHE):
        from huggingface_hub import snapshot_download
        from opencc import OpenCC
        from sentence_transformers import SentenceTransformer
        import torch

        torch.set_num_threads(4)
        self.t2s = OpenCC("t2s")
        cache_dir.mkdir(parents=True, exist_ok=True)
        model_path = snapshot_download(
            MODEL, revision=REVISION, cache_dir=cache_dir,
            allow_patterns=["*.json", "*.txt", "*.safetensors"],
        )
        self.model = SentenceTransformer(model_path, device="cpu", trust_remote_code=False)
        self.model.max_seq_length = 512

    def encode_docs(self, texts: list[str]) -> np.ndarray:
        normed_texts = [self.t2s.convert(t) for t in texts]
        return self.model.encode(
            normed_texts, normalize_embeddings=True, batch_size=16,
            show_progress_bar=False, convert_to_numpy=True,
        ).astype(np.float32)

    def encode_queries(self, queries: list[str]) -> np.ndarray:
        normed_queries = [INSTRUCTION + self.t2s.convert(q) for q in queries]
        return self.model.encode(
            normed_queries, normalize_embeddings=True, batch_size=16,
            show_progress_bar=False, convert_to_numpy=True,
        ).astype(np.float32)


class FpgaSemanticRetriever:
    """Drop-in FPGA semantic retriever matching StoryCut's semantic_search_rows contract."""

    def __init__(self, port, rows: list[dict], doc_vectors_fp32: np.ndarray, upload: bool = True):
        self.port = port
        self.rows = rows
        self.doc_fp32 = l2_normalize(doc_vectors_fp32).astype(np.float32)
        self.doc_int8 = quantize_int8(self.doc_fp32)
        if upload:
            row_bytes = [self.doc_int8[i].tobytes() for i in range(len(rows))]
            self.upload_s = upload_rows(port, row_bytes)
        else:
            self.upload_s = 0.0

    def search_vector(self, query_fp32: np.ndarray, limit: int = 10):
        q_int8 = quantize_int8(query_fp32)
        ranks, scan_cyc, wait_cyc, bursts, rtt_s = run_query(self.port, q_int8.tobytes())
        results = []
        for row_id, int_score in ranks[:limit]:
            row = self.rows[row_id]
            item = dict(row)
            item["row_id"] = row_id
            item["fpga_int8_score"] = int_score
            item["approx_cosine"] = int_score / (127.0 * 127.0)
            item["preview_url"] = f'/videos/{row["video_id"]}/source#t={row["start_ms"]/1000},{row["end_ms"]/1000}'
            results.append(item)
        return {
            "results": results,
            "raw_ranks": ranks,
            "scan_cycles": scan_cyc,
            "wait_cycles": wait_cyc,
            "read_bursts": bursts,
            "host_rtt_s": rtt_s,
            "q_int8": q_int8,
        }


def load_corpus(path: Path) -> list[dict]:
    data = json.loads(path.read_text(encoding="utf8"))
    return data["rows"] if isinstance(data, dict) and "rows" in data else data


def fp32_topk(doc_fp32: np.ndarray, q_fp32: np.ndarray, k: int = 10):
    scores = doc_fp32 @ q_fp32
    order = np.lexsort((np.arange(len(scores), dtype=np.int32), -scores))[:min(k, len(scores))]
    return [(int(i), float(scores[i])) for i in order]


def int16_topk(doc_int16: np.ndarray, q_int16: np.ndarray, k: int = 10):
    scores = doc_int16.astype(np.int64) @ q_int16.astype(np.int64)
    order = np.lexsort((np.arange(len(scores), dtype=np.int32), -scores))[:min(k, len(scores))]
    return [(int(i), int(scores[i])) for i in order]


def faiss_topk(index, q_fp32: np.ndarray, k: int = 10):
    dists, indices = index.search(q_fp32.reshape(1, -1).astype(np.float32), k)
    return [(int(i), float(s)) for i, s in zip(indices[0], dists[0]) if i >= 0]


def rag_metrics(ranked_chunk_ids: list[str], relevant_ids: set[str]):
    r1 = 1.0 if ranked_chunk_ids[:1] and ranked_chunk_ids[0] in relevant_ids else 0.0
    r5 = 1.0 if any(cid in relevant_ids for cid in ranked_chunk_ids[:5]) else 0.0
    r10 = 1.0 if any(cid in relevant_ids for cid in ranked_chunk_ids[:10]) else 0.0
    mrr = 0.0
    for idx, cid in enumerate(ranked_chunk_ids[:10], start=1):
        if cid in relevant_ids:
            mrr = 1.0 / idx
            break
    return r1, r5, r10, mrr


def run_eval(args):
    import faiss
    import serial

    rows = load_corpus(Path(args.corpus))
    dataset = json.loads(Path(args.dataset).read_text(encoding="utf8"))
    queries = dataset["queries"]

    print(f"Loading {MODEL} (rev {REVISION[:8]}) and encoding {len(rows)} chunks + {len(queries)} queries...", flush=True)
    encoder = StoryCutEncoder()
    t0 = time.perf_counter()
    doc_fp32 = encoder.encode_docs([r["text"] for r in rows])
    q_fp32_all = encoder.encode_queries([q["query"] for q in queries])
    enc_s = time.perf_counter() - t0
    print(f"Encoded in {enc_s:.2f} s | doc shape={doc_fp32.shape} | query shape={q_fp32_all.shape}", flush=True)

    doc_int16 = quantize_int16(doc_fp32)
    faiss_index = faiss.IndexFlatIP(doc_fp32.shape[1])
    faiss_index.add(doc_fp32)

    with serial.Serial(args.port, args.baud, timeout=2, write_timeout=2) as port:
        retriever = FpgaSemanticRetriever(port, rows, doc_fp32, upload=not args.reuse)
        if not args.reuse:
            print(f"Uploaded {len(rows)} StoryCut chunks to FPGA DDR2 in {retriever.upload_s:.3f} s", flush=True)

        exact_hw_matches = 0
        q_recall10_int8 = []
        q_recall10_int16 = []
        m_fp32, m_int16, m_fpga = [], [], []
        fpga_scans_ms, fpga_rtts_ms, faiss_ms = [], [], []

        for qi, qobj in enumerate(queries):
            q_fp32 = q_fp32_all[qi]
            q_int16 = quantize_int16(q_fp32)

            # CPU FP32 + FAISS
            t_f0 = time.perf_counter()
            f_res = faiss_topk(faiss_index, q_fp32, k=10)
            faiss_ms.append((time.perf_counter() - t_f0) * 1e3)
            np_res = fp32_topk(doc_fp32, q_fp32, k=10)
            i16_res = int16_topk(doc_int16, q_int16, k=10)

            # Real FPGA query
            hw = retriever.search_vector(q_fp32, limit=10)
            sw_int8 = ref_topk(retriever.doc_int8, hw["q_int8"], k=10)
            if hw["raw_ranks"] == sw_int8:
                exact_hw_matches += 1
            else:
                raise RuntimeError(f"FPGA vs SW INT8 mismatch on {qobj['id']}: hw={hw['raw_ranks'][:3]} sw={sw_int8[:3]}")

            fpga_scans_ms.append(hw["scan_cycles"] / UI_CLK_HZ * 1e3)
            fpga_rtts_ms.append(hw["host_rtt_s"] * 1e3)

            fp32_ids = {i for i, _ in np_res}
            int8_ids = {i for i, _ in hw["raw_ranks"]}
            int16_ids = {i for i, _ in i16_res}
            q_recall10_int8.append(len(fp32_ids & int8_ids) / 10.0)
            q_recall10_int16.append(len(fp32_ids & int16_ids) / 10.0)

            if qobj.get("answerable") and qobj.get("relevant_ids"):
                rel = set(qobj["relevant_ids"])
                m_fp32.append(rag_metrics([rows[i]["id"] for i, _ in np_res], rel))
                m_int16.append(rag_metrics([rows[i]["id"] for i, _ in i16_res], rel))
                m_fpga.append(rag_metrics([r["id"] for r in hw["results"]], rel))

        def avg_m(ms):
            return tuple(statistics.mean(x[k] for x in ms) for k in range(4))

        fp32_avg = avg_m(m_fp32)
        i16_avg = avg_m(m_int16)
        fpga_avg = avg_m(m_fpga)

        print("\n=== StoryCut multisource_v1 Real RAG Evaluation (41 chunks, 34 queries, 28 answerable) ===")
        print(f"FPGA vs Software INT8 exact Top-10 match : {exact_hw_matches}/{len(queries)}")
        print(f"Quantization Recall@10 vs FP32           : INT8(FPGA)={statistics.mean(q_recall10_int8):.4f} | INT16(SW)={statistics.mean(q_recall10_int16):.4f}")
        print(f"Labeled RAG (R@1 / R@5 / R@10 / MRR@10)  :")
        print(f"  FP32  (FAISS/NumPy) : {fp32_avg[0]:.4f} / {fp32_avg[1]:.4f} / {fp32_avg[2]:.4f} / {fp32_avg[3]:.4f}")
        print(f"  INT16 (Software)    : {i16_avg[0]:.4f} / {i16_avg[1]:.4f} / {i16_avg[2]:.4f} / {i16_avg[3]:.4f}")
        print(f"  INT8  (FPGA HW)     : {fpga_avg[0]:.4f} / {fpga_avg[1]:.4f} / {fpga_avg[2]:.4f} / {fpga_avg[3]:.4f}")
        print(f"41-row latency                           : FPGA scan p50={statistics.median(fpga_scans_ms):.4f} ms | "
              f"FPGA host RTT p50={statistics.median(fpga_rtts_ms):.2f} ms | FAISS CPU p50={statistics.median(faiss_ms):.4f} ms")

        # Show one concrete traceable RAG retrieval example
        demo_q = args.query or queries[1]["query"]  # "后发优势"
        t_q0 = time.perf_counter()
        dq_vec = encoder.encode_queries([demo_q])[0]
        enc_q_ms = (time.perf_counter() - t_q0) * 1e3
        demo_hw = retriever.search_vector(dq_vec, limit=3)
        print(f"\n=== End-to-End Traceable RAG Demo: 「{demo_q}」 ===")
        print(f"Query encode: {enc_q_ms:.2f} ms | FPGA: {format_metrics(demo_hw['scan_cycles'], demo_hw['wait_cycles'], demo_hw['read_bursts'])} | RTT: {demo_hw['host_rtt_s']*1e3:.2f} ms")
        for rank, item in enumerate(demo_hw["results"], start=1):
            print(f"  [{rank}] {item['id']} | {item['original_name']} ({item['start_ms']/1000:.1f}s-{item['end_ms']/1000:.1f}s) "
                  f"| int8={item['fpga_int8_score']} (cos~{item['approx_cosine']:.3f})")
            print(f"      {item['text'][:110]}{'...' if len(item['text']) > 110 else ''}")

        if args.faiss_bench > 0:
            rng = np.random.default_rng(2026)
            bench_vecs = l2_normalize(rng.standard_normal((args.faiss_bench, 512)).astype(np.float32))
            bench_q = l2_normalize(rng.standard_normal((100, 512)).astype(np.float32))
            idx_bench = faiss.IndexFlatIP(512)
            idx_bench.add(bench_vecs)
            # Warmup
            for i in range(10):
                idx_bench.search(bench_q[i:i+1], 10)
            for threads in (1, 4):
                faiss.omp_set_num_threads(threads)
                times = []
                for i in range(100):
                    t_s = time.perf_counter()
                    idx_bench.search(bench_q[i:i+1], 10)
                    times.append((time.perf_counter() - t_s) * 1e3)
                p50 = statistics.median(times)
                p95 = sorted(times)[94]
                print(f"FAISS IndexFlatIP ({args.faiss_bench}x512, {threads}T): p50={p50:.3f} ms, p95={p95:.3f} ms, QPS={1000.0/statistics.mean(times):.1f}")


def synthesize_answer(question: str, items: list[dict]) -> tuple[str, str]:
    """Generate a citation-grounded RAG answer (OpenAI-compatible LLM if configured, else offline extractive)."""
    context_lines = []
    for idx, it in enumerate(items, start=1):
        span = f"{it['start_ms']/1000:.1f}s-{it['end_ms']/1000:.1f}s"
        context_lines.append(f"[{idx}] ({it['id']} | {it['original_name']} {span}): {it['text']}")
    context = "\n".join(context_lines)

    api_key = os.environ.get("OPENAI_API_KEY", "").strip()
    if api_key:
        base_url = os.environ.get("OPENAI_BASE_URL", "https://api.openai.com/v1").rstrip("/")
        model_name = os.environ.get("OPENAI_MODEL", "gpt-4o-mini")
        body = json.dumps({
            "model": model_name,
            "temperature": 0.2,
            "messages": [
                {"role": "system", "content": "你是视频内容问答助手。请严格根据给定视频字幕片段用中文回答问题，并在关键句后标注引用编号如 [1]、[2]。不要编造片段未提及的内容。"},
                {"role": "user", "content": f"问题：{question}\n\n检索到的相关视频片段：\n{context}"},
            ],
        }).encode("utf8")
        req = urllib.request.Request(
            f"{base_url}/chat/completions",
            data=body,
            headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                data = json.loads(resp.read().decode("utf8"))
                return data["choices"][0]["message"]["content"].strip(), f"LLM ({model_name})"
        except Exception as exc:
            return f"[LLM 调用失败: {exc}，回退离线抽取回答]\n" + synthesize_extractive(question, items), "extractive-fallback"

    return synthesize_extractive(question, items), "offline-extractive"


def synthesize_extractive(question: str, items: list[dict]) -> str:
    lines = [f"针对「{question}」，基于 FPGA 检索命中的高相关视频片段归纳如下："]
    for idx, it in enumerate(items, start=1):
        span = f"{it['start_ms']/1000:.1f}s-{it['end_ms']/1000:.1f}s"
        snippet = it["text"].strip().replace("\n", " ")
        if len(snippet) > 95:
            snippet = snippet[:95] + "..."
        lines.append(f"- [{idx}] {snippet}（来源：{it['original_name']} {span}，{it['id']}）")
    return "\n".join(lines)


def answer_one_question(encoder: StoryCutEncoder, retriever: FpgaSemanticRetriever, question: str, top_k: int = 3):
    t_e0 = time.perf_counter()
    q_vec = encoder.encode_queries([question])[0]
    enc_ms = (time.perf_counter() - t_e0) * 1e3

    hw = retriever.search_vector(q_vec, limit=top_k)
    t_g0 = time.perf_counter()
    answer, mode = synthesize_answer(question, hw["results"])
    gen_ms = (time.perf_counter() - t_g0) * 1e3

    total_ms = enc_ms + hw["host_rtt_s"] * 1e3 + gen_ms
    print(f"\n=== End-to-End Traceable RAG: 「{question}」 ===")
    print(f"Encode: {enc_ms:.2f} ms | FPGA: {format_metrics(hw['scan_cycles'], hw['wait_cycles'], hw['read_bursts'])} "
          f"| RTT: {hw['host_rtt_s']*1e3:.2f} ms | Gen({mode}): {gen_ms:.2f} ms | Total: {total_ms:.2f} ms")
    for rank, item in enumerate(hw["results"], start=1):
        print(f"  [{rank}] {item['id']} | {item['original_name']} ({item['start_ms']/1000:.1f}s-{item['end_ms']/1000:.1f}s) "
              f"| int8={item['fpga_int8_score']} (cos~{item['approx_cosine']:.3f}) | {item['preview_url']}")
    print("\n" + answer)


def run_interactive_or_ask(args):
    import serial

    rows = load_corpus(Path(args.corpus))
    encoder = StoryCutEncoder()
    doc_fp32 = encoder.encode_docs([r["text"] for r in rows])

    with serial.Serial(args.port, args.baud, timeout=2, write_timeout=2) as port:
        retriever = FpgaSemanticRetriever(port, rows, doc_fp32, upload=not args.reuse)
        if not args.reuse:
            print(f"Uploaded {len(rows)} StoryCut chunks to FPGA DDR2 in {retriever.upload_s:.3f} s", flush=True)
        if args.ask:
            answer_one_question(encoder, retriever, args.ask, top_k=3)
            return
        print("StoryCut FPGA RAG 交互模式已就绪（输入中文问题回车检索，输入 q 退出）：", flush=True)
        while True:
            try:
                q = input("\n问题> ").strip()
            except EOFError:
                break
            if not q or q.lower() in ("q", "quit", "exit"):
                break
            answer_one_question(encoder, retriever, q, top_k=3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--baud", type=int, default=1_500_000)
    parser.add_argument("--corpus", default=str(DEFAULT_CORPUS))
    parser.add_argument("--dataset", default=str(DEFAULT_DATASET))
    parser.add_argument("--reuse", action="store_true", help="reuse corpus already uploaded to DDR2")
    parser.add_argument("--query", default="", help="custom Chinese query during --eval")
    parser.add_argument("--ask", default="", help="run a single end-to-end grounded RAG question and exit")
    parser.add_argument("--interactive", action="store_true", help="interactive grounded RAG CLI on FPGA")
    parser.add_argument("--faiss-bench", type=int, default=10000,
                        help="also benchmark FAISS IndexFlatIP at N x 512 for CPU vs FPGA comparison")
    args = parser.parse_args()
    if args.ask or args.interactive:
        run_interactive_or_ask(args)
    else:
        run_eval(args)


if __name__ == "__main__":
    main()
