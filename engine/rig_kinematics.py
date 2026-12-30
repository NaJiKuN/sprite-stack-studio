"""Hierarchical Bone Skeleton, 2-Bone Analytic IK, Safe AST Expression Evaluator,
and Pose-to-Pose Clip Expansion for VoxelStack Studio (`vscsg/2`).

Pure Python stdlib + NumPy (zero eval(), exec(), or compile()).
"""

from __future__ import annotations

import ast
import copy
import math
from typing import Any

import numpy as np

MAX_EXPR_LEN = 256
MAX_AST_NODES = 64
MAX_POW_EXP = 12.0
MAX_POW_BASE = 1e4
MAX_RESULT_ABS = 1e9
MAX_ANIM_FRAMES = 64
MAX_TWEEN = 16

ALLOWED_EASES = frozenset({"linear", "in", "out", "inout"})
_ALLOWED_AST_NODES = (
    ast.Expression,
    ast.Constant,
    ast.Name,
    ast.Load,
    ast.UnaryOp,
    ast.UAdd,
    ast.USub,
    ast.BinOp,
    ast.Add,
    ast.Sub,
    ast.Mult,
    ast.Div,
    ast.FloorDiv,
    ast.Mod,
    ast.Pow,
    ast.Call,
)

_BUILTINS_CONSTS: dict[str, float] = {
    "pi": math.pi,
    "tau": math.tau,
}


def _check_result(val: float, ctx: str = "expression") -> float:
    if isinstance(val, bool) or not isinstance(val, (int, float, np.number)):
        raise ValueError(f"Non-numeric result in {ctx}: {val!r}")
    f = float(val)
    if not math.isfinite(f):
        raise ValueError(f"Non-finite result in {ctx}: {val!r}")
    if abs(f) > MAX_RESULT_ABS:
        raise ValueError(f"Result magnitude {abs(f):.3g} exceeds MAX_RESULT_ABS ({MAX_RESULT_ABS:.0e}) in {ctx}")
    return f


def _fn_clamp(x: float, lo: float, hi: float) -> float:
    if lo > hi:
        raise ValueError(f"clamp() requires lo <= hi (got lo={lo}, hi={hi})")
    if x < lo:
        return lo
    if x > hi:
        return hi
    return x


def _fn_smoothstep(e0: float, e1: float, x: float) -> float:
    span = e1 - e0
    if abs(span) < 1e-12:
        return 0.0 if x < e0 else 1.0
    u = _fn_clamp((x - e0) / span, 0.0, 1.0)
    return u * u * (3.0 - 2.0 * u)


def _fn_pulse(x: float, center: float, width: float) -> float:
    if width <= 0.0:
        raise ValueError(f"pulse() requires width > 0 (got {width})")
    u = _fn_clamp(1.0 - abs(x - center) / width, 0.0, 1.0)
    return u * u * (3.0 - 2.0 * u)


def _fn_sqrt(x: float) -> float:
    if x < 0.0:
        raise ValueError(f"sqrt() domain error for negative value {x}")
    return math.sqrt(x)


# name -> (min_arity, max_arity_or_None, callable)
_SAFE_FUNCS: dict[str, tuple[int, int | None, Any]] = {
    "sin": (1, 1, math.sin),
    "cos": (1, 1, math.cos),
    "abs": (1, 1, abs),
    "sqrt": (1, 1, _fn_sqrt),
    "min": (2, None, min),
    "max": (2, None, max),
    "clamp": (3, 3, _fn_clamp),
    "smoothstep": (3, 3, _fn_smoothstep),
    "pulse": (3, 3, _fn_pulse),
}


def validate_safe_expr(
    expr: str,
    allowed_names: set[str] | frozenset[str] | None = None,
) -> ast.Expression:
    """Strictly parse and validate a math expression via `ast.parse(..., mode='eval')`."""
    if not isinstance(expr, str):
        raise ValueError(f"Expression must be a string (got {type(expr).__name__}).")
    s = expr.strip()
    if not s:
        raise ValueError("Expression must be non-empty.")
    if len(s) > MAX_EXPR_LEN:
        raise ValueError(f"Expression length {len(s)} exceeds MAX_EXPR_LEN ({MAX_EXPR_LEN}).")
    try:
        tree = ast.parse(s, mode="eval")
    except SyntaxError as exc:
        raise ValueError(f"Invalid expression syntax {expr!r}: {exc.msg}") from exc

    nodes = list(ast.walk(tree))
    if len(nodes) > MAX_AST_NODES:
        raise ValueError(f"Expression AST node count {len(nodes)} exceeds MAX_AST_NODES ({MAX_AST_NODES}).")

    for node in nodes:
        if not isinstance(node, _ALLOWED_AST_NODES):
            raise ValueError(f"Disallowed syntax element '{type(node).__name__}' in expression {expr!r}.")
        if isinstance(node, ast.Constant):
            val = node.value
            if isinstance(val, bool) or not isinstance(val, (int, float)):
                raise ValueError(f"Disallowed literal {val!r} in expression {expr!r}.")
            if not math.isfinite(float(val)):
                raise ValueError(f"Non-finite literal {val!r} in expression {expr!r}.")
        elif isinstance(node, ast.Name):
            name = node.id
            if name.startswith("__") or name.endswith("__"):
                raise ValueError(f"Disallowed dunder identifier '{name}' in expression {expr!r}.")
        elif isinstance(node, ast.Call):
            if not isinstance(node.func, ast.Name):
                raise ValueError(f"Only bare whitelisted function calls are allowed in {expr!r}.")
            fname = node.func.id
            if fname.startswith("__") or fname not in _SAFE_FUNCS:
                raise ValueError(f"Disallowed function '{fname}' in expression {expr!r}.")
            if node.keywords:
                raise ValueError(f"Keyword arguments are not allowed in call to '{fname}'.")
            for arg in node.args:
                if isinstance(arg, ast.Starred):
                    raise ValueError(f"Starred arguments are not allowed in call to '{fname}'.")
            lo_a, hi_a, _fn = _SAFE_FUNCS[fname]
            argc = len(node.args)
            if argc < lo_a or (hi_a is not None and argc > hi_a):
                exp_s = f"{lo_a}" if hi_a == lo_a else (f">={lo_a}" if hi_a is None else f"{lo_a}..{hi_a}")
                raise ValueError(f"Function '{fname}' expects {exp_s} args (got {argc}).")

    # Verify non-callee Name references against allowed_names
    callee_ids = {id(n.func) for n in nodes if isinstance(n, ast.Call)}
    if allowed_names is not None:
        valid_ids = set(allowed_names) | set(_BUILTINS_CONSTS.keys())
        for node in nodes:
            if isinstance(node, ast.Name) and id(node) not in callee_ids:
                if node.id not in valid_ids:
                    raise ValueError(f"Unknown identifier '{node.id}' in expression {expr!r}.")

    return tree


def _eval_ast_node(node: ast.AST, env: dict[str, float]) -> float:
    if isinstance(node, ast.Expression):
        return _eval_ast_node(node.body, env)
    if isinstance(node, ast.Constant):
        return _check_result(node.value, "literal")
    if isinstance(node, ast.Name):
        if node.id.startswith("__") or node.id.endswith("__"):
            raise ValueError(f"Disallowed identifier '{node.id}'")
        if node.id in env:
            return _check_result(env[node.id], f"var '{node.id}'")
        if node.id in _BUILTINS_CONSTS:
            return _BUILTINS_CONSTS[node.id]
        raise ValueError(f"Unknown identifier '{node.id}'")
    if isinstance(node, ast.UnaryOp):
        v = _eval_ast_node(node.operand, env)
        if isinstance(node.op, ast.UAdd):
            return _check_result(+v, "unary +")
        if isinstance(node.op, ast.USub):
            return _check_result(-v, "unary -")
        raise ValueError(f"Unsupported unary op {type(node.op).__name__}")
    if isinstance(node, ast.BinOp):
        lhs = _eval_ast_node(node.left, env)
        rhs = _eval_ast_node(node.right, env)
        op = node.op
        if isinstance(op, ast.Add):
            return _check_result(lhs + rhs, "+")
        if isinstance(op, ast.Sub):
            return _check_result(lhs - rhs, "-")
        if isinstance(op, ast.Mult):
            return _check_result(lhs * rhs, "*")
        if isinstance(op, (ast.Div, ast.FloorDiv, ast.Mod)):
            if abs(rhs) < 1e-12:
                raise ValueError(f"Division/modulo by near-zero ({rhs}).")
            if isinstance(op, ast.Div):
                return _check_result(lhs / rhs, "/")
            if isinstance(op, ast.FloorDiv):
                return _check_result(lhs // rhs, "//")
            return _check_result(lhs % rhs, "%")
        if isinstance(op, ast.Pow):
            if abs(rhs) > MAX_POW_EXP:
                raise ValueError(f"Exponent {rhs} exceeds MAX_POW_EXP ({MAX_POW_EXP}).")
            if abs(lhs) > MAX_POW_BASE:
                raise ValueError(f"Power base {lhs} exceeds MAX_POW_BASE ({MAX_POW_BASE}).")
            if lhs < 0.0 and not float(rhs).is_integer():
                raise ValueError(f"Negative base ({lhs}) with fractional exponent ({rhs}).")
            try:
                res = lhs ** rhs
            except (OverflowError, ZeroDivisionError, ValueError) as exc:
                raise ValueError(f"Power operation error: {exc}") from exc
            if isinstance(res, complex):
                raise ValueError("Power operation produced complex result.")
            return _check_result(float(res), "**")
        raise ValueError(f"Unsupported binary op {type(op).__name__}")
    if isinstance(node, ast.Call):
        fname = node.func.id  # type: ignore[union-attr]
        _lo, _hi, fn = _SAFE_FUNCS[fname]
        args = [_eval_ast_node(a, env) for a in node.args]
        try:
            res = fn(*args)
        except ValueError:
            raise
        except Exception as exc:
            raise ValueError(f"Error calling '{fname}': {exc}") from exc
        return _check_result(float(res), f"call '{fname}'")
    raise ValueError(f"Unsupported AST node {type(node).__name__}")


def eval_safe_expr(expr: str | int | float, env: dict[str, float]) -> float:
    """Evaluate a finite numeric literal or safe AST math expression string against `env`."""
    if isinstance(expr, bool):
        raise ValueError(f"Boolean value {expr!r} is not a valid numeric expression.")
    if isinstance(expr, (int, float, np.number)):
        return _check_result(float(expr), "number")
    tree = validate_safe_expr(expr, allowed_names=set(env.keys()))
    return _eval_ast_node(tree, env)


def _is_finite_num(v: Any) -> bool:
    if isinstance(v, bool) or not isinstance(v, (int, float, np.number)):
        return False
    return math.isfinite(float(v))


def _require_vec3(v: Any, label: str, *, allow_none: bool = False, default: list[float] | None = None) -> list[float]:
    if v is None:
        if allow_none and default is not None:
            return list(default)
        raise ValueError(f"{label} must be an array of 3 finite numbers.")
    if not isinstance(v, (list, tuple)) or len(v) != 3:
        raise ValueError(f"{label} must be an array of 3 finite numbers (got {v!r}).")
    out: list[float] = []
    for i, c in enumerate(v):
        if not _is_finite_num(c):
            raise ValueError(f"{label}[{i}] must be a finite number (got {c!r}).")
        out.append(float(c))
    return out


def _swap_lateral(name: str) -> str:
    if name.endswith("_l"):
        return name[:-2] + "_r"
    if name.endswith("_r"):
        return name[:-2] + "_l"
    return name


def _has_lateral_suffix(name: str) -> bool:
    return name.endswith("_l") or name.endswith("_r")


def _mirror_vec3_x(v: list[float]) -> list[float]:
    return [-float(v[0]), float(v[1]), float(v[2])]


def _mirror_rot_x(r: list[float]) -> list[float]:
    return [float(r[0]), -float(r[1]), -float(r[2])]


def normalize_bone_skeleton(bones_raw: dict[str, Any] | None) -> tuple[dict[str, dict[str, Any]], list[str]]:
    """Expand `mirror_x` bone symmetry (`_l`/`_r`), validate fields/parents/cycles, and topologically sort.

    Returns `(bones_norm, topo_order)`.
    """
    if bones_raw is None:
        return {}, []
    if not isinstance(bones_raw, dict):
        raise ValueError("'bones' must be an object mapping bone names to definitions.")

    expanded: dict[str, dict[str, Any]] = {}
    split_bases: set[str] = set()

    # Pass 1: validate raw entries and identify unsuffixed mirror_x bases
    validated_raw: list[tuple[str, dict[str, Any]]] = []
    for raw_name, raw_def in bones_raw.items():
        if not isinstance(raw_name, str) or not raw_name.strip():
            raise ValueError(f"Bone name must be a non-empty string (got {raw_name!r}).")
        bname = raw_name.strip()
        if not isinstance(raw_def, dict):
            raise ValueError(f"Bone '{bname}' definition must be an object.")
        par = raw_def.get("parent")
        if par is not None:
            if not isinstance(par, str) or not par.strip():
                raise ValueError(f"Bone '{bname}'.parent must be null or a non-empty string.")
            par = par.strip()
        pivot = _require_vec3(raw_def.get("pivot"), f"bones.{bname}.pivot")
        pos = _require_vec3(raw_def.get("pos"), f"bones.{bname}.pos", allow_none=True, default=[0.0, 0.0, 0.0])
        rot = _require_vec3(raw_def.get("rot"), f"bones.{bname}.rot", allow_none=True, default=[0.0, 0.0, 0.0])
        inherit_rot = raw_def.get("inherit_rot", True)
        if not isinstance(inherit_rot, bool):
            raise ValueError(f"bones.{bname}.inherit_rot must be a boolean.")
        mirror_x = raw_def.get("mirror_x", False)
        if not isinstance(mirror_x, bool):
            raise ValueError(f"bones.{bname}.mirror_x must be a boolean.")
        if mirror_x and not _has_lateral_suffix(bname):
            split_bases.add(bname)
        validated_raw.append(
            (
                bname,
                {
                    "parent": par,
                    "pivot": pivot,
                    "pos": pos,
                    "rot": rot,
                    "inherit_rot": inherit_rot,
                    "mirror_x": mirror_x,
                },
            )
        )

    raw_names_set = {name for name, _ in validated_raw}

    def _map_parent(par: str | None, side: str | None, *, swap_lateral: bool = False) -> str | None:
        if par is None:
            return None
        if swap_lateral and _has_lateral_suffix(par):
            return _swap_lateral(par)
        if side is not None and par in split_bases:
            return par + side
        return par

    # Pass 2: expand mirror_x into explicit _l / _r entries
    for bname, bdef in validated_raw:
        if not bdef["mirror_x"]:
            entry = dict(bdef)
            entry["mirror_x"] = False
            if bdef["parent"] in split_bases and _has_lateral_suffix(bname):
                entry["parent"] = bdef["parent"] + bname[-2:]
            expanded[bname] = entry
            continue

        if _has_lateral_suffix(bname):
            side = bname[-2:]
            opp_side = "_r" if side == "_l" else "_l"
            opp_name = _swap_lateral(bname)
            entry = {
                "parent": _map_parent(bdef["parent"], side, swap_lateral=False),
                "pivot": list(bdef["pivot"]),
                "pos": list(bdef["pos"]),
                "rot": list(bdef["rot"]),
                "inherit_rot": bdef["inherit_rot"],
                "mirror_x": False,
            }
            expanded[bname] = entry
            if opp_name not in raw_names_set and opp_name not in expanded:
                expanded[opp_name] = {
                    "parent": _map_parent(bdef["parent"], opp_side, swap_lateral=True),
                    "pivot": _mirror_vec3_x(bdef["pivot"]),
                    "pos": _mirror_vec3_x(bdef["pos"]),
                    "rot": _mirror_rot_x(bdef["rot"]),
                    "inherit_rot": bdef["inherit_rot"],
                    "mirror_x": False,
                }
        else:
            name_l = f"{bname}_l"
            name_r = f"{bname}_r"
            if name_l not in raw_names_set and name_l not in expanded:
                expanded[name_l] = {
                    "parent": _map_parent(bdef["parent"], "_l", swap_lateral=False),
                    "pivot": list(bdef["pivot"]),
                    "pos": list(bdef["pos"]),
                    "rot": list(bdef["rot"]),
                    "inherit_rot": bdef["inherit_rot"],
                    "mirror_x": False,
                }
            if name_r not in raw_names_set and name_r not in expanded:
                expanded[name_r] = {
                    "parent": _map_parent(bdef["parent"], "_r", swap_lateral=True),
                    "pivot": _mirror_vec3_x(bdef["pivot"]),
                    "pos": _mirror_vec3_x(bdef["pos"]),
                    "rot": _mirror_rot_x(bdef["rot"]),
                    "inherit_rot": bdef["inherit_rot"],
                    "mirror_x": False,
                }

    # Pass 3: validate parent existence and detect self-cycles / multi-node cycles
    for bname, bdef in expanded.items():
        par = bdef["parent"]
        if par is not None and par not in expanded:
            raise ValueError(
                f"Bone '{bname}' references missing parent '{par}'. Valid bones: {sorted(expanded.keys())}"
            )

    state: dict[str, int] = {}  # 0=unvisited, 1=visiting, 2=visited
    topo_order: list[str] = []

    def _visit(node: str, stack: list[str]) -> None:
        st = state.get(node, 0)
        if st == 2:
            return
        if st == 1:
            cyc_idx = stack.index(node)
            cyc = " -> ".join(stack[cyc_idx:] + [node])
            raise ValueError(f"Bone hierarchy cycle detected: {cyc}")
        state[node] = 1
        stack.append(node)
        par = expanded[node]["parent"]
        if par is not None:
            _visit(par, stack)
        stack.pop()
        state[node] = 2
        topo_order.append(node)

    for bname in expanded:
        _visit(bname, [])

    return expanded, topo_order


def _bone_split_bases(bones_raw: dict[str, Any] | None) -> set[str]:
    out: set[str] = set()
    if isinstance(bones_raw, dict):
        for k, v in bones_raw.items():
            if isinstance(k, str) and isinstance(v, dict) and v.get("mirror_x") is True:
                ks = k.strip()
                if ks and not _has_lateral_suffix(ks):
                    out.add(ks)
    return out


def _map_bone_ref(
    name: str | None,
    side: str | None,
    split_bases: set[str],
    *,
    swap_lateral: bool = False,
) -> str | None:
    if name is None:
        return None
    if swap_lateral and _has_lateral_suffix(name):
        return _swap_lateral(name)
    if side is not None and name in split_bases:
        return name + side
    return name


def normalize_ik_list(
    ik_raw: list[Any] | None,
    bones_norm: dict[str, dict[str, Any]],
    bones_raw: dict[str, Any] | None = None,
) -> list[dict[str, Any]]:
    """Expand `mirror_x` IK chains and validate bone refs, lengths, targets, and poles."""
    if ik_raw is None:
        return []
    if not isinstance(ik_raw, list):
        raise ValueError("'ik' must be an array of IK constraint objects.")

    split_bases = _bone_split_bases(bones_raw)
    raw_ids = {
        str(item.get("id", "")).strip()
        for item in ik_raw
        if isinstance(item, dict) and str(item.get("id", "")).strip()
    }
    out: list[dict[str, Any]] = []
    seen_ids: set[str] = set()

    def _build_entry(item: dict[str, Any], eid: str, side: str | None, mirror_coords: bool) -> dict[str, Any]:
        joint_raw = item.get("joint")
        if not isinstance(joint_raw, str) or not joint_raw.strip():
            raise ValueError(f"ik['{eid}'].joint must be a non-empty bone name string.")
        joint = _map_bone_ref(joint_raw.strip(), side, split_bases, swap_lateral=mirror_coords)
        assert joint is not None
        if joint not in bones_norm:
            raise ValueError(f"ik['{eid}'].joint '{joint}' not found in bones.")

        start_raw = item.get("start")
        start_val: str | list[float]
        start_is_bone = False
        if isinstance(start_raw, str) and start_raw.strip():
            sb = _map_bone_ref(start_raw.strip(), side, split_bases, swap_lateral=mirror_coords)
            assert sb is not None
            if sb not in bones_norm:
                raise ValueError(f"ik['{eid}'].start bone '{sb}' not found in bones.")
            start_val = sb
            start_is_bone = True
        else:
            sv = _require_vec3(start_raw, f"ik['{eid}'].start")
            start_val = _mirror_vec3_x(sv) if mirror_coords else sv

        upper_raw = item.get("upper")
        if upper_raw is not None:
            if not isinstance(upper_raw, str) or not upper_raw.strip():
                raise ValueError(f"ik['{eid}'].upper must be a non-empty bone name string.")
            upper = _map_bone_ref(upper_raw.strip(), side, split_bases, swap_lateral=mirror_coords)
        elif bones_norm[joint]["parent"] is not None:
            upper = bones_norm[joint]["parent"]
        elif start_is_bone:
            upper = str(start_val)
        else:
            upper = None

        if upper is None or upper not in bones_norm:
            raise ValueError(
                f"ik['{eid}'] could not resolve valid 'upper' bone (got {upper!r}); declare 'upper' or joint.parent."
            )
        if upper == joint:
            raise ValueError(f"ik['{eid}'].upper and joint cannot be the same bone ('{upper}').")

        end_raw = item.get("end")
        end_bone: str | None = None
        if end_raw is not None:
            if not isinstance(end_raw, str) or not end_raw.strip():
                raise ValueError(f"ik['{eid}'].end must be null or a non-empty bone name string.")
            end_bone = _map_bone_ref(end_raw.strip(), side, split_bases, swap_lateral=mirror_coords)
            if end_bone not in bones_norm:
                raise ValueError(f"ik['{eid}'].end bone '{end_bone}' not found in bones.")

        pole_raw = _require_vec3(item.get("pole"), f"ik['{eid}'].pole")
        target_raw = _require_vec3(item.get("target"), f"ik['{eid}'].target")
        pole = _mirror_vec3_x(pole_raw) if mirror_coords else pole_raw
        target = _mirror_vec3_x(target_raw) if mirror_coords else target_raw

        lengths_raw = item.get("lengths")
        if lengths_raw is not None:
            if not isinstance(lengths_raw, (list, tuple)) or len(lengths_raw) != 2:
                raise ValueError(f"ik['{eid}'].lengths must be [l1, l2].")
            if not _is_finite_num(lengths_raw[0]) or not _is_finite_num(lengths_raw[1]):
                raise ValueError(f"ik['{eid}'].lengths must contain 2 finite numbers.")
            l1, l2 = float(lengths_raw[0]), float(lengths_raw[1])
            if l1 <= 0.0 or l2 <= 0.0:
                raise ValueError(f"ik['{eid}'].lengths must be strictly > 0 (got [{l1}, {l2}]).")
        else:
            pu = np.asarray(bones_norm[upper]["pivot"], dtype=np.float64)
            pj = np.asarray(bones_norm[joint]["pivot"], dtype=np.float64)
            l1 = float(np.linalg.norm(pj - pu))
            if end_bone is not None:
                pe = np.asarray(bones_norm[end_bone]["pivot"], dtype=np.float64)
                l2 = float(np.linalg.norm(pe - pj))
            else:
                l2 = l1
            if l1 <= 1e-6 or l2 <= 1e-6:
                raise ValueError(
                    f"ik['{eid}'] derived non-positive rest length [{l1}, {l2}]; specify explicit 'lengths'."
                )

        return {
            "id": eid,
            "start": start_val,
            "upper": upper,
            "joint": joint,
            "end": end_bone,
            "lengths": [l1, l2],
            "pole": pole,
            "target": target,
            "mirror_x": False,
        }

    for idx, item in enumerate(ik_raw):
        if not isinstance(item, dict):
            raise ValueError(f"ik[{idx}] must be an object.")
        raw_id = item.get("id")
        if not isinstance(raw_id, str) or not raw_id.strip():
            raise ValueError(f"ik[{idx}].id must be a non-empty string.")
        eid = raw_id.strip()
        mirror_x = item.get("mirror_x", False)
        if not isinstance(mirror_x, bool):
            raise ValueError(f"ik['{eid}'].mirror_x must be a boolean.")

        if not mirror_x:
            if eid in seen_ids:
                raise ValueError(f"Duplicate IK id '{eid}'.")
            out.append(_build_entry(item, eid, None, False))
            seen_ids.add(eid)
        elif _has_lateral_suffix(eid):
            side = eid[-2:]
            opp_side = "_r" if side == "_l" else "_l"
            opp_id = _swap_lateral(eid)
            if eid in seen_ids:
                raise ValueError(f"Duplicate IK id '{eid}'.")
            out.append(_build_entry(item, eid, side, False))
            seen_ids.add(eid)
            if opp_id not in raw_ids and opp_id not in seen_ids:
                out.append(_build_entry(item, opp_id, opp_side, True))
                seen_ids.add(opp_id)
        else:
            id_l, id_r = f"{eid}_l", f"{eid}_r"
            if id_l not in raw_ids and id_l not in seen_ids:
                out.append(_build_entry(item, id_l, "_l", False))
                seen_ids.add(id_l)
            if id_r not in raw_ids and id_r not in seen_ids:
                out.append(_build_entry(item, id_r, "_r", True))
                seen_ids.add(id_r)

    return out


def _rot_mat_zyx_f64(rx_deg: float, ry_deg: float, rz_deg: float) -> np.ndarray:
    ax, ay, az = math.radians(rx_deg), math.radians(ry_deg), math.radians(rz_deg)
    cx, sx = math.cos(ax), math.sin(ax)
    cy, sy = math.cos(ay), math.sin(ay)
    cz, sz = math.cos(az), math.sin(az)
    rx = np.array([[1.0, 0.0, 0.0], [0.0, cx, -sx], [0.0, sx, cx]], dtype=np.float64)
    ry = np.array([[cy, 0.0, sy], [0.0, 1.0, 0.0], [-sy, 0.0, cy]], dtype=np.float64)
    rz = np.array([[cz, -sz, 0.0], [sz, cz, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64)
    return rz @ ry @ rx


def _rotation_between_dirs_f64(
    v_from: np.ndarray,
    v_to: np.ndarray,
    bend_normal: np.ndarray | None = None,
) -> np.ndarray:
    """Exact right-handed proper rotation matrix (`det = +1`) mapping `v_from` -> `v_to`."""
    nf = float(np.linalg.norm(v_from))
    nt = float(np.linalg.norm(v_to))
    if nf < 1e-12 or nt < 1e-12:
        return np.eye(3, dtype=np.float64)
    a = v_from / nf
    b = v_to / nt
    c = float(np.clip(np.dot(a, b), -1.0, 1.0))
    if c > 1.0 - 1e-10:
        return np.eye(3, dtype=np.float64)
    if c < -1.0 + 1e-10:
        axis = None
        if bend_normal is not None:
            cand = bend_normal - float(np.dot(bend_normal, a)) * a
            cn = float(np.linalg.norm(cand))
            if cn > 1e-6:
                axis = cand / cn
        if axis is None:
            fb = np.array([0.0, 1.0, 0.0], dtype=np.float64) if abs(a[1]) < 0.9 else np.array([1.0, 0.0, 0.0], dtype=np.float64)
            cand = fb - float(np.dot(fb, a)) * a
            axis = cand / float(np.linalg.norm(cand))
        return 2.0 * np.outer(axis, axis) - np.eye(3, dtype=np.float64)
    v = np.cross(a, b)
    K = np.array(
        [[0.0, -v[2], v[1]], [v[2], 0.0, -v[0]], [-v[1], v[0], 0.0]],
        dtype=np.float64,
    )
    return np.eye(3, dtype=np.float64) + K + (K @ K) / (1.0 + c)


def _extract_bone_override(spec: Any) -> tuple[list[float], list[float]]:
    """Return `(rot_deg[3], pos[3])` supporting both `rot`/`pos` and legacy `rot_x/y/z`/`translate`."""
    if not isinstance(spec, dict):
        return [0.0, 0.0, 0.0], [0.0, 0.0, 0.0]
    if "rot" in spec and isinstance(spec["rot"], (list, tuple)) and len(spec["rot"]) >= 3:
        rot = [float(spec["rot"][0]), float(spec["rot"][1]), float(spec["rot"][2])]
    else:
        rot = [
            float(spec.get("rot_x", 0.0)),
            float(spec.get("rot_y", 0.0)),
            float(spec.get("rot_z", 0.0)),
        ]
    if "pos" in spec and isinstance(spec["pos"], (list, tuple)) and len(spec["pos"]) >= 3:
        pos = [float(spec["pos"][0]), float(spec["pos"][1]), float(spec["pos"][2])]
    elif "translate" in spec and isinstance(spec["translate"], (list, tuple)) and len(spec["translate"]) >= 3:
        pos = [float(spec["translate"][0]), float(spec["translate"][1]), float(spec["translate"][2])]
    else:
        pos = [0.0, 0.0, 0.0]
    return rot, pos


def solve_fk_chain(
    bones_norm: dict[str, dict[str, Any]],
    topo_order: list[str],
    frame_bones: dict[str, Any] | None = None,
    root_bob_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
    *,
    skip_bones: set[str] | None = None,
    only_bones: set[str] | None = None,
    existing_xforms: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]] | None = None,
) -> dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]]:
    """Compute world-space `(R_w, P_b, t_w, is_rot)` per bone with exact zero-gap joint continuity."""
    fb = frame_bones or {}
    bob = np.asarray(root_bob_xyz, dtype=np.float64)
    out: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]] = dict(existing_xforms or {})

    for bname in topo_order:
        if only_bones is not None and bname not in only_bones:
            continue
        if skip_bones is not None and bname in skip_bones:
            continue
        bdef = bones_norm[bname]
        piv = np.asarray(bdef["pivot"], dtype=np.float64)
        base_pos = np.asarray(bdef["pos"], dtype=np.float64)
        base_rot = bdef["rot"]
        ov_rot, ov_pos = _extract_bone_override(fb.get(bname))
        loc_pos = base_pos + np.asarray(ov_pos, dtype=np.float64)
        tot_rot = [base_rot[0] + ov_rot[0], base_rot[1] + ov_rot[1], base_rot[2] + ov_rot[2]]
        has_loc_rot = (abs(tot_rot[0]) + abs(tot_rot[1]) + abs(tot_rot[2])) > 1e-6
        R_loc = _rot_mat_zyx_f64(tot_rot[0], tot_rot[1], tot_rot[2]) if has_loc_rot else np.eye(3, dtype=np.float64)

        par = bdef["parent"]
        if par is None or par not in out:
            R_w = R_loc
            t_w = loc_pos + bob
        else:
            R_p_f32, P_p_f32, t_p_f32, _ = out[par]
            R_p = R_p_f32.astype(np.float64)
            P_p = P_p_f32.astype(np.float64)
            t_p = t_p_f32.astype(np.float64)
            P_c_w = R_p @ (piv - P_p) + P_p + t_p
            if bdef.get("inherit_rot", True):
                R_w = R_p @ R_loc
                t_w = (P_c_w + R_p @ loc_pos) - piv
            else:
                R_w = R_loc
                t_w = (P_c_w + loc_pos) - piv

        is_rot = bool(np.max(np.abs(R_w - np.eye(3, dtype=np.float64))) > 1e-5)
        out[bname] = (
            R_w.astype(np.float32),
            piv.astype(np.float32),
            t_w.astype(np.float32),
            is_rot,
        )
    return out


def solve_two_bone_ik(
    start: list[float] | tuple[float, float, float] | np.ndarray,
    target: list[float] | tuple[float, float, float] | np.ndarray,
    pole: list[float] | tuple[float, float, float] | np.ndarray,
    l1: float,
    l2: float,
    *,
    rest_upper_dir: list[float] | tuple[float, float, float] | np.ndarray | None = None,
) -> dict[str, Any]:
    """Analytic 2-Bone IK solver with distance clamp, degenerate target guard, and parallel pole guard."""
    l1_f = float(l1)
    l2_f = float(l2)
    if not (math.isfinite(l1_f) and math.isfinite(l2_f) and l1_f > 0.0 and l2_f > 0.0):
        raise ValueError(f"solve_two_bone_ik requires finite l1, l2 > 0 (got {l1}, {l2}).")

    A = np.asarray(start, dtype=np.float64).reshape(3)
    T = np.asarray(target, dtype=np.float64).reshape(3)
    P = np.asarray(pole, dtype=np.float64).reshape(3)
    if not (np.all(np.isfinite(A)) and np.all(np.isfinite(T)) and np.all(np.isfinite(P))):
        raise ValueError("solve_two_bone_ik inputs must be finite.")

    vec = T - A
    d_raw = float(np.linalg.norm(vec))
    if d_raw < 1e-6:
        if rest_upper_dir is not None:
            rd = np.asarray(rest_upper_dir, dtype=np.float64).reshape(3)
            rn = float(np.linalg.norm(rd))
            u = (rd / rn) if rn > 1e-6 else np.array([0.0, 0.0, -1.0], dtype=np.float64)
        else:
            u = np.array([0.0, 0.0, -1.0], dtype=np.float64)
    else:
        u = vec / d_raw

    eps = min(1e-4 * (l1_f + l2_f), 0.25 * min(l1_f, l2_f))
    d_min = max(abs(l1_f - l2_f) + eps, eps)
    d_max = max(d_min, (l1_f + l2_f) * (1.0 - 1e-5))
    d = min(max(d_raw, d_min), d_max)

    pole_v = P - A
    perp = pole_v - float(np.dot(pole_v, u)) * u
    pn = float(np.linalg.norm(perp))
    if pn < 1e-5:
        fb = np.array([0.0, 1.0, 0.0], dtype=np.float64) if abs(u[1]) < 0.9 else np.array([1.0, 0.0, 0.0], dtype=np.float64)
        perp = fb - float(np.dot(fb, u)) * u
        pn = float(np.linalg.norm(perp))
    bend = perp / max(pn, 1e-12)

    cos_a = (l1_f * l1_f + d * d - l2_f * l2_f) / (2.0 * l1_f * d)
    cos_a = min(1.0, max(-1.0, cos_a))
    sin_a = math.sqrt(max(0.0, 1.0 - cos_a * cos_a))

    J = A + u * (l1_f * cos_a) + bend * (l1_f * sin_a)
    e_dist = d if d_raw <= (l1_f + l2_f) else (l1_f + l2_f)
    E = A + u * e_dist

    return {
        "start": A,
        "joint": J,
        "end": E,
        "target": T,
        "u": u,
        "bend": bend,
        "d_raw": d_raw,
        "d_clamped": d,
        "clamped": abs(d - d_raw) > 1e-9,
        "cos_a": cos_a,
        "sin_a": sin_a,
        "l1": l1_f,
        "l2": l2_f,
    }


def _collect_descendants(bones_norm: dict[str, dict[str, Any]], root_name: str) -> set[str]:
    children: dict[str, list[str]] = {}
    for bn, bd in bones_norm.items():
        par = bd["parent"]
        if par is not None:
            children.setdefault(par, []).append(bn)
    desc: set[str] = set()
    stack = list(children.get(root_name, []))
    while stack:
        cur = stack.pop()
        if cur in desc:
            continue
        desc.add(cur)
        stack.extend(children.get(cur, []))
    return desc


def solve_frame_rig(
    bones_norm: dict[str, dict[str, Any]],
    topo_order: list[str],
    ik_norm: list[dict[str, Any]],
    frame_bones: dict[str, Any] | None = None,
    frame_ik: dict[str, Any] | None = None,
    root_bob_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
    *,
    snap_voxel_bob: bool = False,
    snap_bones: list[str] | None = None,
) -> dict[str, Any]:
    """Solve hierarchical FK, apply 2-Bone Analytic IK chains, re-propagate descendants, and optionally snap."""
    fb = frame_bones or {}
    fik = frame_ik or {}
    bob = tuple(float(v) for v in root_bob_xyz)
    if snap_voxel_bob:
        bob = (float(round(bob[0])), float(round(bob[1])), float(round(bob[2])))

    xforms = solve_fk_chain(bones_norm, topo_order, fb, bob)
    ik_solved: dict[str, dict[str, Any]] = {}
    ik_driven: set[str] = set()

    for chain in ik_norm:
        cid = chain["id"]
        ov = fik.get(cid) if isinstance(fik.get(cid), dict) else {}

        upper_name = chain["upper"]
        joint_name = chain["joint"]
        end_name = chain["end"]

        start_spec = ov.get("start", chain["start"])
        if isinstance(start_spec, str) and start_spec in xforms:
            _Rs, Ps, ts, _ = xforms[start_spec]
            A = (Ps.astype(np.float64) + ts.astype(np.float64))
        elif isinstance(start_spec, (list, tuple)) and len(start_spec) >= 3:
            A = np.array([float(start_spec[0]), float(start_spec[1]), float(start_spec[2])], dtype=np.float64)
        else:
            _Ru, Pu, tu, _ = xforms[upper_name]
            A = Pu.astype(np.float64) + tu.astype(np.float64)

        tgt_raw = ov.get("target", chain["target"])
        pole_raw = ov.get("pole", chain["pole"])
        len_raw = ov.get("lengths", chain["lengths"])
        T = np.array([float(tgt_raw[0]), float(tgt_raw[1]), float(tgt_raw[2])], dtype=np.float64)
        P = np.array([float(pole_raw[0]), float(pole_raw[1]), float(pole_raw[2])], dtype=np.float64)
        l1, l2 = float(len_raw[0]), float(len_raw[1])

        P_upper = np.asarray(bones_norm[upper_name]["pivot"], dtype=np.float64)
        P_joint = np.asarray(bones_norm[joint_name]["pivot"], dtype=np.float64)
        rest_up_dir = P_joint - P_upper
        if end_name is not None and end_name in bones_norm:
            P_end = np.asarray(bones_norm[end_name]["pivot"], dtype=np.float64)
            rest_lo_dir = P_end - P_joint
        else:
            rest_lo_dir = rest_up_dir

        sol = solve_two_bone_ik(A, T, P, l1, l2, rest_upper_dir=rest_up_dir)
        J = sol["joint"]
        E = sol["end"]
        bend_normal = np.cross(sol["u"], sol["bend"])
        dir_up = J - A
        dir_lo = E - J

        R_up = _rotation_between_dirs_f64(rest_up_dir, dir_up, bend_normal)
        R_lo = _rotation_between_dirs_f64(rest_lo_dir, dir_lo, bend_normal)
        t_up = A - P_upper
        t_lo = J - P_joint

        xforms[upper_name] = (
            R_up.astype(np.float32),
            P_upper.astype(np.float32),
            t_up.astype(np.float32),
            bool(np.max(np.abs(R_up - np.eye(3, dtype=np.float64))) > 1e-5),
        )
        xforms[joint_name] = (
            R_lo.astype(np.float32),
            P_joint.astype(np.float32),
            t_lo.astype(np.float32),
            bool(np.max(np.abs(R_lo - np.eye(3, dtype=np.float64))) > 1e-5),
        )
        ik_driven.add(upper_name)
        ik_driven.add(joint_name)

        # Re-propagate FK to all strict descendants of upper_name (excluding joint_name)
        desc = _collect_descendants(bones_norm, upper_name) | _collect_descendants(bones_norm, joint_name)
        desc.discard(upper_name)
        desc.discard(joint_name)
        if desc:
            xforms = solve_fk_chain(
                bones_norm,
                topo_order,
                fb,
                bob,
                only_bones=desc,
                existing_xforms=xforms,
            )

        ik_solved[cid] = {
            "start": [float(A[0]), float(A[1]), float(A[2])],
            "joint": [float(J[0]), float(J[1]), float(J[2])],
            "end": [float(E[0]), float(E[1]), float(E[2])],
            "target": [float(T[0]), float(T[1]), float(T[2])],
            "clamped": bool(sol["clamped"]),
        }

    if snap_voxel_bob:
        snap_set = set(snap_bones) if snap_bones is not None else (set(xforms.keys()) - ik_driven)
        for bn in snap_set:
            if bn not in xforms:
                continue
            Rw, Pb, tw, is_r = xforms[bn]
            xforms[bn] = (Rw, Pb, np.round(tw).astype(np.float32), is_r)

    bone_world_pos: dict[str, list[float]] = {}
    for bn, (_Rw, Pb, tw, _is_r) in xforms.items():
        wp = Pb + tw
        bone_world_pos[bn] = [float(wp[0]), float(wp[1]), float(wp[2])]

    return {
        "xforms": xforms,
        "bone_world_pos": bone_world_pos,
        "ik_solved": ik_solved,
        "ik_driven_bones": sorted(ik_driven),
        "bob_xyz": bob,
    }


def _apply_ease(u: float, ease: str) -> float:
    u_c = _fn_clamp(float(u), 0.0, 1.0)
    if ease == "in":
        return u_c * u_c
    if ease == "out":
        return 1.0 - (1.0 - u_c) * (1.0 - u_c)
    if ease == "inout":
        return u_c * u_c * (3.0 - 2.0 * u_c)
    return u_c


def _eval_value_recursive(val: Any, env: dict[str, float]) -> Any:
    if isinstance(val, str):
        return eval_safe_expr(val, env)
    if isinstance(val, bool) or val is None:
        return val
    if isinstance(val, (int, float, np.number)):
        return _check_result(float(val), "value")
    if isinstance(val, list):
        return [_eval_value_recursive(v, env) for v in val]
    if isinstance(val, dict):
        return {k: _eval_value_recursive(v, env) for k, v in val.items()}
    return val


def _eval_ik_map(ik_raw: Any, env: dict[str, float]) -> dict[str, Any]:
    if not isinstance(ik_raw, dict):
        return {}
    out: dict[str, Any] = {}
    for cid, cspec in ik_raw.items():
        if not isinstance(cspec, dict):
            out[cid] = cspec
            continue
        entry: dict[str, Any] = {}
        for k, v in cspec.items():
            if k == "start" and isinstance(v, str):
                entry[k] = v.strip()
            else:
                entry[k] = _eval_value_recursive(v, env)
        out[cid] = entry
    return out


def _contains_str_value(val: Any) -> bool:
    if isinstance(val, str):
        return True
    if isinstance(val, list):
        return any(_contains_str_value(v) for v in val)
    if isinstance(val, dict):
        return any(_contains_str_value(v) for v in val.values())
    return False


def _validate_scalar_or_expr(
    val: Any,
    allowed_names: set[str],
    label: str,
    errors: list[str],
    *,
    allow_expr: bool = True,
    positive: bool = False,
) -> None:
    if isinstance(val, bool):
        errors.append(f"{label}: boolean value {val!r} is not allowed.")
        return
    if isinstance(val, str):
        if not allow_expr:
            errors.append(f"{label}: must be a finite number (got string {val!r}).")
            return
        try:
            validate_safe_expr(val, allowed_names=allowed_names)
        except ValueError as exc:
            errors.append(f"{label}: {exc}")
        return
    if isinstance(val, (int, float, np.number)):
        f = float(val)
        if not math.isfinite(f):
            errors.append(f"{label}: non-finite number {val!r}.")
        elif positive and f <= 0.0:
            errors.append(f"{label}: must be > 0 (got {f}).")
        return
    errors.append(f"{label}: expected finite number{' or expression' if allow_expr else ''} (got {val!r}).")


def _validate_vec_n_or_expr(
    val: Any,
    length: int,
    allowed_names: set[str],
    label: str,
    errors: list[str],
    *,
    allow_expr: bool = True,
    positive: bool = False,
) -> None:
    if not isinstance(val, (list, tuple)) or len(val) != length:
        errors.append(f"{label}: must be an array of {length} values (got {val!r}).")
        return
    for i, item in enumerate(val):
        _validate_scalar_or_expr(
            item, allowed_names, f"{label}[{i}]", errors, allow_expr=allow_expr, positive=positive
        )


def _validate_pose_fields(
    pose: dict[str, Any],
    allowed_names: set[str],
    label: str,
    errors: list[str],
    *,
    allow_expr: bool = True,
    bones_norm: dict[str, dict[str, Any]] | None = None,
) -> None:
    if "hip_bob_z" in pose and pose["hip_bob_z"] is not None:
        _validate_scalar_or_expr(
            pose["hip_bob_z"], allowed_names, f"{label}.hip_bob_z", errors, allow_expr=allow_expr
        )
    if "bob_xyz" in pose and pose["bob_xyz"] is not None:
        _validate_vec_n_or_expr(
            pose["bob_xyz"], 3, allowed_names, f"{label}.bob_xyz", errors, allow_expr=allow_expr
        )
    if "bones" in pose and pose["bones"] is not None:
        bones_map = pose["bones"]
        if not isinstance(bones_map, dict):
            errors.append(f"{label}.bones must be an object.")
        else:
            for bn, bspec in bones_map.items():
                bl = f"{label}.bones.{bn}"
                if not isinstance(bspec, dict):
                    errors.append(f"{bl} must be an object.")
                    continue
                if "rot" in bspec and bspec["rot"] is not None:
                    _validate_vec_n_or_expr(bspec["rot"], 3, allowed_names, f"{bl}.rot", errors, allow_expr=allow_expr)
                for pkey in ("pos", "translate"):
                    if pkey in bspec and bspec[pkey] is not None:
                        _validate_vec_n_or_expr(
                            bspec[pkey], 3, allowed_names, f"{bl}.{pkey}", errors, allow_expr=allow_expr
                        )
                for rkey in ("rot_x", "rot_y", "rot_z"):
                    if rkey in bspec and bspec[rkey] is not None:
                        _validate_scalar_or_expr(
                            bspec[rkey], allowed_names, f"{bl}.{rkey}", errors, allow_expr=allow_expr
                        )
                if "pivot" in bspec and bspec["pivot"] is not None:
                    _validate_vec_n_or_expr(
                        bspec["pivot"], 3, allowed_names, f"{bl}.pivot", errors, allow_expr=False
                    )
    if "ik" in pose and pose["ik"] is not None:
        ik_map = pose["ik"]
        if not isinstance(ik_map, dict):
            errors.append(f"{label}.ik must be an object.")
        else:
            for cid, cspec in ik_map.items():
                il = f"{label}.ik.{cid}"
                if not isinstance(cspec, dict):
                    errors.append(f"{il} must be an object.")
                    continue
                for vkey in ("target", "pole"):
                    if vkey in cspec and cspec[vkey] is not None:
                        _validate_vec_n_or_expr(
                            cspec[vkey], 3, allowed_names, f"{il}.{vkey}", errors, allow_expr=allow_expr
                        )
                if "start" in cspec and cspec["start"] is not None:
                    st = cspec["start"]
                    if isinstance(st, str):
                        ss = st.strip()
                        if not ss:
                            errors.append(f"{il}.start bone name must be non-empty.")
                        elif bones_norm and ss not in bones_norm:
                            errors.append(f"{il}.start bone '{ss}' not found in bones.")
                    else:
                        _validate_vec_n_or_expr(
                            st, 3, allowed_names, f"{il}.start", errors, allow_expr=allow_expr
                        )
                if "lengths" in cspec and cspec["lengths"] is not None:
                    _validate_vec_n_or_expr(
                        cspec["lengths"],
                        2,
                        allowed_names,
                        f"{il}.lengths",
                        errors,
                        allow_expr=allow_expr,
                        positive=True,
                    )


def _lerp_num(a: float, b: float, u: float) -> float:
    return float(a) + (float(b) - float(a)) * float(u)


def _lerp_vec(a: list[float], b: list[float], u: float) -> list[float]:
    n = min(len(a), len(b))
    return [_lerp_num(a[i], b[i], u) for i in range(n)]


def _normalize_pose(pose: dict[str, Any] | None) -> dict[str, Any]:
    p = pose if isinstance(pose, dict) else {}
    hbz = float(p.get("hip_bob_z", 0.0)) if _is_finite_num(p.get("hip_bob_z", 0.0)) else 0.0
    bob_raw = p.get("bob_xyz")
    if isinstance(bob_raw, (list, tuple)) and len(bob_raw) >= 3:
        bob = [float(bob_raw[0]), float(bob_raw[1]), float(bob_raw[2])]
    else:
        bob = [0.0, 0.0, hbz]
    return {
        "bob_xyz": bob,
        "bones": copy.deepcopy(p.get("bones") or {}),
        "ik": copy.deepcopy(p.get("ik") or {}),
    }


def _interpolate_pose(p0: dict[str, Any], p1: dict[str, Any], u: float) -> dict[str, Any]:
    bob = _lerp_vec(p0["bob_xyz"], p1["bob_xyz"], u)
    bones_out: dict[str, dict[str, Any]] = {}
    all_bones = set(p0["bones"].keys()) | set(p1["bones"].keys())
    for bn in all_bones:
        r0, t0 = _extract_bone_override(p0["bones"].get(bn))
        r1, t1 = _extract_bone_override(p1["bones"].get(bn))
        bones_out[bn] = {
            "rot": _lerp_vec(r0, r1, u),
            "pos": _lerp_vec(t0, t1, u),
        }
    ik_out: dict[str, dict[str, Any]] = {}
    all_ik = set(p0["ik"].keys()) | set(p1["ik"].keys())
    for cid in all_ik:
        d0 = p0["ik"].get(cid) if isinstance(p0["ik"].get(cid), dict) else {}
        d1 = p1["ik"].get(cid) if isinstance(p1["ik"].get(cid), dict) else {}
        entry: dict[str, Any] = {}
        for k in ("target", "pole", "start", "lengths"):
            v0, v1 = d0.get(k), d1.get(k)
            if isinstance(v0, (list, tuple)) and isinstance(v1, (list, tuple)) and len(v0) == len(v1):
                entry[k] = _lerp_vec([float(x) for x in v0], [float(x) for x in v1], u)
            elif v0 is not None:
                entry[k] = copy.deepcopy(v0)
            elif v1 is not None:
                entry[k] = copy.deepcopy(v1)
        ik_out[cid] = entry
    return {"bob_xyz": bob, "bones": bones_out, "ik": ik_out}


def has_rig_spec_features(spec: dict[str, Any]) -> bool:
    """Return True iff `spec` uses any I1 rig/expression/keys/snap feature."""
    if not isinstance(spec, dict):
        return False
    if spec.get("bones") is not None or spec.get("ik") is not None:
        return True
    if spec.get("snap_voxel_bob") is not None or spec.get("snap_bones") is not None:
        return True
    for clip in spec.get("clips") or []:
        if not isinstance(clip, dict):
            continue
        if (
            clip.get("channels") is not None
            or clip.get("keys") is not None
            or clip.get("events") is not None
            or clip.get("durations_ms") is not None
            or clip.get("snap_voxel_bob") is not None
            or clip.get("snap_bones") is not None
        ):
            return True
        fr = clip.get("frames")
        if isinstance(fr, int) and not isinstance(fr, bool):
            return True
        if isinstance(fr, list):
            for kf in fr:
                if not isinstance(kf, dict):
                    continue
                if kf.get("ik") is not None or kf.get("events") is not None or kf.get("duration_ms") is not None:
                    return True
                if _contains_str_value(kf.get("hip_bob_z")) or _contains_str_value(kf.get("bob_xyz")):
                    return True
                for bspec in (kf.get("bones") or {}).values():
                    if isinstance(bspec, dict):
                        if "rot" in bspec or "pos" in bspec or _contains_str_value(bspec):
                            return True
    return False


def validate_bones_and_ik(spec: dict[str, Any]) -> tuple[list[str], list[str]]:
    """Validate `bones`, `ik`, `snap_voxel_bob`, `snap_bones`, `channels`, `keys`, and expressions."""
    errors: list[str] = []
    warnings: list[str] = []
    if not isinstance(spec, dict):
        return errors, warnings

    bones_norm: dict[str, dict[str, Any]] = {}
    bones_raw = spec.get("bones")
    if bones_raw is not None:
        try:
            bones_norm, _topo = normalize_bone_skeleton(bones_raw)
        except ValueError as exc:
            errors.append(str(exc))

    ik_raw = spec.get("ik")
    if ik_raw is not None:
        if not bones_norm and not errors:
            errors.append("'ik' requires 'bones' to be defined.")
        elif bones_norm:
            try:
                normalize_ik_list(ik_raw, bones_norm, bones_raw)
            except ValueError as exc:
                errors.append(str(exc))

    if "snap_voxel_bob" in spec and spec["snap_voxel_bob"] is not None:
        if not isinstance(spec["snap_voxel_bob"], bool):
            errors.append("Spec 'snap_voxel_bob' must be a boolean.")
    if "snap_bones" in spec and spec["snap_bones"] is not None:
        sb = spec["snap_bones"]
        if not isinstance(sb, list) or not all(isinstance(x, str) and x.strip() for x in sb):
            errors.append("Spec 'snap_bones' must be an array of non-empty bone name strings.")

    total_frames = 0
    clips = spec.get("clips")
    if isinstance(clips, list):
        for ci, clip in enumerate(clips):
            if not isinstance(clip, dict):
                continue
            clabel = f"clips[{ci}]"
            if "snap_voxel_bob" in clip and clip["snap_voxel_bob"] is not None:
                if not isinstance(clip["snap_voxel_bob"], bool):
                    errors.append(f"{clabel}.snap_voxel_bob must be a boolean.")
            if "snap_bones" in clip and clip["snap_bones"] is not None:
                sb = clip["snap_bones"]
                if not isinstance(sb, list) or not all(isinstance(x, str) and x.strip() for x in sb):
                    errors.append(f"{clabel}.snap_bones must be an array of non-empty bone name strings.")

            allowed_names = {"f", "n", "t", "p"}
            channels = clip.get("channels")
            if channels is not None:
                if not isinstance(channels, dict):
                    errors.append(f"{clabel}.channels must be an object mapping channel names to expressions.")
                else:
                    for ch_name, ch_expr in channels.items():
                        if not isinstance(ch_name, str) or not ch_name.strip():
                            errors.append(f"{clabel}.channels contains invalid channel name {ch_name!r}.")
                            continue
                        if not ch_name.isidentifier() or ch_name.startswith("__") or ch_name.endswith("__") or ch_name in _SAFE_FUNCS or ch_name in _BUILTINS_CONSTS:
                            errors.append(f"{clabel}.channels['{ch_name}'] uses an invalid or reserved name.")
                            continue
                        _validate_scalar_or_expr(
                            ch_expr, allowed_names, f"{clabel}.channels['{ch_name}']", errors, allow_expr=True
                        )
                        allowed_names.add(ch_name)

            durations = clip.get("durations_ms")
            if durations is not None:
                if not isinstance(durations, list) or not all(_is_finite_num(d) and float(d) > 0.0 for d in durations):
                    errors.append(f"{clabel}.durations_ms must be an array of positive finite numbers.")

            events = clip.get("events")
            if events is not None:
                if not isinstance(events, dict):
                    errors.append(f"{clabel}.events must be an object mapping frame indices to string arrays.")
                else:
                    for ek, ev in events.items():
                        if not str(ek).isdigit():
                            errors.append(f"{clabel}.events key {ek!r} must be a non-negative integer string.")
                        if not isinstance(ev, list) or not all(isinstance(s, str) for s in ev):
                            errors.append(f"{clabel}.events['{ek}'] must be an array of strings.")

            keys = clip.get("keys")
            frames_field = clip.get("frames")
            if keys is not None:
                if not isinstance(keys, list) or len(keys) == 0:
                    errors.append(f"{clabel}.keys must be a non-empty array of keyframe objects.")
                else:
                    clip_f_cnt = 0
                    for ki, kd in enumerate(keys):
                        kl = f"{clabel}.keys[{ki}]"
                        if not isinstance(kd, dict):
                            errors.append(f"{kl} must be an object.")
                            continue
                        if "pose" in kd and kd["pose"] is not None:
                            if not isinstance(kd["pose"], dict):
                                errors.append(f"{kl}.pose must be an object.")
                            else:
                                _validate_pose_fields(kd["pose"], set(), f"{kl}.pose", errors, allow_expr=False, bones_norm=bones_norm)
                        tween = kd.get("tween", 0)
                        if isinstance(tween, bool) or not isinstance(tween, (int, np.integer)) or int(tween) < 0 or int(tween) > MAX_TWEEN:
                            errors.append(f"{kl}.tween must be an integer in [0..{MAX_TWEEN}] (got {tween!r}).")
                            tween_i = 0
                        else:
                            tween_i = int(tween)
                        ease = str(kd.get("ease", "linear")).strip().lower()
                        if ease not in ALLOWED_EASES:
                            errors.append(f"{kl}.ease '{ease}' invalid; expected one of {sorted(ALLOWED_EASES)}.")
                        if "duration_ms" in kd and kd["duration_ms"] is not None:
                            if not _is_finite_num(kd["duration_ms"]) or float(kd["duration_ms"]) <= 0.0:
                                errors.append(f"{kl}.duration_ms must be a positive finite number.")
                        if "events" in kd and kd["events"] is not None:
                            if not isinstance(kd["events"], list) or not all(isinstance(s, str) for s in kd["events"]):
                                errors.append(f"{kl}.events must be an array of strings.")
                        clip_f_cnt += 1 + tween_i
                    total_frames += clip_f_cnt
            elif isinstance(frames_field, int) and not isinstance(frames_field, bool):
                if frames_field < 1 or frames_field > MAX_ANIM_FRAMES:
                    errors.append(f"{clabel}.frames integer must be in [1..{MAX_ANIM_FRAMES}] (got {frames_field}).")
                else:
                    total_frames += frames_field
                _validate_pose_fields(clip, allowed_names, clabel, errors, allow_expr=True, bones_norm=bones_norm)
            elif isinstance(frames_field, list):
                total_frames += len(frames_field)
                for fi, kf in enumerate(frames_field):
                    if isinstance(kf, dict):
                        _validate_pose_fields(kf, allowed_names, f"{clabel}.frames[{fi}]", errors, allow_expr=True, bones_norm=bones_norm)
                        if "duration_ms" in kf and kf["duration_ms"] is not None:
                            if not _is_finite_num(kf["duration_ms"]) or float(kf["duration_ms"]) <= 0.0:
                                errors.append(f"{clabel}.frames[{fi}].duration_ms must be a positive finite number.")

        if total_frames > MAX_ANIM_FRAMES:
            errors.append(
                f"Total expanded animation frames ({total_frames}) exceeds MAX_ANIM_FRAMES ({MAX_ANIM_FRAMES})."
            )

    return errors, warnings


def expand_clips_with_rig(spec: dict[str, Any]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Expand all clips (legacy `frames[]`, expression/channel cyclic `frames: int`, Pose-to-Pose `keys[]`).

    Returns `(flat_frames, clips_meta)`.
    """
    raw_clips = [c for c in (spec.get("clips") or []) if isinstance(c, dict)]
    root_snap = bool(spec.get("snap_voxel_bob", False))
    root_snap_bones = list(spec["snap_bones"]) if isinstance(spec.get("snap_bones"), list) else None

    flat_frames: list[dict[str, Any]] = []
    clips_meta: list[dict[str, Any]] = []
    cursor = 0

    for c in raw_clips:
        cid = str(c.get("id", c.get("name", f"clip_{len(clips_meta)}")))
        fps = float(c.get("fps", 10.0))
        loop = bool(c.get("loop", True))
        shadow_stride = max(1, int(c.get("shadow_stride", 1)))
        default_dur_ms = 1000.0 / max(1e-6, fps)
        c_target_part = str(c.get("part_id", "") or "").strip()
        c_snap = bool(c.get("snap_voxel_bob", root_snap))
        c_snap_bones = list(c["snap_bones"]) if isinstance(c.get("snap_bones"), list) else root_snap_bones
        c_channels = c.get("channels") if isinstance(c.get("channels"), dict) else {}
        c_events_map = c.get("events") if isinstance(c.get("events"), dict) else {}
        c_durs = c.get("durations_ms") if isinstance(c.get("durations_ms"), list) else None

        clip_expanded: list[dict[str, Any]] = []
        clip_durs: list[float] = []
        clip_events: dict[str, list[str]] = {}

        if isinstance(c.get("keys"), list) and len(c["keys"]) > 0:
            keys_list = [k for k in c["keys"] if isinstance(k, dict)]
            nk = len(keys_list)
            for ki, kd in enumerate(keys_list):
                tween = int(kd.get("tween", 0))
                ease = str(kd.get("ease", "linear")).strip().lower()
                if ease not in ALLOWED_EASES:
                    ease = "linear"
                seg_dur = float(kd.get("duration_ms", default_dur_ms))
                seg_n = 1 + tween
                per_dur = seg_dur / float(seg_n)
                p0 = _normalize_pose(kd.get("pose"))
                k_events = [str(e) for e in (kd.get("events") or [])]

                f_idx_local = len(clip_expanded)
                if k_events:
                    clip_events[str(f_idx_local)] = k_events
                clip_expanded.append(
                    {
                        "bones": p0["bones"],
                        "ik": p0["ik"],
                        "bob_xyz": (p0["bob_xyz"][0], p0["bob_xyz"][1], p0["bob_xyz"][2]),
                        "duration_ms": per_dur,
                        "events": k_events,
                        "attach_deltas": {},
                        "socket_deltas": {},
                        "snap_voxel_bob": c_snap,
                        "snap_bones": c_snap_bones,
                        "part_id": c_target_part,
                    }
                )
                clip_durs.append(per_dur)

                if tween > 0 and nk > 0:
                    next_i = (ki + 1) % nk if loop else min(ki + 1, nk - 1)
                    p1 = _normalize_pose(keys_list[next_i].get("pose"))
                    for j in range(1, tween + 1):
                        u = _apply_ease(float(j) / float(tween + 1), ease)
                        pi_pose = _interpolate_pose(p0, p1, u)
                        clip_expanded.append(
                            {
                                "bones": pi_pose["bones"],
                                "ik": pi_pose["ik"],
                                "bob_xyz": (pi_pose["bob_xyz"][0], pi_pose["bob_xyz"][1], pi_pose["bob_xyz"][2]),
                                "duration_ms": per_dur,
                                "events": [],
                                "attach_deltas": {},
                                "socket_deltas": {},
                                "snap_voxel_bob": c_snap,
                                "snap_bones": c_snap_bones,
                                "part_id": c_target_part,
                            }
                        )
                        clip_durs.append(per_dur)

        elif isinstance(c.get("frames"), int) and not isinstance(c.get("frames"), bool):
            n_frames = int(c["frames"])
            if n_frames < 1 or n_frames > MAX_ANIM_FRAMES:
                raise ValueError(f"Clip '{cid}' frames count {n_frames} out of [1..{MAX_ANIM_FRAMES}].")
            for fi in range(n_frames):
                t_val = (float(fi) / float(n_frames)) if loop else (float(fi) / float(max(1, n_frames - 1)))
                env: dict[str, float] = {
                    "f": float(fi),
                    "n": float(n_frames),
                    "t": t_val,
                    "p": 2.0 * math.pi * t_val,
                    "pi": math.pi,
                    "tau": math.tau,
                }
                for ch_name, ch_expr in c_channels.items():
                    env[str(ch_name)] = eval_safe_expr(ch_expr, env)

                hbz = float(eval_safe_expr(c["hip_bob_z"], env)) if "hip_bob_z" in c and c["hip_bob_z"] is not None else 0.0
                if "bob_xyz" in c and c["bob_xyz"] is not None:
                    b_ev = _eval_value_recursive(c["bob_xyz"], env)
                    bob = (float(b_ev[0]), float(b_ev[1]), float(b_ev[2]))
                else:
                    bob = (0.0, 0.0, hbz)

                fbones = _eval_value_recursive(c.get("bones") or {}, env)
                fik = _eval_ik_map(c.get("ik") or {}, env)
                f_dur = float(c_durs[fi]) if (c_durs is not None and fi < len(c_durs)) else default_dur_ms
                f_ev = [str(e) for e in (c_events_map.get(str(fi)) or [])]
                if f_ev:
                    clip_events[str(fi)] = f_ev
                clip_expanded.append(
                    {
                        "bones": fbones,
                        "ik": fik,
                        "bob_xyz": bob,
                        "duration_ms": f_dur,
                        "events": f_ev,
                        "attach_deltas": {},
                        "socket_deltas": {},
                        "snap_voxel_bob": c_snap,
                        "snap_bones": c_snap_bones,
                        "part_id": c_target_part,
                    }
                )
                clip_durs.append(f_dur)

        else:
            c_frames = list(c.get("frames") or [])
            n_frames = len(c_frames)
            if n_frames == 0:
                continue
            for fi, kf in enumerate(c_frames):
                kf_d = kf if isinstance(kf, dict) else {}
                t_val = (float(fi) / float(n_frames)) if loop else (float(fi) / float(max(1, n_frames - 1)))
                env = {
                    "f": float(fi),
                    "n": float(n_frames),
                    "t": t_val,
                    "p": 2.0 * math.pi * t_val,
                    "pi": math.pi,
                    "tau": math.tau,
                }
                for ch_name, ch_expr in c_channels.items():
                    env[str(ch_name)] = eval_safe_expr(ch_expr, env)

                hbz = float(eval_safe_expr(kf_d.get("hip_bob_z", 0.0), env))
                if "bob_xyz" in kf_d and kf_d["bob_xyz"] is not None:
                    b_ev = _eval_value_recursive(kf_d["bob_xyz"], env)
                    bob = (float(b_ev[0]), float(b_ev[1]), float(b_ev[2]))
                else:
                    bob = (0.0, 0.0, hbz)

                fbones = _eval_value_recursive(kf_d.get("bones") or {}, env)
                fik = _eval_ik_map(kf_d.get("ik") or {}, env)
                f_dur = float(
                    kf_d["duration_ms"]
                    if kf_d.get("duration_ms") is not None
                    else (c_durs[fi] if (c_durs is not None and fi < len(c_durs)) else default_dur_ms)
                )
                f_ev = [str(e) for e in (kf_d.get("events") or c_events_map.get(str(fi)) or [])]
                if f_ev:
                    clip_events[str(fi)] = f_ev
                clip_expanded.append(
                    {
                        "bones": fbones,
                        "ik": fik,
                        "bob_xyz": bob,
                        "duration_ms": f_dur,
                        "events": f_ev,
                        "attach_deltas": dict(kf_d.get("attach_deltas") or {}),
                        "socket_deltas": dict(kf_d.get("socket_deltas") or {}),
                        "snap_voxel_bob": c_snap,
                        "snap_bones": c_snap_bones,
                        "part_id": str(kf_d.get("part_id", c_target_part) or "").strip(),
                    }
                )
                clip_durs.append(f_dur)

        if not clip_expanded:
            continue
        if cursor + len(clip_expanded) > MAX_ANIM_FRAMES:
            raise ValueError(
                f"Total expanded animation frames ({cursor + len(clip_expanded)}) exceeds MAX_ANIM_FRAMES ({MAX_ANIM_FRAMES})."
            )
        clips_meta.append(
            {
                "id": cid,
                "start": cursor,
                "count": len(clip_expanded),
                "fps": fps,
                "loop": loop,
                "shadow_stride": shadow_stride,
                "durations_ms": clip_durs,
                "events": clip_events,
                "snap_voxel_bob": c_snap,
            }
        )
        flat_frames.extend(clip_expanded)
        cursor += len(clip_expanded)

    return flat_frames, clips_meta
