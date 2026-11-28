#!/usr/bin/env python3
"""Independent BELLOWS-K1 verification entry point."""

import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
# The managed interpreter runs with Python's safe-path mode.
sys.path.insert(0, str(ROOT / "tests"))
CORE = "rtl/bellows_k1_stream.sv"
HOST_REFERENCE = "platform-inputs/netsys17/host-board-reference.json"
PARENT_BOARD = "knowledge/assets/07d6e99c841148611c95860cdc95ac46ee2756dc4d2984adf17d85cca968a7fd.txt"
BOARD_MAGIC = "0x42454c4c4f574b31"
BOARD_PROTOCOL = "softreg-readback/v1"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def uint(obj, key, bits):
    value = obj[key]
    require(type(value) is int and 0 <= value < 1 << bits, f"{key} is not u{bits}")
    return value


def oracle_input(inputs):
    require(set(inputs) == {"mode", "n", "cap", *(f"d{i}" for i in range(8))}, "oracle input keys")
    data = b"".join(uint(inputs, f"d{i}", 32).to_bytes(4, "little") for i in range(8))
    n = uint(inputs, "n", 8)
    require(1 <= n <= len(data), "oracle input length")
    return uint(inputs, "mode", 2), uint(inputs, "cap", 8), data[:n]


def frozen(path):
    obj = read(path)
    require(obj["schema"] == "vulcan-black-box-vectors/v1" and obj["cases"], "invalid frozen oracle")
    for case_id, case in obj["cases"].items():
        require(re.fullmatch(r"[a-z0-9_]+", case_id), f"invalid case ID: {case_id}")
        oracle_input(case["inputs"])
    return obj["cases"]


class Mismatch(ValueError):
    def __init__(self, case, field, actual, expected):
        self.case, self.field = case, field
        super().__init__(f"{case}: {field}: actual {actual!r}, expected {expected!r}")


def compare_core(cases, observed):
    require(set(observed) == set(cases), "transcript and oracle case IDs differ")
    for case_id, case in cases.items():
        expected = case["expected"]
        row = observed[case_id]
        data = bytes.fromhex(row["output_hex"])
        exp_data = b"".join(uint(expected, f"q{i}", 32).to_bytes(4, "little") for i in range(11))
        size = uint(expected, "produced", 8)
        require(size <= len(exp_data) and not any(exp_data[size:]), "invalid oracle padding")
        for field in ("status", "consumed", "produced"):
            want = uint(expected, field, 8)
            if row[field] != want:
                raise Mismatch(case_id, field, row[field], want)
        if data != exp_data[:size]:
            raise Mismatch(case_id, "output_bytes", data.hex(), exp_data[:size].hex())
        require(row["frame_end_offsets"] == ([size] if size else []), f"{case_id}: incorrect frame boundaries")
        require(row["cycles"] > 0 and row["result_stalls"] >= 3, f"{case_id}: result was not stalled")
        require(not size or row["output_stalls"] >= 3, f"{case_id}: output was not stalled")


def simulation(stage, top, sources, plusargs, timeout, softshell=False):
    for name in sources:
        target = stage / name
        if not target.exists():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, target)
    cmd = [
        sys.executable, "-m", "vulcan_agent.vulcan_kit.simulation", "--project", str(stage),
        "--target", "bedrock-longspeak-arria10", "--top", top, "--jobs", "16",
        "--timeout-s", str(timeout),
    ]
    if softshell:
        cmd += ["--define", "USE_ECC_DDR", "--vendor-lib", "altera_mf.v"]
    for name in sources:
        cmd += ["--input", name]
    for arg in plusargs:
        cmd += ["--plusarg", arg]
    cp = subprocess.run(cmd, cwd=stage, text=True, capture_output=True, timeout=timeout + 5)
    if not cp.stdout.strip():
        raise ValueError(f"{top} runner returned {cp.returncode}: {cp.stderr}")
    receipt = json.loads(cp.stdout)
    if cp.returncode or receipt["status"] != "passed":
        logs = []
        for phase in receipt["phases"].values():
            for key in ("stdout", "stderr"):
                with Path(phase[key]).open("rb") as stream:
                    stream.seek(max(0, os.fstat(stream.fileno()).st_size - 12000))
                    logs.append(stream.read().decode(errors="replace"))
        raise ValueError(f"{top} simulation failed:\n" + "\n".join(logs))
    for name in sources:
        if (ROOT / name).is_file():
            require(sha(ROOT / name) == receipt["input_sha256"][name], f"{name} changed during simulation")
    phases = receipt["phases"]
    identity = {key: receipt[key] for key in ("schema", "tool", "input_sha256", "target_profile")}
    identity["commands"] = {name: phase["argv"] for name, phase in phases.items()}
    return identity, Path(phases["run"]["stdout"]).read_text(), Path(receipt["workspace"])


def simulation_budget(admitted):
    remaining = float(os.environ.get("VULCAN_PATROL_CHECK_TIMEOUT_S", admitted))
    if "VULCAN_EXECUTION_DEADLINE" in os.environ:
        remaining = min(remaining, float(os.environ["VULCAN_EXECUTION_DEADLINE"]) - time.time())
    return max(1, min(admitted, int(remaining)) - 12)


def behavior(args):
    golden_sha = sha(args.golden)
    cases = frozen(args.golden)
    with tempfile.TemporaryDirectory(prefix="bellows-k1-core-", dir="/tmp") as directory:
        stage = Path(directory)
        rows = [str(len(cases))]
        for key, case in cases.items():
            mode, cap, data = oracle_input(case["inputs"])
            rows.append(f"{key} {mode} {len(data)} {cap} {int.from_bytes(data, 'little'):064x}")
        (stage / "core.txt").write_text("\n".join(rows) + "\n", encoding="ascii")
        sim, log, _ = simulation(stage, "k1_tb", (CORE, "tests/k1_tb.sv", "core.txt"),
                                 ("+cases=core.txt",), simulation_budget(120))
    actual = {}
    row = None
    done = False
    for line in log.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "CASE":
            _, case_id = fields
            require(row is None and not done and case_id not in actual, f"unexpected CASE: {line}")
            row = {"output_hex": "", "frame_end_offsets": []}
        elif fields[0] == "BEAT":
            _, last, data = fields
            require(row is not None and last in ("0", "1") and 0 < len(bytes.fromhex(data)) <= 64,
                    f"unexpected BEAT: {line}")
            row["output_hex"] += data
            if last == "1":
                row["frame_end_offsets"].append(len(row["output_hex"]) // 2)
        elif fields[0] == "RESULT":
            require(row is not None and len(fields) == 7, f"unexpected RESULT: {line}")
            row.update(zip(("status", "consumed", "produced", "cycles", "output_stalls", "result_stalls"),
                           map(int, fields[1:]), strict=True))
            actual[case_id] = row
            row = None
        elif fields[0] == "CORE_DONE":
            require(not done and row is None and fields[1:] == [str(len(cases))], "incorrect CORE_DONE")
            done = True
    require(done, "truncated simulation transcript")
    compare_core(cases, actual)
    require(sha(args.golden) == golden_sha, "frozen oracle changed during simulation")
    return {"golden_sha256": golden_sha, "cases": actual, "simulation": sim}


def negative_control(args):
    cases, report = frozen(args.golden), read(args.observed)
    require(report["check"] == "behavior" and report["status"] == "passed" and
            report["golden_sha256"] == sha(args.golden), "wrong or stale positive transcript")
    actual = report["cases"]
    compare_core(cases, actual)
    case = next(key for key, row in actual.items() if row["produced"])
    rejected = {}
    for field in ("output_bytes", "status"):
        mutant = copy.deepcopy(actual)
        if field == "output_bytes":
            buf = bytearray.fromhex(mutant[case]["output_hex"])
            buf[0] ^= 1
            mutant[case]["output_hex"] = buf.hex()
        else:
            mutant[case][field] ^= 1
        try:
            compare_core(cases, mutant)
        except Mismatch as error:
            require((error.case, error.field) == (case, field), f"wrong mutation diagnosis: {error}")
            rejected[field] = str(error)
        else:
            raise ValueError(f"{field} mutation was accepted")
    return {"observed_sha256": sha(args.observed), "positive_cases": len(cases), "rejected": rejected}


def sim_cases(ref):
    doc = read(ROOT / "tests/kv_cases.json")
    require(doc["schema"] == "bellows-k1-softshell-cases/v1", "invalid SoftShell fixture schema")
    case_ids = set()
    for fixture in doc["cases"]:
        case_id, transport = fixture["id"], fixture["transport"]
        require(re.fullmatch(r"[a-z0-9_]+", case_id) and case_id not in case_ids and
                transport in ("resident", "dma"), "invalid SoftShell fixture id or transport")
        case_ids.add(case_id)
        if "faults" in fixture:
            steps = ref.error_steps(fixture["faults"], fixture["prefix_bytes"])
        else:
            mode, size = fixture["mode"], fixture["bytes"]
            if fixture["pattern"] == "split":
                data = ref.boundary_source() + ref.tensor("sparse", size - 1024, mode)
            else:
                data = ref.tensor(fixture["pattern"], size, min(mode, 1), case_id)
            steps = ref.pair(mode, data) if mode != 3 else [ref.step(mode, data, size)]
        yield case_id, transport, steps


def compare_shell(case_id, row, expected, readback):
    for field, value in (("status", expected.status), ("consumed", expected.consumed),
                         ("produced", len(expected.data))):
        if row[field] != value:
            raise Mismatch(case_id, field, row[field], value)
    for field in ("output_hex", "ddr_hex"):
        observed = bytes.fromhex(row[field])
        if len(observed) != len(readback):
            raise Mismatch(case_id, field + " length", len(observed), len(readback))
        if observed != readback:
            offset = next(i for i, pair in enumerate(zip(observed, readback)) if pair[0] != pair[1])
            raise Mismatch(case_id, f"{field} at byte {offset}", observed[offset:offset+16].hex(),
                           readback[offset:offset+16].hex())
    require(row["job_cycles"] > 0, f"{case_id}: missing cycle telemetry")
    if expected.status == 2:
        require(not any(row[key] for key in ("core_cycles", "ddr_beats", "pcie_beats",
                                             "read_bursts", "write_bursts", "pcie_reads", "pcie_writes")),
                f"{case_id}: rejected descriptor touched the datapath")
    else:
        require(row["core_cycles"] > 0 and row["ddr_beats"] > 0, f"{case_id}: missing datapath activity")


def softshell(args):
    import k1_reference as ref

    golden_sha = sha(args.golden)
    golden = frozen(args.golden)
    groups = list(sim_cases(ref))
    for case_id, case in golden.items():
        mode, cap, data = oracle_input(case["inputs"])
        groups.append(("golden__" + case_id, "resident", [ref.step(mode, data, cap)]))
    fields = ("status", "consumed", "produced", "core_cycles", "job_cycles", "ddr_beats", "pcie_beats",
              "read_bursts", "write_bursts", "pcie_reads", "pcie_writes")
    coverage_fields = ("read_stalls", "write_stalls", "read_valid_gaps", "multi_reads", "multi_writes",
                       "pcie_reads", "pcie_writes", "delayed_done", "coincident_done", "4k_boundaries",
                       "drained_returns")
    jobs = {}
    payload = bytearray()
    meta = []
    for case_id, mode, steps in groups:
        _, expected = ref.score_steps({"steps": steps})
        for i, (spec, (data, result, readback)) in enumerate(zip(steps, expected, strict=True)):
            job_id = f"{case_id}__{i}"
            chained = spec.get("from_previous", False)
            if not chained:
                payload.extend(data)
            meta.append(f"{job_id} {int(mode == 'dma')} {spec['mode']} {len(data)} "
                        f"{spec['capacity']} {spec['readback']} {int(chained)}")
            jobs[job_id] = (mode, spec, data, result, readback)
    with tempfile.TemporaryDirectory(prefix="bellows-k1-shell-", dir="/tmp") as directory:
        stage = Path(directory)
        (stage / "shell.txt").write_text(f"{len(meta)}\n" + "\n".join(meta) + "\n", encoding="ascii")
        (stage / "shell.bin").write_bytes(payload)
        manifest_path = "rtl/longspeak_sources.json"
        manifest = read(ROOT / manifest_path)
        design = manifest["sources"]
        require(manifest["schema"] == "vulcan-longspeak-sources/v1" and
                design == [CORE, "rtl/bellows_k1_ddr.sv", "rtl/vulcan_role.sv", "rtl/vulcan_role.sdc"],
                "unexpected LongsPeak source binding")
        sim, log, scratch = simulation(
            stage, "softshell_tb",
            ("fpga/longspeak/Types/ShellTypes.sv", *design[:-1], "fpga/longspeak/longspeak_dma_cdc.sv",
             "fpga/longspeak/SoftShell.sv", "tests/softshell_tb.sv", "shell.txt", "shell.bin"),
            ("+cases=shell.txt", "+payload=shell.bin"), simulation_budget(480), softshell=True,
        )
        raw = (scratch / "shell-readbacks.bin").read_bytes()
    observed = {}
    coverage = None
    reset_witnesses = []
    order = iter(jobs)
    offset = 0
    for line in log.splitlines():
        if line.startswith("JOB "):
            _, job_id, *values = line.split()
            require(coverage is None and job_id == next(order, None), f"out of order or unexpected job: {job_id}")
            row = dict(zip(fields, map(int, values), strict=True))
            transport, spec, data, expected, readback = jobs[job_id]
            length = len(readback)
            row.update(transport=transport, mode=spec["mode"], capacity=spec["capacity"],
                       input=spec,
                       input_sha256=hashlib.sha256(data).hexdigest(),
                       source="prior_device_output" if spec.get("from_previous") else "host_fixture",
                       output_hex=raw[offset:offset+length].hex(),
                       ddr_hex=raw[offset+length:offset+2*length].hex())
            offset += 2 * length
            compare_shell(job_id, row, expected, readback)
            if transport == "dma":
                require(row["pcie_reads"] > 0 and row["pcie_beats"] > 0 and
                        (row["pcie_writes"] > 0) == bool(expected.data), f"{job_id}: wrong native DMA traffic")
            if len(data) >= 1024 and spec["mode"] != 3 and expected.consumed:
                require(row["read_bursts"] > 0, f"{job_id}: missing multibeat DDR reads")
            if len(expected.data) >= 512:
                require(row["write_bursts"] > 0, f"{job_id}: missing multibeat DDR writes")
            observed[job_id] = row
        elif line.startswith("DMA_RESET "):
            require(coverage is None and len(observed) == len(jobs), "PCIe reset evidence outside recovery sequence")
            reset_witnesses.append(line.removeprefix("DMA_RESET "))
        elif line.startswith("SHELL_DONE "):
            _, count, *values = line.split()
            require(coverage is None and int(count) == len(jobs), "invalid SHELL_DONE row")
            coverage = dict(zip(coverage_fields, map(int, values), strict=True))
    require(coverage and all(x > 0 for x in coverage.values()) and len(observed) == len(jobs) and offset == len(raw),
            "incomplete SoftShell transcript or coverage")
    require([row.partition(" ")[0] for row in reset_witnesses] ==
            ["retired", "queued", "asserted", "released", "recovered"], "missing or out-of-order PCIe reset evidence")
    for case_id, case in golden.items():
        row = observed[f"golden__{case_id}__0"]
        expected = case["expected"]
        for field in ("status", "consumed", "produced"):
            if row[field] != expected[field]:
                raise Mismatch(case_id, field, row[field], expected[field])
        exact = b"".join(uint(expected, f"q{i}", 32).to_bytes(4, "little") for i in range(11))
        require(bytes.fromhex(row["output_hex"])[:row["produced"]] == exact[:expected["produced"]],
                f"{case_id}: staged result differs from the frozen bytes")
    require(sha(args.golden) == golden_sha, "frozen oracle changed during simulation")
    return {"golden_sha256": golden_sha, "fixtures_sha256": sha(ROOT / "tests/kv_cases.json"),
            "reference_sha256": sha(ROOT / "tests/k1_reference.py"), "cases": observed, "simulation": sim,
            "pcie_reset_witnesses": reset_witnesses,
            "coverage": {**coverage, "softreg_window": True, "busy_command_rejection": True,
                         "dma_completion_abort_recovery": True, "outer_guards": True}}


def matched_cpu(args):
    import k1_reference as ref

    report = read(args.observed)
    require(report["check"] == "softshell" and report["status"] == "passed" and
            report["fixtures_sha256"] == sha(ROOT / "tests/kv_cases.json") and
            report["reference_sha256"] == sha(ROOT / "tests/k1_reference.py"), "stale SoftShell trace")
    matched = {}
    groups = list(sim_cases(ref))
    for key, row in report["cases"].items():
        if key.startswith("golden__") and key.endswith("__0"):
            groups.append((key[:-3], "resident", [row["input"]]))
    for case_id, transport, steps in groups:
        previous = None
        for i, spec in enumerate(steps):
            job_id = f"{case_id}__{i}"
            row = report["cases"][job_id]
            data = ref.step_source(spec, previous)
            require(row["input"] == spec and row["transport"] == transport and row["mode"] == spec["mode"] and
                    row["capacity"] == spec["capacity"] and
                    row["input_sha256"] == hashlib.sha256(data).hexdigest(), f"{job_id}: different CPU input")
            samples = []
            for _ in range(3):
                begin = time.perf_counter_ns()
                previous = ref.codec(spec["mode"], data, spec["capacity"])
                samples.append(time.perf_counter_ns() - begin)
            readback = previous.data + bytes([ref.GUARD]) * (spec["readback"] - len(previous.data))
            compare_shell(job_id, row, previous, readback)
            host_ns = sorted(samples)[1]
            role_ns = row["job_cycles"] * 10
            core_ns = row["core_cycles"] * 10
            matched[job_id] = {
                "input_sha256": row["input_sha256"], "input_bytes": len(data), "output_bytes": len(previous.data),
                "encoded_or_decoded_frames": previous.frames, "raw_frames": previous.raw_frames,
                "transport": transport, "mode": spec["mode"], "status": previous.status,
                "cpu_elapsed_ns_samples": samples, "role_at_100mhz_ns": role_ns, "core_at_100mhz_ns": core_ns,
                "cpu_median_ns_per_role_100mhz_ns": host_ns / role_ns,
                "cpu_median_ns_per_core_100mhz_ns": host_ns / core_ns if core_ns else None,
            }
    require(set(report["cases"]) == set(matched), "CPU replay did not cover the complete SoftShell transcript")
    return {"observed_sha256": sha(args.observed), "cases": matched,
            "scope": "Cycle-derived role/core time at 100 MHz, not measured silicon or a simulator-wall-time speedup"}


def pin(name):
    return {"path": name, "sha256": sha(ROOT / name)}


def bound(entry, name):
    path = ROOT / name
    require(path.is_file() and path.resolve() == path and entry == pin(name), f"bad file binding: {name}")
    return path


def canonical_json(obj):
    return json.dumps(obj, separators=(",", ":"), sort_keys=True).encode("utf-8")


def board_contract(args):
    import k1_reference as ref
    from vulcan_agent import board_campaign

    require(args.manifest.resolve() == ROOT / "fpga/board_hil.json", "use the admitted board manifest path")
    manifest = read(args.manifest)
    require(set(manifest) == {"expected_magic_hex", "runs", "native_collector", "experiment_plan"} and
            manifest["expected_magic_hex"] == BOARD_MAGIC and manifest["runs"] == 3, "invalid board identity or runs")
    native = manifest["native_collector"]
    require(set(native) == {"argv", "managed_board_owner", "timeout_s", "configuration", "dma_ownership",
                            "api_sources", "workload_sources"} and native["managed_board_owner"] is True and
            native["timeout_s"] == 4800 and native["argv"] ==
            ["python3", "tests/collector.py", "--config", "tests/platform_config.json"], "invalid managed launch ABI")
    require(len(native["api_sources"]) == 1, "expected the pinned NETSYS17 source")
    api = read(bound(native["api_sources"][0], HOST_REFERENCE))
    require(api["schema"] == "netsys17-softreg-board-hil-reference/v2" and
            (ROOT / "tests/collector.py").read_text() == api["collector_entrypoint"]["exact_python_source"],
            "collector is not the documented Runtime entry point")
    contract = api["board_hil_json_contract"]["required_top_level_fields"]
    require(native["dma_ownership"] == contract["native_collector"]["dma_ownership"], "wrong DMA ownership scope")
    sources = native["workload_sources"]
    require(set(sources) == {"business_script", "companion"}, "unexpected managed workload source set")
    bound(sources["business_script"], "tests/business-test.ps1")
    bound(sources["companion"], "tests/Workload.cs")
    config = read(bound(native["configuration"], "tests/platform_config.json"))
    require(config == api["platform_config_template"], "NETSYS17 config differs from the injected host template")
    for path in ("prior_campaign", "prior_campaign_result", "prior_image"):
        expected_sha = config[path + "_sha256"] if path != "prior_image" else api["prior_image_sha256"]
        bound({"path": config[path], "sha256": expected_sha}, config[path])

    plan = manifest["experiment_plan"]
    require(set(plan) == {"protocol", "workload_protocol", "vectors"} and plan["protocol"] == "reviewed-native-v1" and
            plan["workload_protocol"] == BOARD_PROTOCOL and len(plan["vectors"]) == 16,
            "wrong board experiment protocol or coverage")
    cases = {}
    for row in plan["vectors"]:
        case_id = row["id"]
        require(re.fullmatch(r"k1_[a-z0-9_]+", case_id) and case_id not in cases and
                set(row) == {"id", "input", "expected", "oracle_source", "comparison"} and
                row["comparison"] == {"format": "bytes"}, f"bad board vector declaration: {case_id}")
        source = read(bound(row["input"], f"tests/board_vectors/{case_id}.json"))
        require(set(source) == {"inputs"}, f"{case_id}: unexpected vector envelope")
        raw = bound(row["expected"], f"tests/board_vectors/{case_id}.bin").read_bytes()
        bound(row["oracle_source"], "tests/k1_reference.py")
        cases[case_id] = (source["inputs"], raw, row)
    captured = {key: (bytes.fromhex(cases[key][0]["steps"][0]["source_hex"]), cases[key][0]["provenance"]["token_ids"])
                for key in ref.CAPTURES}
    expected_cases = ref.board_cases(captured)
    require(list(cases) == list(expected_cases), "board vector set or order differs from the frozen workload design")

    parent = read(bound({"path": PARENT_BOARD, "sha256": Path(PARENT_BOARD).stem}, PARENT_BOARD))
    parent_rows = parent["experiment_plan"]["vectors"]
    parent_ids = {row["id"] for row in parent_rows}
    parent_inputs = {row["input"]["sha256"] for row in parent_rows}
    novel_ids = {key for key, (_, _, row) in cases.items()
                 if key not in parent_ids and row["input"]["sha256"] not in parent_inputs}
    require(len(novel_ids) >= (len(cases) + 1) // 2, "insufficient K1 novelty against the accepted L1 parent")

    unique_inputs = set()
    coverage = {}
    for key, (inputs, actual, vector) in cases.items():
        require(canonical_json(inputs) == canonical_json(expected_cases[key]),
                f"{key}: staged input object differs from the CPU fixture")
        independent, rows = ref.score_steps(inputs)
        require(actual == independent, f"{key}: expected binary differs from the independent CPU oracle")
        step_sha256 = hashlib.sha256(canonical_json(inputs["steps"])).hexdigest()
        require(step_sha256 not in unique_inputs, f"{key}: duplicate operational inputs")
        unique_inputs.add(step_sha256)
        inputs_bytes = sum(len(data) for data, _, _ in rows)
        output_bytes = sum(len(result.data) for _, result, _ in rows)
        require(inputs_bytes >= 1024 or output_bytes >= 512, f"{key}: vector does not meet the admitted stress scale")
        for i, (spec, (data, result, _)) in enumerate(zip(inputs["steps"], rows, strict=True)):
            if spec.get("from_previous"):
                require(spec["mode"] == 2 and result.status == 0 and result.data == rows[i-1][0],
                        f"{key}: chained round-trip does not invert exact input bytes")
        if key.endswith("_entropy"):
            result = rows[0][1]
            require(result.frames > 1 and result.frames == result.raw_frames, f"{key}: no sustained raw bypass")
        if key.endswith(("_sparse", "_shared")):
            result = rows[0][1]
            require(result.frames > result.raw_frames, f"{key}: no independently compressed frames")
        coverage[key] = {"steps": len(rows), "statuses": [result.status for _, result, _ in rows],
                         "input_bytes": inputs_bytes, "committed_output_bytes": output_bytes,
                         "expected_binary_bytes": len(actual), "generation_novel": key in novel_ids,
                         "input_sha256": vector["input"]["sha256"],
                         "expected_sha256": vector["expected"]["sha256"]}
    for key in ("magic_version", "header_fields", "planes"):
        statuses = coverage[f"k1_reject_{key}"]["statuses"]
        require(statuses == [1] * (len(statuses) - 1) + [0], f"missing atomic rejection/recovery: {key}")
    require(coverage["k1_reject_capacity"]["statuses"] == [3, 0, 3, 0], "missing capacity rejection/recovery")

    protocol = board_campaign.workload_protocol(manifest)
    vectors = board_campaign.workload_vectors(ROOT, manifest, protocol)
    staged = canonical_json(board_campaign.workload_payload(manifest, protocol, vectors))
    expected_run = {"vectors": [{"id": key, "inputs": inputs} for key, (inputs, _, _) in cases.items()]}
    require(staged == canonical_json({"schema": 1, "workload_protocol": BOARD_PROTOCOL, "runs": [expected_run] * 3}),
            "Runtime staging changed the exact admitted input objects")
    # Runtime's separate preflash gate uses host workflow state, which is not staged here.
    return {"manifest_sha256": sha(args.manifest), "generation_novel_vectors": len(novel_ids), "runs": 3,
            "staged_input_canonical_sha256": hashlib.sha256(staged).hexdigest(),
            "stress_scale_vector_count": len(coverage), "vectors": coverage,
            "scope": "Offline workload/expected parity only; no flash, physical DMA, App1 restoration, or retirement"}


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    subs = parser.add_subparsers(dest="check", required=True)
    for name, func, flags in (
        ("behavior", behavior, ("golden",)),
        ("softshell", softshell, ("golden",)),
        ("negative-control", negative_control, ("golden", "observed")),
        ("matched-cpu", matched_cpu, ("observed",)),
        ("board-contract", board_contract, ("manifest",)),
    ):
        cmd = subs.add_parser(name, allow_abbrev=False)
        cmd.set_defaults(func=func)
        for flag in (*flags, "report"):
            cmd.add_argument("--" + flag, required=True, type=Path)
    args = parser.parse_args()
    start = time.monotonic()
    report = {"schema": "bellows-k1-verification/v1", "check": args.check, "physical_execution": False}
    try:
        report.update(args.func(args))
        report["status"] = "passed"
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        report.update(status="failed", error=str(error))
        print(str(error), file=sys.stderr)
    report["wall_seconds"] = time.monotonic() - start
    args.report.parent.mkdir(parents=True, exist_ok=True)
    with args.report.open("x", encoding="utf-8") as stream:
        json.dump(report, stream, indent=2, sort_keys=True)
        stream.write("\n")
    return int(report["status"] != "passed")


if __name__ == "__main__":
    raise SystemExit(main())
