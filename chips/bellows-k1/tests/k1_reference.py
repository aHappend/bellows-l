"""Executable CPU reference for the admitted BK1F v1 wire and readback formats."""

from dataclasses import dataclass
import hashlib
from itertools import groupby
import json
import struct


HEADER = struct.Struct("<4sBBHHH")
RECORD = struct.Struct("<BIII")
GUARD = 0xA5
WINDOW = 32768
PYTHIA_MODEL = "EleutherAI/pythia-14m"
PYTHIA_REVISION = "cf967c0a9a04383db6f7b1108d86b2962634b4ac"
PYTHIA_DIGESTS = {
    "config.json": "f97f966a66c444890ed461fff2a51eefb15d74303df05b948124719f199b0b17",
    "tokenizer.json": "870f4e2baa6b683221fa52004d5d6f40ab8c9d31961617304b78c910c2c3caf2",
    "model.safetensors": "116a02532db461f91386a5b20f942ff2c8d4de7341e21b55caafc3d7b25f49a1",
}
CAPTURE_METHOD = "GPT-NeoX layer 0 embedding, FP32 input LayerNorm and trained QKV; RoPE on K; round to target dtype"
CAPTURES = {
    "k1_pythia_bf16_k_4k": (0, "K", "bf16", 64),
    "k1_pythia_bf16_v_8k": (1, "V", "bf16", 128),
    "k1_pythia_fp16_k_4k": (2, "K", "fp16", 64),
    "k1_pythia_fp16_v_8k": (3, "V", "fp16", 128),
}


class BadFrame(ValueError):
    pass


@dataclass(frozen=True)
class Result:
    status: int
    consumed: int
    data: bytes
    frames: int
    raw_frames: int


def le_words(data):
    return [word for (word,) in struct.iter_unpack("<H", data)]


def pack_words(words):
    return struct.pack(f"<{len(words)}H", *words)


def fields(fp16):
    return (5, 10) if fp16 else (8, 7)


def encode_frame(source, fp16):
    e, m = fields(fp16)
    emask = (1 << e) - 1
    words = le_words(source)
    payload = bytearray()
    for pos in range(0, len(words), 16):
        group = words[pos:pos + 16]
        base = (group[0] >> m) & emask
        payload.append(base)
        # Rearrange each lane as sign, delta, mantissa in plane order.
        lane_bits = [
            (word >> 15) | ((((word >> m) - base) & emask) << 1) |
            ((word & ((1 << m) - 1)) << (1 + e))
            for word in group
        ]
        planes = [sum(((bits >> p) & 1) << i for i, bits in enumerate(lane_bits)) for p in range(16)]
        for literal, run in groupby(planes, bool):
            masks = list(run)
            payload.append((0x80 if literal else 0) | (len(masks) - 1))
            if literal:
                payload.extend(pack_words(masks))
    bypass = len(payload) >= len(source)
    if bypass:
        payload = source
    flags = int(fp16) | (2 if bypass else 0)
    return HEADER.pack(b"BK1F", 1, flags, len(words), len(payload), 0) + payload, int(bypass)


def decode_frame(source, offset):
    if len(source) - offset < HEADER.size:
        raise BadFrame("truncated header")
    magic, version, flags, count, size, reserved = HEADER.unpack_from(source, offset)
    start = offset + HEADER.size
    end = start + size
    if (magic != b"BK1F" or version != 1 or flags & ~3 or reserved or
            not 1 <= count <= 512 or end > len(source)):
        raise BadFrame("invalid header fields")
    if flags & 2:
        if size != 2 * count:
            raise BadFrame("incorrect raw length")
        return source[start:end], end, 1
    exponent, mantissa = fields(flags & 1)
    emask = (1 << exponent) - 1
    cursor = start
    words = []
    for pos in range(0, count, 16):
        lanes = min(16, count - pos)
        if cursor == end or source[cursor] > emask:
            raise BadFrame("invalid exponent base")
        base = source[cursor]
        cursor += 1
        masks = []
        prior = None
        while len(masks) < 16:
            if cursor == end:
                raise BadFrame("truncated run tag")
            tag = source[cursor]
            cursor += 1
            literal = bool(tag & 0x80)
            width = (tag & 15) + 1
            if tag & 0x70 or len(masks) + width > 16 or prior == literal:
                raise BadFrame("bad or nonmaximal run")
            prior = literal
            if literal:
                stop = cursor + 2 * width
                if stop > end:
                    raise BadFrame("truncated masks")
                run = le_words(source[cursor:stop])
                for plane, mask in enumerate(run, len(masks)):
                    if not 0 < mask < 1 << lanes or (1 <= plane <= exponent and mask & 1):
                        raise BadFrame("illegal active lanes or base delta")
                masks.extend(run)
                cursor = stop
            else:
                masks.extend([0] * width)
        for lane in range(lanes):
            sign = (masks[0] >> lane) & 1
            delta = sum(((mask >> lane) & 1) << bit for bit, mask in enumerate(masks[1:1 + exponent]))
            fraction = sum(((mask >> lane) & 1) << bit for bit, mask in enumerate(masks[1 + exponent:]))
            words.append((sign << 15) | (((base + delta) & emask) << mantissa) | fraction)
    if cursor != end:
        raise BadFrame("unclaimed payload bytes")
    return pack_words(words), end, 0


def codec(mode, source, capacity):
    if mode not in (0, 1, 2) or not source or not capacity or (mode != 2 and len(source) % 2):
        return Result(2, 0, b"", 0, 0)
    offset = frames = raw = 0
    output = bytearray()
    status = 0
    while offset < len(source):
        try:
            if mode == 2:
                data, end, bypass = decode_frame(source, offset)
            else:
                end = min(offset + 1024, len(source))
                data, bypass = encode_frame(source[offset:end], mode == 1)
        except BadFrame:
            status = 1
            break
        if len(output) + len(data) > capacity:
            status = 3
            break
        output.extend(data)
        offset = end
        frames += 1
        raw += bypass
    return Result(status, offset, bytes(output), frames, raw)


def tensor(pattern, size, mode, salt=""):
    if size < 2 or size % 2 or mode not in (0, 1):
        raise ValueError("fixture requires even bytes and a defined dtype")
    if pattern == "entropy":
        return hashlib.shake_256(f"Bellows K1 {mode}/{size}/{salt}".encode()).digest(size)
    exp, mant = fields(mode)
    bias = (1 << (exp - 1)) - 1
    mask = (1 << exp) - 1
    if pattern == "zero":
        words = [0] * (size // 2)
    elif pattern == "sparse":
        words = [
            (((bias - i % 4) << mant) | (i % 13) | ((i % 2) << 15)) if i % 29 in (2, 3, 5) else
            (0x8000 if i % 19 == 0 else 0)
            for i in range(size // 2)
        ]
    elif pattern == "shared":
        special = (0, 0x8000, 1, 0x8001, mask << mant, (mask << mant) | 9, 0xFFFF)
        words = [
            special[i % 16] if i // 16 % 9 == 0 and i % 16 < len(special) else
            (((bias + (i // 16) % 4) << mant) | (i % 3) | ((i // 16 % 2) << 15))
            for i in range(size // 2)
        ]
    else:
        raise ValueError(f"unknown tensor fixture: {pattern}")
    return pack_words(words)


def output_bound(size):
    return size + 12 * ((size + 1023) // 1024)


def step(mode, data, capacity, readback=None):
    if readback is None:
        readback = ((capacity + 63) // 64 + 1) * 64
    source = {"from_previous": True} if data is None else {"source_hex": data.hex()}
    return {"mode": mode, "capacity": capacity, "readback": readback, **source}


def pair(mode, data):
    return [step(mode, data, output_bound(len(data))), step(2, None, len(data))]


def replace(data, offset, *values):
    return data[:offset] + bytes(values) + data[offset + len(values):]


def boundary_source(mode=0):
    for bits in range(1, 8):
        source = (tensor("entropy", 32, mode, "split-header") +
                  pack_words([0, (1 << bits) - 1] * 8) + bytes(960))
        frame, bypass = encode_frame(source, mode == 1)
        if not bypass and len(frame) % 64 > 52:
            return source
    raise ValueError("fixture does not split a header across beats")


def error_steps(kind, stress):
    good = bytes(stress)
    prefix = codec(0, good, output_bound(stress)).data
    frame = encode_frame(bytes(32), False)[0]
    if kind == "magic_version":
        bad = [replace(frame, 0, 0), prefix + replace(frame, 4, 2)]
    elif kind == "header_fields":
        bad = [prefix + variant for variant in (
            replace(frame, 5, 4), replace(frame, 6, 0, 0),
            replace(frame, 8, 3), replace(frame, 10, 1), frame[:11],
        )]
    elif kind == "planes":
        # Illegal tag, adjacent zero runs, literal zero, inactive lane, and lane-zero delta.
        def malformed(count, payload):
            return HEADER.pack(b"BK1F", 1, 0, count, len(payload), 0) + payload
        bad = [prefix + variant for variant in (
            replace(frame, 13, 0x1F), malformed(16, b"\x00\x07\x07"),
            malformed(16, b"\x00\x80\x00\x00\x0e"), malformed(5, b"\x00\x80\x20\x00\x0e"),
            malformed(16, b"\x00\x00\x80\x01\x00\x0d"),
        )]
    elif kind == "capacity":
        encoded = prefix + frame
        return [
            step(2, encoded, stress + 31), step(2, encoded, stress + 32),
            step(0, good, len(prefix) - 1), step(0, good, len(prefix)),
        ]
    else:
        raise ValueError(f"unknown fault fixture: {kind}")
    return [*(step(2, variant, stress + 32) for variant in bad), step(2, prefix + frame, stress + 32)]


def step_source(spec, previous):
    if set(spec) == {"mode", "capacity", "readback", "from_previous"} and spec["from_previous"] is True:
        if previous is None or previous.status or not previous.data:
            raise ValueError("chained source requires a successful prior job")
        return previous.data
    if set(spec) != {"mode", "capacity", "readback", "source_hex"}:
        raise ValueError("invalid or ambiguous step source")
    return bytes.fromhex(spec["source_hex"])


def score_steps(inputs):
    wire = bytearray()
    rows = []
    previous = None
    for spec in inputs["steps"]:
        data = step_source(spec, previous)
        mode, capacity, readback = (spec[key] for key in ("mode", "capacity", "readback"))
        if not (type(mode) is int and 0 <= mode <= 3 and type(capacity) is int and 0 <= capacity <= WINDOW
                and len(data) <= WINDOW and type(readback) is int and capacity < readback <= WINDOW):
            raise ValueError("step outside host workload bounds or missing destination guard")
        previous = codec(mode, data, capacity)
        observed = previous.data + bytes([GUARD]) * (readback - len(previous.data))
        wire.extend(RECORD.pack(previous.status, previous.consumed, len(previous.data), readback))
        wire.extend(observed)
        rows.append((data, previous, observed))
    if not rows:
        raise ValueError("empty workload")
    return bytes(wire), rows


def capture_pythia_layer0(checkpoint, ids, head, kind, dtype):
    """Reproduce the captured cache slice from its pinned safetensors checkpoint."""
    import numpy as np

    with open(checkpoint, "rb") as stream:
        length, = struct.unpack("<Q", stream.read(8))
        metadata = json.loads(stream.read(length))
    block = "gpt_neox.layers.0."

    def weights(name):
        entry = metadata[name]
        if entry["dtype"] != "F16":
            raise ValueError(f"unexpected tensor dtype: {name}")
        return np.memmap(checkpoint, dtype="<f2", mode="r", offset=8 + length + entry["data_offsets"][0],
                         shape=tuple(entry["shape"]))

    if head not in range(4) or kind not in ("K", "V") or dtype not in ("bf16", "fp16"):
        raise ValueError("invalid GPT-NeoX capture selector")
    x = weights("gpt_neox.embed_in.weight")[ids].astype("f4")
    x -= x.mean(axis=-1, keepdims=True)
    x /= np.sqrt(np.mean(x ** 2, axis=-1, keepdims=True) + np.float32(1e-5))
    x *= weights(block + "input_layernorm.weight")
    x += weights(block + "input_layernorm.bias")
    qkv = block + "attention.query_key_value."
    lo = head * 96 + (32 if kind == "K" else 64)
    result = x @ weights(qkv + "weight")[lo:lo + 32].astype("f4").T + weights(qkv + "bias")[lo:lo + 32]
    if kind == "K":
        # GPT-NeoX RoPE rotates the first 25% of each 32-wide key head.
        omega = np.float32(10000) ** (-np.arange(0, 8, 2, dtype="f4") / np.float32(8))
        angle = np.arange(len(ids), dtype="f4")[:, None] * omega
        l, r = result[:, :4].copy(), result[:, 4:8].copy()
        result[:, :4] = l * np.cos(angle) - r * np.sin(angle)
        result[:, 4:8] = r * np.cos(angle) + l * np.sin(angle)
    if dtype == "fp16":
        return result.astype("<f2").tobytes()
    bits = result.astype("<f4").view("<u4")
    return ((bits + 0x7FFF + ((bits >> 16) & 1)) >> 16).astype("<u2").tobytes()


def board_cases(captures):
    if set(captures) != set(CAPTURES):
        raise ValueError("the board requires four real K/V captures")
    cases = {}
    for vector_id, (head, kind, dtype, token_count) in CAPTURES.items():
        data, ids = captures[vector_id]
        if (len(data) != token_count * 64 or len(ids) != token_count or
                any(type(token) is not int or not 0 <= token < 50304 for token in ids)):
            raise ValueError(f"{vector_id}: invalid layer-0 capture shape or token IDs")
        cases[vector_id] = {
            "steps": pair(int(dtype == "fp16"), data),
            "provenance": {
                "model": PYTHIA_MODEL, "revision": PYTHIA_REVISION, "checkpoint_files_sha256": PYTHIA_DIGESTS,
                "layer": 0, "head": head, "head_dimension": 32, "kind": kind, "dtype": dtype,
                "token_ids": ids, "method": CAPTURE_METHOD, "capture_sha256": hashlib.sha256(data).hexdigest(),
            },
        }
    for mode, dtype in enumerate(("bf16", "fp16")):
        for pattern, size in (("sparse", 8192), ("shared", 4096), ("entropy", 16384)):
            key = f"k1_{dtype}_{pattern}"
            cases[key] = {"steps": pair(mode, tensor(pattern, size, mode, key))}

    bf = tensor("shared", 4096, 0)
    fp = tensor("sparse", 4096, 1)
    mixed = codec(0, bf, output_bound(len(bf))).data + codec(1, fp, output_bound(len(fp))).data
    cases["k1_mixed_back_to_back"] = {"steps": [
        *pair(0, bf), *pair(1, fp), step(2, mixed, len(bf) + len(fp)),
    ]}
    cases["k1_split_headers_tails"] = {"steps": [
        spec for lanes, mode in ((15, 0), (16, 1), (17, 0))
        for spec in pair(mode, boundary_source(mode) + tensor("shared", 2 * lanes, mode))
    ]}
    for suffix in ("magic_version", "header_fields", "planes", "capacity"):
        cases[f"k1_reject_{suffix}"] = {"steps": error_steps(suffix, 2048)}
    return cases
