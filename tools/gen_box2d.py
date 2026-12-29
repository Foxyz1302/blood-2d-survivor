#!/usr/bin/env python3
"""Validate Blood Box2D 3.2 bindings against box2d_api.json and the C headers."""

import argparse
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REQUIRED_STRUCTS = [
    "b2Vec2",
    "b2Rot",
    "b2Transform",
    "b2WorldId",
    "b2BodyId",
    "b2ShapeId",
    "b2Capacity",
    "b2MotionLocks",
    "b2SurfaceMaterial",
    "b2Filter",
    "b2WorldDef",
    "b2BodyDef",
    "b2ShapeDef",
    "b2Circle",
    "b2Polygon",
    "b2Segment",
    "b2Capsule",
    "b2QueryFilter",
    "b2RayResult",
]

OPAQUE_STRUCTS = ["b2WorldId", "b2BodyId", "b2ShapeId"]

REQUIRED_FUNCTIONS = [
    "b2DefaultWorldDef",
    "b2CreateWorld",
    "b2DestroyWorld",
    "b2World_Step",
    "b2DefaultBodyDef",
    "b2CreateBody",
    "b2Body_SetTransform",
    "b2Body_GetTransform",
    "b2Body_SetLinearVelocity",
    "b2Body_GetLinearVelocity",
    "b2Body_ApplyLinearImpulse",
    "b2Body_ApplyLinearImpulseToCenter",
    "b2DefaultShapeDef",
    "b2CreatePolygonShape",
    "b2CreateCircleShape",
    "b2CreateSegmentShape",
    "b2MakeBox",
    "b2MakeRot",
    "b2CreateCapsuleShape",
    "b2Body_GetMass",
    "b2Body_GetRotationalInertia",
    "b2Body_ApplyForceToCenter",
    "b2Body_ApplyTorque",
    "b2Body_ApplyAngularImpulse",
    "b2Body_GetRotation",
    "b2Body_GetAngularVelocity",
    "b2Body_SetAngularVelocity",
    "b2DefaultQueryFilter",
    "b2World_CastRayClosest",
]

SCALARS = {
    "f32": (4, 4),
    "f64": (8, 8),
    "i32": (4, 4),
    "u32": (4, 4),
    "i16": (2, 2),
    "u16": (2, 2),
    "i8": (1, 1),
    "u8": (1, 1),
    "i64": (8, 8),
    "u64": (8, 8),
    "bool": (1, 1),
}

JSON_SCALAR_MAP = {
    "float": "f32",
    "double": "f64",
    "int": "i32",
    "int32_t": "i32",
    "uint32_t": "u32",
    "uint16_t": "u16",
    "int16_t": "i16",
    "uint64_t": "u64",
    "int64_t": "i64",
    "uint8_t": "u8",
    "int8_t": "i8",
    "bool": "bool",
}

TYPE_ALIASES = {
    "b2Pos": "b2Vec2",
    "b2WorldTransform": "b2Transform",
    "b2BodyType": "i32",
    "void": "void",
}


def map_json_type(raw: str) -> str:
    t = raw.strip()
    if t in TYPE_ALIASES:
        return TYPE_ALIASES[t]
    if t.endswith("*"):
        return "u64"
    if t in JSON_SCALAR_MAP:
        return JSON_SCALAR_MAP[t]
    return t


def expected_field_type(field: dict) -> str:
    base = map_json_type(field["type"])
    args = field.get("args", "")
    if not args:
        return base
    if args == "[B2_MAX_POLYGON_VERTICES]":
        return f"[{base}; 8]"
    raise ValueError(f"unhandled array field {field['name']}: {args}")


def is_blood_scalar(ty: str) -> bool:
    return ty in SCALARS


def expected_func_decl(func: dict):
    name = func["name"]
    ret_json = func["return_type"].strip()
    ret = None if ret_json == "void" else map_json_type(ret_json)
    params = []
    for p in func["params"]:
        t = p["type"].strip()
        if t.endswith("*"):
            base = t[:-1].strip()
            if base.startswith("const "):
                mode = ""
                base = base[len("const "):].strip()
            else:
                mode = "mut"
            params.append((mode, p["name"], map_json_type(base)))
        else:
            ty = map_json_type(t)
            mode = "" if is_blood_scalar(ty) else "move"
            params.append((mode, p["name"], ty))
    return {"name": name, "symbol": func["symbol"], "ret": ret, "params": params}


def align_up(n: int, a: int) -> int:
    return (n + a - 1) // a * a if a > 1 else n


def compute_layouts(struct_fields, root_names):
    memo = {}

    def type_layout(ty, stack):
        ty = ty.strip()
        if ty in SCALARS:
            return SCALARS[ty]
        m = re.match(r"^\[(.+);\s*(\d+)\]$", ty)
        if m:
            es, ea = type_layout(m.group(1).strip(), stack)
            return es * int(m.group(2)), ea
        if ty not in struct_fields:
            raise ValueError(f"unknown field type {ty}")
        if ty in stack:
            raise ValueError(f"recursive struct {ty}")
        return struct_layout(ty, stack + [ty])[0:2]

    def struct_layout(name, stack):
        if name in memo:
            return memo[name]
        fields = struct_fields[name]
        cur = 0
        max_align = 1
        entries = []
        for fname, ftype in fields:
            fsize, falign = type_layout(ftype, stack)
            cur = align_up(cur, falign)
            entries.append((fname, cur, fsize, falign))
            cur += fsize
            max_align = max(max_align, falign)
        size = align_up(cur, max_align)
        result = (size, max_align, entries)
        memo[name] = result
        return result

    out = {}
    for n in root_names:
        out[n] = struct_layout(n, [])
    return out


def parse_blood(path: Path):
    text = path.read_text()
    lines = text.splitlines()
    structs = {}
    service = {}
    i = 0
    while i < len(lines):
        line = lines[i]
        m = re.match(r"\s*(?:pub\s+)?struct\s+(\w+)\s*\{", line)
        if m:
            name = m.group(1)
            fields = []
            i += 1
            while i < len(lines) and not re.match(r"\s*\}\s*$", lines[i]):
                fl = lines[i].strip()
                if fl and not fl.startswith("//"):
                    fm = re.match(r"^(?:(pub|priv)\s+)?([A-Za-z_]\w*)\s*:\s*(.+?)\s*$", fl)
                    if not fm:
                        raise ValueError(f"{path}: cannot parse field line: {lines[i]!r}")
                    vis = fm.group(1) or ""
                    fields.append((fm.group(2), re.sub(r"\s+", " ", fm.group(3).strip()), vis))
                i += 1
            structs[name] = fields
            i += 1
            continue
        m = re.match(r"\s*(?:pub\s+)?extern\s+service\s+Box2d\s*\{", line)
        if m:
            i += 1
            block = []
            while i < len(lines) and not re.match(r"^\s*\}\s*$", lines[i]):
                block.append(lines[i].strip())
                i += 1
            body = " ".join(x for x in block if x and not x.startswith("//"))
            for fm in re.finditer(
                r"fn\s+(\w+)\s*\(([^)]*)\)\s*(?:->\s*([^=]+?))?\s*=\s*\"([^\"]+)\"",
                body,
            ):
                fname, params_raw, ret_raw, symbol = fm.groups()
                params = []
                if params_raw.strip():
                    for p in params_raw.split(","):
                        pm = re.match(
                            r"^\s*(?:(move|mut)\s+)?([A-Za-z_]\w*)\s*:\s*(.+?)\s*$", p
                        )
                        if not pm:
                            raise ValueError(f"{path}: cannot parse param {p!r} in {fname}")
                        mode = pm.group(1) or ""
                        ptype = re.sub(r"\s+", " ", pm.group(3).strip())
                        params.append((mode, pm.group(2), ptype))
                ret = re.sub(r"\s+", " ", ret_raw.strip()) if ret_raw else None
                if ret == "()":
                    ret = None
                service[fname] = {
                    "name": fname,
                    "symbol": symbol,
                    "ret": ret,
                    "params": params,
                }
            i += 1
            continue
        i += 1
    return structs, service


def fmt_sig(fn):
    params = ", ".join(
        (f"{mode} " if mode else "") + f"{name}: {ty}" for mode, name, ty in fn["params"]
    )
    ret = f" -> {fn['ret']}" if fn["ret"] else ""
    return f"{fn['name']}({params}){ret}"


def main() -> int:
    here = Path(__file__).resolve().parent
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", default=str(here / "box2d_api.json"))
    ap.add_argument("--blood", default=str(here.parent / "src" / "box2d.blood"))
    ap.add_argument("--no-c-check", action="store_true")
    args = ap.parse_args()

    api_path = Path(args.api)
    blood_path = Path(args.blood)
    errors = []

    api = json.loads(api_path.read_text())
    print(f"api: {api_path} version={api['version']} double_precision={api['double_precision']}")
    if api["version"] != "3.2.0":
        errors.append(f"expected Box2D 3.2.0 API JSON, got {api['version']}")
    if api["double_precision"]:
        errors.append("API JSON is double precision; bindings target single precision")

    api_structs = {s["name"]: s for s in api["structs"]}
    api_funcs = {f["name"]: f for f in api["functions"]}

    expected_structs = {}
    for name in REQUIRED_STRUCTS:
        if name not in api_structs:
            errors.append(f"{name} missing from box2d_api.json")
            continue
        expected_structs[name] = [
            (f["name"], expected_field_type(f)) for f in api_structs[name]["fields"]
        ]

    for name in REQUIRED_FUNCTIONS:
        if name not in api_funcs:
            errors.append(f"required function {name} missing from box2d_api.json")

    json_layouts = compute_layouts(expected_structs, list(expected_structs))

    print("\nStruct layouts from box2d_api.json (x86_64 SysV C ABI):")
    for name in REQUIRED_STRUCTS:
        size, align, entries = json_layouts[name]
        print(f"  {name}: size={size} align={align}")
        for fname, off, fsize, falign in entries:
            ftype = dict(expected_structs[name])[fname]
            print(f"    +{off:<3} {fname}: {ftype} (size={fsize} align={falign})")

    print("\nFunction signatures from box2d_api.json (mapped to Blood FFI):")
    expected_funcs = {}
    for name in REQUIRED_FUNCTIONS:
        if name in api_funcs:
            fn = expected_func_decl(api_funcs[name])
            expected_funcs[name] = fn
            print(f"  {fmt_sig(fn)} = \"{fn['symbol']}\"")

    if not args.no_c_check and shutil.which("cc") and Path("/usr/include/box2d/box2d.h").exists():
        probe_src = [
            "#include <box2d/box2d.h>",
            "#include <stddef.h>",
            "#include <stdio.h>",
            "int main(void) {",
        ]
        for name in REQUIRED_STRUCTS:
            probe_src.append(
                f'  printf("SIZE {name} %zu %zu\\n", sizeof({name}), _Alignof({name}));'
            )
            for fname, _ in expected_structs[name]:
                probe_src.append(
                    f'  printf("OFF {name} {fname} %zu\\n", offsetof({name}, {fname}));'
                )
        probe_src.append("  return 0;")
        probe_src.append("}")
        with tempfile.TemporaryDirectory(prefix="box2d-probe-") as td:
            cpath = Path(td) / "probe.c"
            exe = Path(td) / "probe"
            cpath.write_text("\n".join(probe_src) + "\n")
            cp = subprocess.run(
                ["cc", "-std=c11", "-I/usr/include", str(cpath), "-o", str(exe)],
                capture_output=True,
                text=True,
            )
            if cp.returncode != 0:
                errors.append(f"C header probe compile failed: {cp.stderr.strip()}")
                print("\nC header probe: FAILED TO COMPILE")
                print(cp.stderr.strip())
            else:
                out = subprocess.run([str(exe)], capture_output=True, text=True).stdout
                c_sizes = {}
                c_offs = {}
                for line in out.splitlines():
                    parts = line.split()
                    if parts[0] == "SIZE":
                        c_sizes[parts[1]] = (int(parts[2]), int(parts[3]))
                    elif parts[0] == "OFF":
                        c_offs[(parts[1], parts[2])] = int(parts[3])
                mismatches = []
                for name in REQUIRED_STRUCTS:
                    size, align, entries = json_layouts[name]
                    if c_sizes.get(name) != (size, align):
                        mismatches.append(
                            f"{name}: json={size}/{align} c={c_sizes.get(name)}"
                        )
                    for fname, off, _, _ in entries:
                        if c_offs.get((name, fname)) != off:
                            mismatches.append(
                                f"{name}.{fname}: json={off} c={c_offs.get((name, fname))}"
                            )
                if mismatches:
                    errors.append("C header differs from JSON layout: " + "; ".join(mismatches))
                    print("\nC header probe (/usr/include/box2d): MISMATCH")
                    for m in mismatches:
                        print(f"  {m}")
                else:
                    print(
                        f"\nC header probe (/usr/include/box2d, {api['version']}): matches JSON for all {len(REQUIRED_STRUCTS)} structs"
                    )
    else:
        print("\nC header probe: skipped")

    blood_structs, blood_service = parse_blood(blood_path)

    print(f"\nValidating {blood_path}:")
    for name in REQUIRED_STRUCTS:
        if name not in blood_structs:
            errors.append(f"{name} missing from {blood_path}")
            continue
        expected = expected_structs[name]
        actual_full = blood_structs[name]
        actual = [(n, t) for n, t, _ in actual_full]
        if len(expected) != len(actual):
            errors.append(
                f"{name}: field count mismatch (json={len(expected)} blood={len(actual)})"
            )
        for idx, (exp, act) in enumerate(zip(expected, actual)):
            if exp != act:
                errors.append(
                    f"{name} field #{idx}: json={exp} blood={act}"
                )
        if name in OPAQUE_STRUCTS:
            for fname, _, vis in actual_full:
                if vis != "priv":
                    errors.append(f"{name}.{fname} must be priv for opaque handle")

    actual_fields = {
        name: [(n, t) for n, t, _ in fields]
        for name, fields in blood_structs.items()
        if name in expected_structs
    }
    missing_for_layout = [n for n in REQUIRED_STRUCTS if n not in actual_fields]
    if not missing_for_layout:
        blood_layouts = compute_layouts(actual_fields, REQUIRED_STRUCTS)
        for name in REQUIRED_STRUCTS:
            if blood_layouts[name][0:2] != json_layouts[name][0:2]:
                errors.append(
                    f"{name}: Blood layout {blood_layouts[name][0:2]} != JSON {json_layouts[name][0:2]}"
                )
            else:
                b_offs = [(e[0], e[1]) for e in blood_layouts[name][2]]
                j_offs = [(e[0], e[1]) for e in json_layouts[name][2]]
                if b_offs != j_offs:
                    errors.append(f"{name}: Blood field offsets differ from JSON")

    for fname, fn in blood_service.items():
        if fname not in api_funcs:
            errors.append(f"service function {fname} not in box2d_api.json")
            continue
        exp = expected_func_decl(api_funcs[fname])
        if fn["symbol"] != exp["symbol"]:
            errors.append(f"{fname}: symbol {fn['symbol']} != {exp['symbol']}")
        if fn["ret"] != exp["ret"]:
            errors.append(f"{fname}: return {fn['ret']} != {exp['ret']}")
        if fn["params"] != exp["params"]:
            errors.append(f"{fname}: params {fn['params']} != {exp['params']}")

    for name in REQUIRED_FUNCTIONS:
        if name not in blood_service:
            errors.append(f"required service function {name} missing from {blood_path}")

    if not errors:
        print(
            f"  OK: {len(REQUIRED_STRUCTS)} required structs (field names/types/order/layout) and "
            f"{len(blood_service)} service functions match box2d_api.json"
        )
        return 0

    print("\nERRORS:")
    for e in errors:
        print(f"  - {e}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
