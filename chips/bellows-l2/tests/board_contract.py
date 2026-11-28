"""Verify the independently bound NETSYS17 package without board access."""

import argparse
import hashlib
import json
import struct
from pathlib import Path

from matched_workload import corpus, publish, sha256
from oracle import frozen, role, sequence

ROOT = Path(__file__).resolve().parents[1]
REFERENCE = "platform-inputs/netsys17/host-board-reference.json"
CONFIG = "tests/platform_config.json"
GOLDEN = "tests/black_box_oracle.json"
GOLDEN_SHA256 = "8b39a0045892b2e7bf3c12fd9180148893f610ed8e9615d538a0e97e077bf143"
ORACLE = "tests/oracle.py"
BOARD = "fpga/board_hil.json"
PS = "tests/business-test.ps1"
CS = "tests/Workload.cs"
MAGIC = "0x42454c4c4f574c32"
DMA_OWNERSHIP = ("SoftReg-only PCIe BAR0 MMIO workload at offset 0x800000 via IOCTL 0xB0B28004; "
                 "no host DMA buffers allocated or used.")
PROTOCOL = "softreg-readback/v1"
RUNS = 3
CAPTURE_BYTES = 4 * 1024**2
WINDOW_POLLS = 8
JOB_POLLS = 10000

# JSON and binary pins from the settled attempt 12 input snapshot.
RETAINED = {
    "compress_overlap": (
        "9181b23f001df62f255710f31a7bb26c3681f597c7d0b7346fc593a7dff3ea85",
        "029606f5428ed445a84ecb109c77504366d881552503f95dcf6bb9c04e1561ad"),
    "decode_external": (
        "ddcc38a089c2ee925e5a474882fb2c79b304f25b14acefa57dc5dfae091f6991",
        "9178cd394e85b2287a96bf9746f2d52ed6b2fa2452b3f0b8032bf0a8213af2b8"),
    "roundtrip_distinct": (
        "15ac984ebd35aee38b25198f6e51bb5c204d5fc8271561e8c95bc9227f8a1300",
        "5dfbabeedf318bf33c0927c43d7630f51b82f351740301354fa3d7fc51f0132e"),
    "structured_4096": (
        "d7e97a409bc4e05218bd728bb70d4d2e8541bd578db012d86286a166f58e6495",
        "1e788225ec124796980cab8a46d04314f0d9e8961f16dbce7f11a4b3effeb0a3"),
}
PARENT = {
    "project": "bellows_l1_v3_0",
    "board_config_sha256": "07d6e99c841148611c95860cdc95ac46ee2756dc4d2984adf17d85cca968a7fd",
    "board_hil_receipt_sha256": "0eda7a434fdd5ed103fa07a2700eedd747da8978af9cd37bc08aa97e758cee44",
    "compressed_input_sha256_by_id": {
        "empty": "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d",
        "literal": "2ce0dbc89a459dd34c323460904f890407553a25fd733e869a3f69de64dd8902",
        "overlap": "01efe4b4ea7f8acf9fec518ccddf9c154ec586a5ce06f515dea7dd3ed2892353",
        "malformed_prefix": "3cbb25c77d2c42ca688744d34493930df38da51a2d112adcf2007bb9ec9f3d13",
        "reuse": "e5d0ffaab8e0081ab6abd563b9faf539fe39fad16732d301038f7e204a69899a",
        "compressible_256": "84c3b1ef180b4982808ba9614f8e51855284195f7fa02005000ce8e42254fcf6",
        "entropy_4096": "50ae960dd8afe9db8d65fb1222a679b826d39eaad130263e48a4500840a1d47c",
        "compressible_65536": "24be18102c18dadffa7adc07938a01299557ada66cf6183ecabc928f89c7cba5",
    },
}
COVERAGE = {
    "compress_overlap": "standalone greedy overlap compression",
    "decode_external": "independent raw block decode with overlap and final literals",
    "roundtrip_distinct": "internal encoder-to-decoder roundtrip of distinct bytes",
    "structured_4096": "shared matched-baseline 4096-byte compression",
    "compress_empty": "zero-length compressor frame, not decoder input 00",
    "singleton_roundtrip": "nonzero singleton and internal literal-only decode",
    "entropy_fallback_4096": "incompressible encoder emits the complete literal block",
    "binary_collisions_4096": "equal key, different words, newest replacement and false-match rejection",
    "overlap_history_wrap": "offsets 1/2/4, history wrap, and post-wrap offset 65535",
    "decode_truncated_prefix": "truncated offset after a valid match; full and partial prefix beats only",
    "telemetry_8192_roundtrip": "first resident job after truncation; NDJSON roundtrip without reset",
    "source_8192_roundtrip": "consecutive generated C roundtrip without reset",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def binding(path):
    return {"path": path, "sha256": sha256((ROOT / path).read_bytes())}


def intended_vectors():
    cases = frozen(ROOT / GOLDEN)
    for name in ("compress_overlap", "decode_external", "roundtrip_distinct"):
        yield name, GOLDEN, cases[name]
    name, raw, expected = next(block for block in corpus() if block[0] == "structured_4096")
    yield name, ORACLE, (0, raw, len(expected), expected, 0)
    yield "compress_empty", GOLDEN, cases["compress_empty"]
    yield "singleton_roundtrip", ORACLE, (2, b"\xd7", 1, b"\xd7", 0)

    entropy = hashlib.shake_256(b"Bellows-L2 entropy fallback v1").digest(4096)
    literal = sequence(entropy)
    yield "entropy_fallback_4096", ORACLE, (0, entropy, len(literal), literal, 0)

    # Both words hash to 0x92. Starts 4 and 8 reject the old word;
    # start 12 must match start 8, not the evicted start 0.
    a, b = bytes.fromhex("80010203"), bytes.fromhex("8c008083")
    binary = a + b + a + a + b"".join(struct.pack("<HBBI", i, 0x80, 0xff, 0x01000300)
                                      for i in range(510))
    capacity = len(sequence(binary))
    encoded, code = role(0, binary, capacity)
    require(len(encoded) < capacity and encoded.startswith(sequence(binary[:12], 4, 4)),
            "Binary collision witness does not expose the expected distance-four first match")
    yield "binary_collisions_4096", ORACLE, (0, binary, capacity, encoded, code)

    mark = b"abcDEF0123xyZA"
    prefix = mark.ljust(64, b"A") + b"BC" * 33 + b"WXYZ" * 16353 + b"WX"
    # At output position 65545, offset 65535 reads original byte 10, not the wrapped head.
    wrapped = (sequence(mark, 1, 64 - len(mark)) + sequence(b"BC", 2, 64)
               + sequence(b"WXYZ", 4, 65410) + sequence(b"!", 65535, 40) + sequence(b"TAIL!"))
    expected = prefix + b"!" + prefix[10:50] + b"TAIL!"
    yield "overlap_history_wrap", ORACLE, (1, wrapped, len(expected) + 17, expected, 0)

    head = b"BELL\x00\x80\xfe\xff"
    truncated = sequence(head, 4, 60) + b"\x30END\x04"
    prefix = head + head[-4:] * 15 + b"END"
    yield "decode_truncated_prefix", ORACLE, (1, truncated, 128, prefix, 0x21)

    telemetry = b"".join(json.dumps({
        "tick_us": 1234567890 + i * 1000, "sensor": f"lane-{i % 8:02d}", "temperature_mC": -41000 + i * 23,
        "voltage_uV": 1000423 + i * 73, "quality": "warn" if i % 13 == 0 else "ok", "sequence": i,
    }, separators=(",", ":")).encode("ascii").ljust(127) + b"\n" for i in range(64))
    source = b"".join((b"static unsigned lane_%02d(unsigned x) { return x * %du + %du; }"
                       % (i, i + 1, i % 5)).ljust(127) + b"\n" for i in range(64))
    for domain, raw in (("telemetry", telemetry), ("source", source)):
        require(len(raw) == 8192, f"{domain}: expected 8192-byte roundtrip input")
        yield f"{domain}_8192_roundtrip", ORACLE, (2, raw, len(raw), raw, 0)


def envelope(mode, data, capacity, expected, code):
    return {"inputs": {"mode": mode, "input_hex": data.hex(), "output_capacity": capacity,
                       "expected_output_length": len(expected), "expected_completion": code,
                       "expected_output_sha256": sha256(expected)}}


def transport_budget(rows, staged_bytes, business_timeout_s):
    beats = RUNS * sum(row["ddr_window_beats"] for row in rows)
    output_hex_bytes = 2 * RUNS * sum(row["expected_bytes"] for row in rows)
    comparisons = RUNS * len(rows)
    json_overhead = 4096 * (comparisons + 1)
    # Grouped records contain 128 hex characters per beat and all status samples.
    nominal_bytes = (128 + 2) * beats + output_hex_bytes + json_overhead
    max_bytes = (128 + WINDOW_POLLS + 1) * beats + output_hex_bytes + JOB_POLLS * comparisons + json_overhead
    # Slowest retained structured_4096 span was 31.341 ms over 80 window beats, including the job.
    retained_ns_per_beat = 391763
    estimate_s = 2 * beats * retained_ns_per_beat / 1e9
    require(staged_bytes <= CAPTURE_BYTES and max(2 * nominal_bytes, max_bytes) < CAPTURE_BYTES,
            "Expanded workload exceeds managed 4 MiB capture budget with headroom")
    require(estimate_s < business_timeout_s, "Expanded workload exceeds managed business deadline with headroom")
    return {"ddr_window_beats": beats, "max_window_polls_per_beat": WINDOW_POLLS, "max_job_polls": JOB_POLLS,
            "timing_source": "run-0002/attempt-0013 structured_4096 transaction spans",
            "retained_host_ns_per_beat": retained_ns_per_beat, "headroom_factor": 2,
            "estimated_mmio_s_with_headroom": estimate_s, "business_timeout_s": business_timeout_s,
            "trace_bytes_with_headroom": 2 * nominal_bytes, "trace_bytes_at_poll_limits": max_bytes,
            "capture_limit_bytes": CAPTURE_BYTES}


def contract():
    from vulcan_agent.board_campaign import workload_payload, workload_vectors

    reference = json.loads((ROOT / REFERENCE).read_bytes())
    cfg = json.loads((ROOT / CONFIG).read_bytes())
    require(cfg == reference["platform_config_template"], "Product config differs from the NETSYS17 template")
    for path in ("prior_campaign", "prior_campaign_result"):
        require(binding(cfg[path])["sha256"] == cfg[f"{path}_sha256"], f"{path} binding differs")
    require(binding(cfg["prior_image"])["sha256"] == reference["prior_image_sha256"], "Prior image hash differs")
    entry = reference["collector_entrypoint"]
    require((ROOT / entry["path"]).read_text() == entry["exact_python_source"], "Collector must be the Runtime adapter")

    hil = json.loads((ROOT / BOARD).read_bytes())
    require(hil.keys() == {"expected_magic_hex", "runs", "native_collector", "experiment_plan"},
            "Board config contains an unsupported field")
    require(hil["expected_magic_hex"] == MAGIC and hil["runs"] == RUNS, "Wrong Bellows identity or repeat count")
    require(hil["native_collector"] == {
        "argv": ["python3", "tests/collector.py", "--config", CONFIG],
        "managed_board_owner": True, "timeout_s": 4800, "configuration": binding(CONFIG),
        "dma_ownership": DMA_OWNERSHIP, "api_sources": [binding(REFERENCE)],
        "workload_sources": {"business_script": binding(PS), "companion": binding(CS)},
    }, "Wrong Runtime collector or stale workload/API binding")

    plan = hil["experiment_plan"]
    require(plan.keys() == {"protocol", "workload_protocol", "vectors"}
            and plan["protocol"] == "reviewed-native-v1" and plan["workload_protocol"] == PROTOCOL,
            "Wrong native workload protocol")
    require(binding(GOLDEN)["sha256"] == GOLDEN_SHA256, "Frozen oracle publication changed")
    required = list(intended_vectors())
    published = json.loads((ROOT / GOLDEN).read_bytes())["cases"]
    ids = [row["id"] for row in plan["vectors"]]
    require(ids == list(COVERAGE) and len(ids) == len(set(ids)) == 12, "Wrong board vector IDs or order")
    require(len(required) == len(ids), "Incomplete independent board oracle")
    rows, expected_staged = [], []
    for vector, (name, source, values) in zip(plan["vectors"], required, strict=True):
        prefix = f"tests/board_vectors/{name}"
        inp, gold = f"{prefix}.json", f"{prefix}.bin"
        require(vector == {"id": name, "input": binding(inp), "expected": binding(gold),
                           "oracle_source": binding(source), "comparison": {"format": "bytes"}},
                f"{name}: stale or incorrect vector binding")
        if name in RETAINED:
            require((vector["input"]["sha256"], vector["expected"]["sha256"]) == RETAINED[name],
                    f"{name}: retained attempt 12 vector files changed")
        mode, raw, cap, expected, code = values
        expected_input = {"inputs": published[name]["inputs"]} if source == GOLDEN else envelope(*values)
        actual_input = json.loads((ROOT / inp).read_bytes())
        require(json.dumps(actual_input, sort_keys=True) == json.dumps(expected_input, sort_keys=True),
                f"{name}: staged input differs from {source}")
        require(mode in (0, 1, 2) and len(raw) <= 65536 and (mode == 0 or raw)
                and 0 < len(expected) <= cap <= 0x20000 - 64, f"{name}: invalid resident extents")
        require(code == (0x21 if name == "decode_truncated_prefix" else 0)
                and (ROOT / gold).read_bytes() == expected
                and role(mode, raw, cap) == (expected, code), f"{name}: exact oracle output differs")
        expected_staged.append({"id": name, **actual_input})
        rows.append({"id": name, "mode": mode, "input_bytes": len(raw), "input_sha256": sha256(raw),
                     "expected_bytes": len(expected), "expected_sha256": sha256(expected),
                     "output_capacity": cap, "completion_code": code, "coverage": COVERAGE[name],
                     "input": vector["input"], "expected": vector["expected"], "oracle_source": vector["oracle_source"],
                     "ddr_window_beats": (len(raw) + 63) // 64 + 2 * ((cap + 63) // 64 + 1)})
    require(len({row["input_sha256"] for row in rows}) == len(rows), "Repeated decoded input payload")
    stress = [row["id"] for row in rows if row["input_bytes"] >= 1024 or row["expected_bytes"] >= 512]
    parent_payloads = PARENT["compressed_input_sha256_by_id"]
    novel = [row["id"] for row in rows if row["id"] not in RETAINED and row["id"] not in parent_payloads
             and row["input_sha256"] not in parent_payloads.values()]
    require(len(stress) >= 2 and len(novel) >= 6, "Insufficient physical stress or generation-novel coverage")
    staged = workload_payload(hil, PROTOCOL, workload_vectors(ROOT, hil, PROTOCOL))
    # Match the bytes written by Runtime's atomic_json, including the final newline.
    def wire(value):
        return (json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode("utf-8")

    staged_bytes = wire(staged)
    require(staged_bytes == wire({"schema": 1, "workload_protocol": PROTOCOL,
                                  "runs": [{"vectors": expected_staged}] * RUNS}),
            "Runtime staging does not preserve the admitted inputs, order and repeats")
    return {"schema": "bellows-l2-board-contract/v1", "offline_only": True, "hardware_access": False,
            "board_config": binding(BOARD), "collector": hil["native_collector"], "runs": RUNS,
            "staged_envelope_sha256": sha256(staged_bytes), "staged_envelope_bytes": len(staged_bytes),
            "vectors": rows, "planned_comparisons": len(rows) * RUNS, "stress_vector_ids": stress,
            "generation_novel_vector_ids": novel, "parent_comparison": PARENT,
            "transport_budget": transport_budget(rows, len(staged_bytes), cfg["business_timeout_seconds"])}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    if args.report.resolve().name == "board_contract.json":
        parser.error("--report must not replace the retained board_contract.json")
    publish(args.report, contract())
