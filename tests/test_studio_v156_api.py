"""Batch P3 (`v1.5.6-s3`) Web Studio Backend API & Fortification #4 Tests.

Uses stdlib `unittest.IsolatedAsyncioTestCase` with raw ASGI scope + mocks
(zero `pytest`, zero `httpx`).
"""

from __future__ import annotations

import asyncio
import json
import shutil
import sys
import unittest
from pathlib import Path
from typing import Any
from unittest.mock import patch

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server

ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
VANGUARD_SPEC_DIR = REPO_ROOT / "adapters" / "godot" / "rts_template" / "data" / "specs" / "vanguard"


def _build_multipart(
    fields: dict[str, str] | None = None,
    files: dict[str, tuple[str, bytes, str]] | None = None,
    boundary: str = "----VoxelStackBoundaryV156",
) -> tuple[bytes, list[tuple[bytes, bytes]]]:
    chunks: list[bytes] = []
    b_bytes = boundary.encode("ascii")

    for name, val in (fields or {}).items():
        chunks.append(b"--" + b_bytes + b"\r\n")
        chunks.append(f'Content-Disposition: form-data; name="{name}"\r\n\r\n'.encode("utf-8"))
        chunks.append(str(val).encode("utf-8") + b"\r\n")

    for name, (filename, data, ctype) in (files or {}).items():
        chunks.append(b"--" + b_bytes + b"\r\n")
        chunks.append(
            f'Content-Disposition: form-data; name="{name}"; filename="{filename}"\r\n'.encode("utf-8")
        )
        chunks.append(f"Content-Type: {ctype}\r\n\r\n".encode("utf-8"))
        chunks.append(data + b"\r\n")

    chunks.append(b"--" + b_bytes + b"--\r\n")
    body = b"".join(chunks)
    headers = [
        (b"content-type", f"multipart/form-data; boundary={boundary}".encode("ascii")),
        (b"content-length", str(len(body)).encode("ascii")),
    ]
    return body, headers


async def _asgi_call(
    app: Any,
    method: str,
    path: str,
    body: bytes = b"",
    headers: list[tuple[bytes, bytes]] | None = None,
    query_string: bytes = b"",
) -> tuple[int, dict[str, str], bytes]:
    raw_headers = [(k.lower(), v) for (k, v) in (headers or [])]
    scope = {
        "type": "http",
        "asgi": {"version": "3.0", "spec_version": "2.3"},
        "http_version": "1.1",
        "method": method.upper(),
        "scheme": "http",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": query_string,
        "root_path": "",
        "headers": raw_headers,
        "client": ("127.0.0.1", 51560),
        "server": ("127.0.0.1", 8765),
    }

    sent_body = False
    response_done = asyncio.Event()

    async def receive() -> dict[str, Any]:
        nonlocal sent_body
        if not sent_body:
            sent_body = True
            return {"type": "http.request", "body": body, "more_body": False}
        await response_done.wait()
        return {"type": "http.disconnect"}

    status_code = 500
    resp_headers: dict[str, str] = {}
    resp_chunks: list[bytes] = []

    async def send(message: dict[str, Any]) -> None:
        nonlocal status_code, resp_headers
        mtype = message.get("type")
        if mtype == "http.response.start":
            status_code = int(message["status"])
            resp_headers = {
                k.decode("latin-1").lower(): v.decode("latin-1")
                for k, v in message.get("headers", [])
            }
        elif mtype == "http.response.body":
            resp_chunks.append(message.get("body", b""))
            if not message.get("more_body", False):
                response_done.set()

    await app(scope, receive, send)
    response_done.set()
    return status_code, resp_headers, b"".join(resp_chunks)


async def _asgi_json(
    app: Any,
    method: str,
    path: str,
    payload: dict[str, Any] | None = None,
    query_string: bytes = b"",
) -> tuple[int, dict[str, Any]]:
    body = json.dumps(payload).encode("utf-8") if payload is not None else b""
    hdrs = [(b"content-type", b"application/json")] if payload is not None else []
    status, _rh, raw = await _asgi_call(
        app, method, path, body=body, headers=hdrs, query_string=query_string
    )
    return status, json.loads(raw.decode("utf-8"))


class _FakeSubprocess:
    def __init__(self, stdout: bytes = b"", stderr: bytes = b"", returncode: int | None = 0) -> None:
        self._stdout = stdout
        self._stderr = stderr
        self.returncode: int | None = returncode
        self.killed = False
        self.waited = False

    async def communicate(self) -> tuple[bytes, bytes]:
        return self._stdout, self._stderr

    def kill(self) -> None:
        self.killed = True
        self.returncode = -9

    async def wait(self) -> int:
        self.waited = True
        if self.returncode is None:
            self.returncode = -9
        return self.returncode


def _minimal_ply_spec(asset_id: str = "test_ply_bunker") -> dict[str, Any]:
    return {
        "schema": "vsply/1",
        "asset_id": asset_id,
        "solid_interior": True,
        "legend": {
            ".": None,
            "S": {"color": "#7b8490", "material_id": 0},
            "T": {"color": "#3dadea", "material_id": 1, "team": 1.0},
            "G": {"color": "#55f0ff", "material_id": 15, "emissive": 0.9},
        },
        "parts": [
            {
                "id": "body",
                "parent_id": None,
                "layers": [
                    {
                        "op": "ascii_grid",
                        "extrude": 6,
                        "grid": [
                            "SSSSSSSSSS",
                            "STTTGGTTTS",
                            "STSSSSSSTS",
                            "STSSSSSSTS",
                            "STSSSSSSTS",
                            "STSSSSSSTS",
                            "STTTGGTTTS",
                            "SSSSSSSSSS",
                        ],
                    },
                    {
                        "op": "ascii_grid",
                        "extrude": 3,
                        "taper": 1,
                        "grid": [
                            "SSSSSSSSSS",
                            "SSSTTTTSSS",
                            "SSSTTTTSSS",
                            "SSSSSSSSSS",
                            "SSSSSSSSSS",
                            "SSSTTTTSSS",
                            "SSSTTTTSSS",
                            "SSSSSSSSSS",
                        ],
                    },
                ],
            }
        ],
    }


class TestStudioV156Api(unittest.IsolatedAsyncioTestCase):
    _pre_exports: set[str] = set()

    @classmethod
    def setUpClass(cls) -> None:
        exp = REPO_ROOT / "exports"
        cls._pre_exports = {p.name for p in exp.iterdir()} if exp.is_dir() else set()

    @classmethod
    def tearDownClass(cls) -> None:
        exp = REPO_ROOT / "exports"
        if exp.is_dir():
            for p in exp.iterdir():
                if p.name not in cls._pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    async def test_01_ply_build(self) -> None:
        spec = _minimal_ply_spec("v156_ply_build_ok")
        st, res = await _asgi_json(server.app, "POST", "/api/v2/ply/build", {"spec": spec})
        self.assertEqual(st, 200, res)
        self.assertTrue(res["ok"])
        self.assertEqual(res["schema"], "vsply/1")
        self.assertTrue(Path(res["vsvox_path"]).is_file())
        self.assertTrue(res["preview_png_b64"].startswith("data:image/png;base64,"))
        self.assertGreater(res["bytes"], 64)

        bad_spec = {"schema": "vsply/1", "asset_id": "bad_ply", "parts": []}
        st_bad, _ = await _asgi_json(server.app, "POST", "/api/v2/ply/build", {"spec": bad_spec})
        self.assertEqual(st_bad, 400)

    async def test_02_llm_author_check_strip_and_repair_hints(self) -> None:
        # 1) vsply/1 spec input
        spec = _minimal_ply_spec("v156_ac_ply")
        st, res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/llm/author-check",
            {"spec": spec, "role": "building"},
        )
        self.assertEqual(st, 200, res)
        self.assertTrue(res["strip_png_b64"].startswith("data:image/png;base64,"))
        self.assertIn("repair_hints", res)
        self.assertIsInstance(res["repair_hints"], list)
        for d in res["diagnostics"]:
            self.assertTrue(str(d.get("repair_hint") or "").strip(), f"Missing repair_hint in {d}")

        # 2) Flat boxy vscsg/2 spec triggers FLAT_CUTOUT diagnostic with repair_hint
        flat_spec = {
            "schema": "vscsg/2",
            "asset_id": "v156_flat_slab",
            "parts": [
                {
                    "id": "slab",
                    "parent_id": None,
                    "ops": [
                        {
                            "type": "box",
                            "min": [-12, -12, 0],
                            "max": [12, 12, 16],
                            "color": "#64748b",
                            "material_id": 0,
                        }
                    ],
                }
            ],
        }
        st_f, res_f = await _asgi_json(
            server.app, "POST", "/api/v2/llm/author-check", {"spec": flat_spec, "role": "any"}
        )
        self.assertEqual(st_f, 200, res_f)
        self.assertTrue(res_f["strip_png_b64"].startswith("data:image/png;base64,"))
        codes_f = {d.get("code") for d in res_f["diagnostics"]}
        self.assertIn("FLAT_CUTOUT", codes_f, f"Expected FLAT_CUTOUT in {codes_f}")
        for d in res_f["diagnostics"]:
            self.assertTrue(str(d.get("repair_hint") or "").strip(), f"Missing repair_hint in {d}")
        self.assertGreater(len(res_f["repair_hints"]), 0)

        # 3) .vsvox path & multipart upload receive audit_rig_geometry diagnostics + strip_png_b64
        st_vp, res_vp = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/llm/author-check",
            {"vsvox_path": str(ASSETS_DIR / "mech_walker.vsvox"), "role": "vehicle"},
        )
        self.assertEqual(st_vp, 200, res_vp)
        self.assertTrue(res_vp["strip_png_b64"].startswith("data:image/png;base64,"))
        self.assertEqual(res_vp["source_schema"], "vsvox")
        for d in res_vp["diagnostics"]:
            self.assertTrue(str(d.get("repair_hint") or "").strip(), f"Missing repair_hint in {d}")

        body_up, hdrs_up = _build_multipart(
            fields={"role": "infantry"},
            files={"vsvox_file": ("trooper.vsvox", (ASSETS_DIR / "trooper.vsvox").read_bytes(), "application/octet-stream")},
        )
        st_up, _, raw_up = await _asgi_call(server.app, "POST", "/api/v2/llm/author-check", body=body_up, headers=hdrs_up)
        self.assertEqual(st_up, 200, raw_up.decode("utf-8", errors="ignore"))
        res_up = json.loads(raw_up.decode("utf-8"))
        self.assertTrue(res_up["strip_png_b64"].startswith("data:image/png;base64,"))

        # 4) Invalid vsply/1 returns repair_hints on diagnostics
        st_bad, res_bad = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/llm/author-check",
            {"spec": {"schema": "vsply/1", "asset_id": "invalid_ply", "parts": []}},
        )
        self.assertEqual(st_bad, 200, res_bad)
        self.assertFalse(res_bad["ok"])
        self.assertGreater(len(res_bad["repair_hints"]), 0)
        for d in res_bad["diagnostics"]:
            self.assertTrue(str(d.get("repair_hint") or "").strip())

    async def test_03_doc_route_topics_and_errors(self) -> None:
        st, res = await _asgi_json(
            server.app, "GET", "/api/v2/doc-route/ply", query_string=b"schema_json=true"
        )
        self.assertEqual(st, 200, res)
        self.assertTrue(res["ok"])
        self.assertEqual(res["topic"], "ply")
        self.assertIsInstance(res["schema"], dict)
        self.assertEqual(res["schema"].get("schema"), "vsply/1")
        self.assertIn("vsply/1", res["text"])

        for topic in ("list", "ply", "csg", "aseprite", "map", "roster", "vfx", "spritesheet", "skill", "stacking"):
            st_t, res_t = await _asgi_json(server.app, "GET", f"/api/v2/doc-route/{topic}")
            self.assertEqual(st_t, 200, f"topic={topic} failed: {res_t}")
            self.assertTrue(res_t["ok"])
            self.assertIsNone(res_t["schema"])
            self.assertGreater(len(res_t["text"].strip()), 10)

        st_bad, _ = await _asgi_json(server.app, "GET", "/api/v2/doc-route/nonexistent_topic")
        self.assertEqual(st_bad, 400)

    async def test_04_roster_build_budget_mode_and_matchup_audits(self) -> None:
        manifest = {
            "schema": "vsroster/1",
            "factions": [
                {"id": "vanguard", "team_color": "#3dadea"},
                {"id": "synapse", "team_color": "#eb4738"},
            ],
            "units": [
                {
                    "asset_id": "trooper",
                    "faction": "vanguard",
                    "role": "infantry",
                    "tier": 1,
                    "source_type": "vsvox",
                    "source": str(ASSETS_DIR / "trooper.vsvox"),
                    "require_team_mask": False,
                },
                {
                    "asset_id": "grizzly_v2",
                    "faction": "synapse",
                    "role": "vehicle",
                    "tier": 1,
                    "source_type": "vsvox",
                    "source": str(ASSETS_DIR / "grizzly_v2.vsvox"),
                    "require_team_mask": False,
                },
            ],
        }
        st_mp, res_mp = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/roster/build",
            {"manifest": manifest, "budget_mode": "match_partitioned"},
        )
        self.assertEqual(st_mp, 200, res_mp)
        self.assertTrue(res_mp["ok"])
        self.assertEqual(res_mp["budget_mode"], "match_partitioned")
        self.assertEqual(res_mp["atlas_budget"]["impostor_cap_sb"], 64)
        self.assertEqual(res_mp["atlas_budget"]["shadow_cap_sb"], 16)
        self.assertIsInstance(res_mp["matchup_audits"], list)
        self.assertGreater(len(res_mp["matchup_audits"]), 0)
        self.assertIsInstance(res_mp["match_manifests"], dict)
        self.assertIn("vanguard", res_mp["match_manifests"])

        st_gl, res_gl = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/roster/build",
            {"manifest": manifest, "budget_mode": "global"},
        )
        self.assertEqual(st_gl, 200, res_gl)
        self.assertEqual(res_gl["budget_mode"], "global")

        st_bad, _ = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/roster/build",
            {"manifest": manifest, "budget_mode": "invalid_mode"},
        )
        self.assertEqual(st_bad, 400)

    async def test_05_export_path_a_dedup_summary(self) -> None:
        st_on, res_on = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/export/path-a",
            {"vsvox_path": str(ASSETS_DIR / "trooper.vsvox"), "dedup_slices": True},
        )
        self.assertEqual(st_on, 200, res_on)
        self.assertIn("dedup_summary", res_on)
        ds = res_on["dedup_summary"]
        self.assertTrue(ds["dedup_slices"])
        self.assertGreater(ds["total_slices"], 0)
        self.assertGreater(ds["unique_slices"], 0)
        self.assertLessEqual(ds["unique_slices"], ds["total_slices"])
        self.assertEqual(ds["saved_slices"], ds["total_slices"] - ds["unique_slices"])
        self.assertGreaterEqual(ds["saved_pct"], 0.0)
        self.assertIsInstance(ds["per_part"], list)
        self.assertGreater(len(ds["per_part"]), 0)
        for pp in ds["per_part"]:
            self.assertIn("id", pp)
            self.assertIn("unique_slices", pp)
            self.assertIn("total_slices", pp)
            self.assertIn("saved_pct", pp)

        st_off, res_off = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/export/path-a",
            {"vsvox_path": str(ASSETS_DIR / "trooper.vsvox"), "dedup_slices": False},
        )
        self.assertEqual(st_off, 200, res_off)
        ds_off = res_off["dedup_summary"]
        self.assertFalse(ds_off["dedup_slices"])
        self.assertEqual(ds_off["unique_slices"], ds_off["total_slices"])
        self.assertEqual(ds_off["saved_slices"], 0)

    async def test_06_sim_probe_security_and_cleanup(self) -> None:
        # Path traversal & invalid map
        for bad_map in (
            "../../etc/passwd.vsmap.json",
            "res://rts_template/maps/../skirmish_valley.vsmap.json",
            "sub/desert_canyon.vsmap.json",
            "/etc/passwd",
            "does_not_exist.vsmap.json",
            "skirmish_valley.json",
        ):
            st, _ = await _asgi_json(
                server.app, "POST", "/api/v2/sim/probe", {"map": bad_map}
            )
            self.assertEqual(st, 400, f"Expected 400 for bad map={bad_map!r}, got {st}")

        # Bad factions
        for bad_factions in (
            ["vanguard"],
            ["vanguard", "synapse", "nomad", "legacy_skirmish"],
            ["vanguard", "hacker_faction"],
            "vanguard,evil",
        ):
            st, _ = await _asgi_json(
                server.app, "POST", "/api/v2/sim/probe", {"factions": bad_factions}
            )
            self.assertEqual(st, 400, f"Expected 400 for bad factions={bad_factions!r}, got {st}")

        # Out-of-range / invalid ticks
        for bad_ticks in (9999, 5, -1, True, "abc"):
            st, _ = await _asgi_json(
                server.app, "POST", "/api/v2/sim/probe", {"ticks": bad_ticks}
            )
            self.assertEqual(st, 400, f"Expected 400 for bad ticks={bad_ticks!r}, got {st}")

        # Missing godot -> 503
        with patch("server_routers.maps_roster.shutil.which", return_value=None):
            st_503, _ = await _asgi_json(
                server.app, "POST", "/api/v2/sim/probe", {"factions": ["vanguard", "synapse"], "ticks": 60}
            )
            self.assertEqual(st_503, 503)

        # Timeout -> proc.kill() + await proc.wait() + HTTP 504
        fake_to = _FakeSubprocess(returncode=None)

        async def _fake_create_to(*_args: Any, **_kwargs: Any) -> _FakeSubprocess:
            return fake_to

        async def _raise_timeout(coro: Any, **_kwargs: Any) -> Any:
            if asyncio.iscoroutine(coro):
                coro.close()
            raise asyncio.TimeoutError()

        with (
            patch("server_routers.maps_roster.shutil.which", return_value="/usr/local/bin/godot"),
            patch("server_routers.maps_roster.asyncio.create_subprocess_exec", side_effect=_fake_create_to),
            patch("server_routers.maps_roster.asyncio.wait_for", side_effect=_raise_timeout),
        ):
            st_504, _ = await _asgi_json(
                server.app, "POST", "/api/v2/sim/probe", {"factions": ["vanguard", "synapse"], "ticks": 60}
            )
            self.assertEqual(st_504, 504)
            self.assertTrue(fake_to.killed, "Subprocess must be killed on timeout")
            self.assertTrue(fake_to.waited, "Subprocess must be reaped via wait() on timeout")

        # CancelledError -> proc.kill() + await proc.wait() + re-raise
        fake_cancel = _FakeSubprocess(returncode=None)

        async def _fake_create_cancel(*_args: Any, **_kwargs: Any) -> _FakeSubprocess:
            return fake_cancel

        async def _raise_cancel(coro: Any, **_kwargs: Any) -> Any:
            if asyncio.iscoroutine(coro):
                coro.close()
            raise asyncio.CancelledError()

        with (
            patch("server_routers.maps_roster.shutil.which", return_value="/usr/local/bin/godot"),
            patch("server_routers.maps_roster.asyncio.create_subprocess_exec", side_effect=_fake_create_cancel),
            patch("server_routers.maps_roster.asyncio.wait_for", side_effect=_raise_cancel),
        ):
            with self.assertRaises(asyncio.CancelledError):
                await _asgi_json(
                    server.app, "POST", "/api/v2/sim/probe", {"factions": ["vanguard", "synapse"], "ticks": 60}
                )
            self.assertTrue(fake_cancel.killed, "Subprocess must be killed on cancellation")
            self.assertTrue(fake_cancel.waited, "Subprocess must be reaped via wait() on cancellation")

        # Malformed stdout -> HTTP 500
        fake_bad_out = _FakeSubprocess(stdout=b"no json prefix here\n", stderr=b"", returncode=0)

        async def _fake_create_bad(*_args: Any, **_kwargs: Any) -> _FakeSubprocess:
            return fake_bad_out

        with (
            patch("server_routers.maps_roster.shutil.which", return_value="/usr/local/bin/godot"),
            patch("server_routers.maps_roster.asyncio.create_subprocess_exec", side_effect=_fake_create_bad),
        ):
            st_500, _ = await _asgi_json(
                server.app, "POST", "/api/v2/sim/probe", {"factions": ["vanguard", "synapse"], "ticks": 60}
            )
            self.assertEqual(st_500, 500)

    async def test_07_sim_probe_live_when_godot_available(self) -> None:
        if not shutil.which("godot"):
            self.skipTest("godot binary not on PATH")
        st, res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/sim/probe",
            {
                "factions": ["vanguard", "synapse"],
                "map": "desert_canyon.vsmap.json",
                "ticks": 60,
                "seed": 1337,
                "timeout_sec": 30.0,
            },
        )
        self.assertEqual(st, 200, res)
        self.assertTrue(res["ok"])
        self.assertEqual(res["ticks"], 60)
        self.assertEqual(res["map"], "res://rts_template/maps/desert_canyon.vsmap.json")
        self.assertRegex(str(res["lockstep_hash"]), r"^[0-9a-f]{16}$")
        self.assertIn("vanguard", res["per_faction"])
        self.assertIn("synapse", res["per_faction"])

    async def test_08_fuzz_validation_zero_500s(self) -> None:
        import io
        from PIL import Image

        vsvox_path = str(ASSETS_DIR / "trooper.vsvox")
        valid_png_im = Image.new("RGBA", (12, 12), (0, 0, 0, 0))
        for y in range(2, 10):
            for x in range(2, 10):
                valid_png_im.putpixel((x, y), (100, 120, 140, 255))
        valid_png_buf = io.BytesIO()
        valid_png_im.save(valid_png_buf, format="PNG")
        valid_png = valid_png_buf.getvalue()

        # 1) spritesheet / export endpoints
        for payload in (
            {"vsvox_path": vsvox_path, "dirs": 99999},
            {"vsvox_path": vsvox_path, "dirs": 0},
            {"vsvox_path": vsvox_path, "dirs": -1},
            {"vsvox_path": vsvox_path, "dirs": "abc"},
            {"vsvox_path": vsvox_path, "dirs": True},
            {"vsvox_path": vsvox_path, "outline": "abc"},
            {"vsvox_path": vsvox_path, "outline": 3},
            {"vsvox_path": vsvox_path, "outline": -1},
            {"vsvox_path": vsvox_path, "shadow": "invalid_shadow"},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/export/spritesheet", payload)
            self.assertEqual(st, 400, f"spritesheet {payload!r} -> {st}")

        for payload in (
            {"vsvox_path": vsvox_path, "scale": "nan"},
            {"vsvox_path": vsvox_path, "scale": "inf"},
            {"vsvox_path": vsvox_path, "scale": 0},
            {"vsvox_path": vsvox_path, "scale": -5},
            {"vsvox_path": vsvox_path, "scale": "abc"},
            {"vsvox_path": vsvox_path, "scale2x_sizes": ["nan"]},
            {"vsvox_path": vsvox_path, "scale2x_sizes": "0,1.0"},
            {"vsvox_path": vsvox_path, "scale2x_sizes": "bad"},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/export/path-a", payload)
            self.assertEqual(st, 400, f"path-a {payload!r} -> {st}")

        for payload in (
            {"vsvox_path": vsvox_path, "steps": "abc"},
            {"vsvox_path": vsvox_path, "steps": 0},
            {"vsvox_path": vsvox_path, "steps": 7},
            {"vsvox_path": vsvox_path, "steps": 145},
            {"vsvox_path": vsvox_path, "mode": "bogus"},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/export/single-html", payload)
            self.assertEqual(st, 400, f"single-html {payload!r} -> {st}")

        for endpoint in (
            "/api/v2/export/spritesheet",
            "/api/v2/export/path-a",
            "/api/v2/export/aseprite",
            "/api/v2/export/single-html",
            "/api/v2/ref/look-round",
            "/api/v2/validate-asset",
            "/api/v2/llm/author-check",
        ):
            for fname, blob in (("empty.vsvox", b""), ("corrupt.vsvox", b"NOT_A_VSVOX_HEADER_BYTES")):
                body, hdrs = _build_multipart(
                    files={"vsvox_file": (fname, blob, "application/octet-stream")},
                )
                st, _, raw = await _asgi_call(server.app, "POST", endpoint, body=body, headers=hdrs)
                self.assertEqual(st, 400, f"{endpoint} ({fname}) -> {st}: {raw[:160]!r}")

        # 2) csg/build, ply/build, llm/author-check, ref/look-round
        for payload in (
            {"body_plan": "tracked_hull", "scale": "nan"},
            {"body_plan": "tracked_hull", "scale": 0},
            {"body_plan": "tracked_hull", "scale": -5},
            {"body_plan": "tracked_hull", "ao_strength": "abc"},
            {"body_plan": "tracked_hull", "ao_strength": -0.5},
            {"body_plan": "tracked_hull", "ao_strength": 5.0},
            {"body_plan": "tracked_hull", "surface_pattern_seed": "abc"},
            {"spec": "{bad json"},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/csg/build", payload)
            self.assertEqual(st, 400, f"csg/build {payload!r} -> {st}")

        for payload in (
            {"spec": "{bad json"},
            {"spec": "[]"},
            {"spec": _minimal_ply_spec("fuzz_ply"), "ao_strength": "abc"},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/ply/build", payload)
            self.assertEqual(st, 400, f"ply/build {payload!r} -> {st}")

        for endpoint in ("/api/v2/llm/author-check", "/api/v2/ref/look-round"):
            for payload in (
                {"spec_json": "{bad json"},
                {"spec_json": "[]"},
                {"vsvox_path": vsvox_path, "yaw": "abc"},
                {"vsvox_path": vsvox_path, "elev": "inf"},
                {"vsvox_path": vsvox_path, "elev": 2.0},
                {"vsvox_path": vsvox_path, "elev": 95.0},
            ):
                st, _ = await _asgi_json(server.app, "POST", endpoint, payload)
                self.assertEqual(st, 400, f"{endpoint} {payload!r} -> {st}")

        # 3) ref/refine (empty/corrupt ref_file, bad numeric/json, corrupt model_file)
        for fname, blob in (("empty.png", b""), ("corrupt.png", b"not-an-image")):
            body, hdrs = _build_multipart(files={"ref_file": (fname, blob, "image/png")})
            st, _, _ = await _asgi_call(server.app, "POST", "/api/v2/ref/refine", body=body, headers=hdrs)
            self.assertEqual(st, 400, f"ref/refine ({fname}) -> {st}")

        for extra_fields in (
            {"yaw": "abc"},
            {"elev": "inf"},
            {"art_scale": "0"},
            {"max_carve": "-1"},
            {"spec_json": "{bad json"},
        ):
            body, hdrs = _build_multipart(
                fields=extra_fields,
                files={"ref_file": ("ref.png", valid_png, "image/png")},
            )
            st, _, _ = await _asgi_call(server.app, "POST", "/api/v2/ref/refine", body=body, headers=hdrs)
            self.assertEqual(st, 400, f"ref/refine {extra_fields!r} -> {st}")

        body_cm, hdrs_cm = _build_multipart(
            files={
                "ref_file": ("ref.png", valid_png, "image/png"),
                "model_file": ("corrupt.vsvox", b"corrupt_vsvox_data", "application/octet-stream"),
            },
        )
        st_cm, _, _ = await _asgi_call(server.app, "POST", "/api/v2/ref/refine", body=body_cm, headers=hdrs_cm)
        self.assertEqual(st_cm, 400)

        # 4) maps/generate, maps/validate, roster/build
        for payload in (
            {"players": 1},
            {"players": 99},
            {"players": "abc"},
            {"players": True},
            {"grid_w": 10},
            {"grid_w": 64},
            {"grid_d": 10},
            {"seed": "abc"},
            {"cell_size": "nan"},
            {"cell_size": 0},
            {"splat_size": 16},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/maps/generate", payload)
            self.assertEqual(st, 400, f"maps/generate {payload!r} -> {st}")

        for payload in ({"map_json": "{bad"}, {"map_json": "[]"}):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/maps/validate", payload)
            self.assertEqual(st, 400, f"maps/validate {payload!r} -> {st}")

        for fname, blob in (("empty.vsmap.json", b""), ("bad.vsmap.json", b"{bad")):
            body, hdrs = _build_multipart(files={"map_file": (fname, blob, "application/json")})
            st, _, _ = await _asgi_call(server.app, "POST", "/api/v2/maps/validate", body=body, headers=hdrs)
            self.assertEqual(st, 400, f"maps/validate ({fname}) -> {st}")

        for payload in (
            {"manifest_json": "{bad"},
            {"manifest_json": "[]"},
            {"manifest": {"schema": "vsroster/1", "units": "not-a-list"}},
        ):
            st, _ = await _asgi_json(server.app, "POST", "/api/v2/roster/build", payload)
            self.assertEqual(st, 400, f"roster/build {payload!r} -> {st}")

        for fname, blob in (("empty.vsroster.json", b""), ("bad.vsroster.json", b"{bad")):
            body, hdrs = _build_multipart(files={"manifest_file": (fname, blob, "application/json")})
            st, _, _ = await _asgi_call(server.app, "POST", "/api/v2/roster/build", body=body, headers=hdrs)
            self.assertEqual(st, 400, f"roster/build ({fname}) -> {st}")

    async def test_09_pass5_null_bytes_return_400(self) -> None:
        from urllib.parse import unquote

        # Path & query routes (ASGI servers URL-decode scope["path"] before dispatch)
        for method, raw_path, qs in (
            ("GET", "/api/download-export/foo%00bar.zip", b""),
            ("GET", "/api/asset-image", b"path=foo%00.png"),
            ("GET", "/api/asset-image", b"asset_id=foo%00bar"),
            ("GET", "/runtime/foo%00.js", b""),
            ("GET", "/static/foo%00.js", b""),
            ("GET", "/foo%00.js", b""),
            ("GET", "/modules/foo%00.js", b""),
        ):
            st, _rh, raw = await _asgi_call(server.app, method, unquote(raw_path), query_string=qs)
            self.assertEqual(st, 400, f"{method} {raw_path}?{qs!r} -> {st}: {raw[:160]!r}")

        # Decoded raw path with literal null byte (direct ASGI caller)
        for path in ("/api/download-export/foo\x00bar.zip", "/runtime/foo\x00.js", "/static/foo\x00.js", "/foo\x00.js", "/modules/foo\x00.js"):
            st, _rh, raw = await _asgi_call(server.app, "GET", path)
            self.assertEqual(st, 400, f"GET {path!r} -> {st}: {raw[:160]!r}")

        # JSON body endpoints passing source_path / bundle_dir containing \x00
        for endpoint, payload in (
            ("/api/suggest-cavity", {"source_path": "foo\x00bar.png"}),
            ("/api/build-preview", {"source_path": "foo\x00bar.png"}),
            ("/api/export", {"source_path": "foo\x00bar.png", "asset_id": "nb_test"}),
            ("/api/inspect-views", {"source_path": "foo\x00bar.png"}),
            ("/api/auto-align", {"source_path": "foo\x00bar.png"}),
            ("/api/auto-fit-split", {"source_path": "foo\x00bar.png"}),
            ("/api/import-sculta-bundle", {"bundle_dir": "foo\x00bar"}),
        ):
            st, _ = await _asgi_json(server.app, "POST", endpoint, payload)
            self.assertEqual(st, 400, f"POST {endpoint} {payload!r} -> {st}")

    async def test_10_pass5_nonfinite_json_422_and_persistence_guard(self) -> None:
        hdrs = [(b"content-type", b"application/json")]
        for endpoint in ("/api/presets/custom", "/api/kitbash", "/api/palettes/custom"):
            for raw_body in (b'{"x": NaN}', b'{"x": Infinity}', b'{"x": -Infinity}'):
                st, _rh, raw = await _asgi_call(server.app, "POST", endpoint, body=raw_body, headers=hdrs)
                self.assertEqual(st, 422, f"POST {endpoint} {raw_body!r} -> {st}: {raw[:200]!r}")
                parsed = json.loads(raw.decode("utf-8"))
                self.assertIn("detail", parsed)

        # Ensure NaN inside preset settings returns 400 and does NOT mutate user_presets.json
        presets_path = REPO_ROOT / "user_presets.json"
        existed_before = presets_path.exists()
        bytes_before = presets_path.read_bytes() if existed_before else None

        st_nan, _rh, raw_nan = await _asgi_call(
            server.app,
            "POST",
            "/api/presets/custom",
            body=b'{"name":"nan_preset","settings":{"slice_count":NaN}}',
            headers=hdrs,
        )
        self.assertEqual(st_nan, 400, f"preset NaN settings -> {st_nan}: {raw_nan[:200]!r}")
        if existed_before:
            self.assertEqual(presets_path.read_bytes(), bytes_before)
        else:
            self.assertFalse(presets_path.exists(), "user_presets.json must not be created on rejected NaN payload")

    async def test_11_pass5_no_leaked_v2_dirs_on_failure(self) -> None:
        exp_dir = REPO_ROOT / "exports"
        before = {p.name for p in exp_dir.iterdir() if p.name.startswith("v2_")}

        # 403 path traversal / outside workspace
        st_403, _ = await _asgi_json(
            server.app, "POST", "/api/v2/export/spritesheet", {"vsvox_path": "/etc/passwd"}
        )
        self.assertEqual(st_403, 403)

        # 400 corrupt vsvox across all v2 exporters + look-round + roster
        for endpoint in (
            "/api/v2/export/spritesheet",
            "/api/v2/export/path-a",
            "/api/v2/export/aseprite",
            "/api/v2/export/single-html",
            "/api/v2/ref/look-round",
        ):
            body, hdrs = _build_multipart(
                files={"vsvox_file": ("bad.vsvox", b"CORRUPT_HEADER", "application/octet-stream")},
            )
            st, _, _ = await _asgi_call(server.app, "POST", endpoint, body=body, headers=hdrs)
            self.assertEqual(st, 400, f"{endpoint} -> {st}")

        st_rb, _ = await _asgi_json(
            server.app, "POST", "/api/v2/roster/build", {"manifest": {"schema": "vsroster/1", "units": "bad"}}
        )
        self.assertEqual(st_rb, 400)

        after = {p.name for p in exp_dir.iterdir() if p.name.startswith("v2_")}
        self.assertEqual(after - before, set(), f"Leaked v2_* directories: {sorted(after - before)}")

    async def test_12_pass5_zip_bomb_and_upload_cap_and_cors(self) -> None:
        import io
        import zipfile

        # 1) ZIP with > MAX_ZIP_MEMBERS entries
        buf_many = io.BytesIO()
        with zipfile.ZipFile(buf_many, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for i in range(server.MAX_ZIP_MEMBERS + 5):
                zf.writestr(f"f_{i}.txt", b"x")
        body_m, hdrs_m = _build_multipart(
            files={"files": ("many.zip", buf_many.getvalue(), "application/zip")},
        )
        st_m, _, _ = await _asgi_call(server.app, "POST", "/api/import-slices", body=body_m, headers=hdrs_m)
        self.assertEqual(st_m, 400)

        # 2) ZIP bomb: single tiny compressed entry expanding beyond MAX_ZIP_MEMBER_BYTES (32 MiB)
        buf_bomb = io.BytesIO()
        with zipfile.ZipFile(buf_bomb, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("bomb.png", b"\x00" * (server.MAX_ZIP_MEMBER_BYTES + 1024))
        body_b, hdrs_b = _build_multipart(
            files={"files": ("bomb.zip", buf_bomb.getvalue(), "application/zip")},
        )
        st_b, _, _ = await _asgi_call(server.app, "POST", "/api/import-slices", body=body_b, headers=hdrs_b)
        self.assertEqual(st_b, 400)

        # 3) Upload size cap -> 413
        with patch.object(server, "MAX_UPLOAD_BYTES", 1024):
            body_big, hdrs_big = _build_multipart(
                files={"file": ("big.png", b"x" * 2048, "image/png")},
            )
            st_big, _, _ = await _asgi_call(server.app, "POST", "/api/upload", body=body_big, headers=hdrs_big)
            self.assertEqual(st_big, 413)

        # 4) CORS hygiene: allow_origins=["*"] must not pair with allow_credentials=True
        st_cors, rh_cors, _ = await _asgi_call(
            server.app,
            "OPTIONS",
            "/api/health",
            headers=[
                (b"origin", b"https://example.com"),
                (b"access-control-request-method", b"GET"),
            ],
        )
        self.assertEqual(st_cors, 200)
        self.assertNotEqual(rh_cors.get("access-control-allow-credentials", "").lower(), "true")

    async def test_13_pass5_doc_route_heading_accuracy(self) -> None:
        st_r, res_r = await _asgi_json(server.app, "GET", "/api/v2/doc-route/roster")
        self.assertEqual(st_r, 200)
        self.assertIn("vsroster/1", res_r["text"])
        self.assertIn("build-roster", res_r["text"])
        self.assertNotIn("elastic_flex", res_r["text"])

        st_m, res_m = await _asgi_json(server.app, "GET", "/api/v2/doc-route/map")
        self.assertEqual(st_m, 200)
        self.assertTrue(res_m["text"].startswith("### 16."), res_m["text"][:120])
        self.assertIn("vsmap/1", res_m["text"])

        st_a, res_a = await _asgi_json(server.app, "GET", "/api/v2/doc-route/aseprite")
        self.assertEqual(st_a, 200)
        self.assertIn("Aseprite", res_a["text"])
        self.assertNotIn("## 5. Canonical clips[] Examples", res_a["text"])

        st_v, res_v = await _asgi_json(server.app, "GET", "/api/v2/doc-route/vfx")
        self.assertEqual(st_v, 200)
        self.assertTrue(res_v["text"].startswith("## 6."), res_v["text"][:120])
        self.assertNotIn("## 7.", res_v["text"])

    async def test_14_pass6_upload_leaks_nonfinite_json_and_vox_cleanup(self) -> None:
        import gc
        import tempfile
        import warnings

        def _build_dup_multipart(file_items: list[tuple[str, str, bytes, str]]) -> tuple[bytes, list[tuple[bytes, bytes]]]:
            boundary = "----VoxelStackDupPass6"
            b_bytes = boundary.encode("ascii")
            chunks: list[bytes] = []
            for field_name, filename, data, ctype in file_items:
                chunks.append(b"--" + b_bytes + b"\r\n")
                chunks.append(
                    f'Content-Disposition: form-data; name="{field_name}"; filename="{filename}"\r\n'.encode("utf-8")
                )
                chunks.append(f"Content-Type: {ctype}\r\n\r\n".encode("utf-8"))
                chunks.append(data + b"\r\n")
            chunks.append(b"--" + b_bytes + b"--\r\n")
            body = b"".join(chunks)
            headers = [
                (b"content-type", f"multipart/form-data; boundary={boundary}".encode("ascii")),
                (b"content-length", str(len(body)).encode("ascii")),
            ]
            return body, headers

        # 1) Duplicate multipart file fields + unexpected multipart uploads on v2 routes -> 0 ResourceWarning
        gc.collect()
        with warnings.catch_warnings(record=True) as caught:
            warnings.simplefilter("always", ResourceWarning)

            dup_body, dup_hdrs = _build_dup_multipart([
                ("vsvox_file", "first.vsvox", b"BAD1", "application/octet-stream"),
                ("vsvox_file", "second.vsvox", b"BAD2", "application/octet-stream"),
            ])
            st_dup, _, _ = await _asgi_call(server.app, "POST", "/api/v2/validate-asset", body=dup_body, headers=dup_hdrs)
            self.assertEqual(st_dup, 400)

            for endpoint in (
                "/api/v2/csg/build",
                "/api/v2/ply/build",
                "/api/v2/maps/generate",
                "/api/v2/sim/probe",
            ):
                mp_fields = (
                    {"biome": "invalid_biome"}
                    if endpoint == "/api/v2/maps/generate"
                    else {"ticks": "0"}
                    if endpoint == "/api/v2/sim/probe"
                    else None
                )
                mp_body, mp_hdrs = _build_multipart(
                    fields=mp_fields,
                    files={"file": ("extra.bin", b"x" * 64, "application/octet-stream")},
                )
                st_mp, _, _ = await _asgi_call(server.app, "POST", endpoint, body=mp_body, headers=mp_hdrs)
                self.assertEqual(st_mp, 400, f"{endpoint} -> {st_mp}")

            del dup_body, mp_body
            gc.collect()

        rw_list = [w for w in caught if issubclass(w.category, ResourceWarning)]
        self.assertEqual(rw_list, [], f"Leaked ResourceWarnings: {[str(w.message) for w in rw_list]}")

        # 2) Nested non-finite JSON constants (NaN / Infinity / -Infinity) -> HTTP 400 at ingress
        for raw_json in (
            b'{"a":{"b":{"c":NaN}}}',
            b'{"a":{"b":Infinity}}',
            b'{"a":[-Infinity]}',
        ):
            st_nf, _, resp_nf = await _asgi_call(
                server.app,
                "POST",
                "/api/v2/csg/build",
                body=raw_json,
                headers=[(b"content-type", b"application/json")],
            )
            self.assertEqual(st_nf, 400, f"{raw_json!r} -> {st_nf} ({resp_nf!r})")
            self.assertIn(b"Non-finite", resp_nf)

        # 3) Corrupt .vox upload whose thumbnail render fails -> HTTP 400 & 0 orphaned files
        with tempfile.TemporaryDirectory(prefix="vs_vox_cleanup_") as tmp_dir_str:
            tmp_vox_dir = Path(tmp_dir_str)
            with (
                patch.object(server, "VOX_UPLOADS_DIR", tmp_vox_dir),
                patch.object(server.engine_vox, "parse_vox_file", return_value={"orig_size": (4, 4, 4)}),
                patch.object(server, "_get_or_render_vox_thumbnail", side_effect=RuntimeError("corrupt vox voxels")),
            ):
                vox_body, vox_hdrs = _build_multipart(
                    files={"file": ("corrupt_test.vox", b"VOX \x96\x00\x00\x00CORRUPT", "application/octet-stream")},
                )
                st_vox, _, _ = await _asgi_call(server.app, "POST", "/api/upload", body=vox_body, headers=vox_hdrs)
            self.assertEqual(st_vox, 400)
            self.assertEqual(list(tmp_vox_dir.iterdir()), [], "Orphaned .vox file was not unlinked")

    async def test_pass7_corrupt_ssproj_atomic_export_and_static_backslash(self) -> None:
        import tempfile

        # 1) Corrupt .ssproj files on GET /api/project/load/{asset_id} -> HTTP 400 (never 500)
        with tempfile.TemporaryDirectory(prefix="vs_p7_proj_") as tmp_dir_str:
            tmp_proj_dir = Path(tmp_dir_str)
            (tmp_proj_dir / "bad_json.ssproj").write_text("{not valid json", encoding="utf-8")
            (tmp_proj_dir / "bad_root.ssproj").write_text("[1, 2, 3]", encoding="utf-8")
            (tmp_proj_dir / "bad_utf8.ssproj").write_bytes(b"\xff\xfe\x00\x01")
            with patch.object(server, "PROJECTS_DIR", tmp_proj_dir):
                for bad_id in ("bad_json", "bad_root", "bad_utf8"):
                    st, body = await _asgi_json(server.app, "GET", f"/api/project/load/{bad_id}")
                    self.assertEqual(st, 400, f"{bad_id} returned {st}: {body}")

        # 2) Mid-export failure in POST /api/export preserves prior out_dir and leaves 0 .staging_* / .backup_*
        with tempfile.TemporaryDirectory(prefix="vs_p7_exp_") as tmp_dir_str:
            tmp_exp_dir = Path(tmp_dir_str)
            existing_dir = tmp_exp_dir / "atomic_unit"
            existing_dir.mkdir(parents=True, exist_ok=True)
            sentinel = existing_dir / "sentinel.txt"
            sentinel.write_text("KEEP_PRIOR_EXPORT", encoding="utf-8")

            fake_src = tmp_exp_dir / "dummy.png"
            fake_src.write_bytes(b"\x89PNG\r\n\x1a\n")
            fake_res = {
                "baked_parts": [],
                "view_bundle": None,
                "source_mode": "sheet",
            }
            with (
                patch.object(server, "EXPORTS_DIR", tmp_exp_dir),
                patch.object(server, "_resolve_sculta_session", return_value=None),
                patch.object(server, "_resolve_source_path", return_value=fake_src),
                patch.object(server.engine_pipeline, "run_pipeline", return_value=fake_res),
                patch.object(
                    server.engine_exporter,
                    "export_asset_bundle",
                    side_effect=RuntimeError("simulated mid-export crash"),
                ),
            ):
                st_exp, body_exp = await _asgi_json(
                    server.app,
                    "POST",
                    "/api/export",
                    {"asset_id": "atomic_unit", "source_path": str(fake_src)},
                )
            self.assertEqual(st_exp, 500, body_exp)
            self.assertTrue(sentinel.is_file(), "Prior valid export was destroyed on mid-export failure")
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "KEEP_PRIOR_EXPORT")
            leftovers = [p.name for p in tmp_exp_dir.iterdir() if p.name.startswith((".staging_", ".backup_"))]
            self.assertEqual(leftovers, [], f"Leftover staging/backup dirs: {leftovers}")

        # 3) Backslash in /static/ path -> HTTP 400 (not 500)
        st_bs, _, _ = await _asgi_call(server.app, "GET", "/static/foo\\bar.js")
        self.assertEqual(st_bs, 400)

    async def test_pass9_rejects_unsafe_identifiers_http_400(self) -> None:
        bad_id = "../escape"

        # 1) /api/v2/csg/build and /api/v2/llm/author-check (vscsg/2)
        csg_base = {
            "schema": "vscsg/2",
            "asset_id": "ok_csg",
            "parts": [{"id": "hull", "parent_id": None, "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]}],
        }
        csg_bad_asset = {**csg_base, "asset_id": bad_id}
        csg_bad_part = {**csg_base, "parts": [{**csg_base["parts"][0], "id": bad_id}]}
        for ep in ("/api/v2/csg/build", "/api/v2/llm/author-check"):
            for label, spec in (("asset_id", csg_bad_asset), ("parts[].id", csg_bad_part)):
                st, body = await _asgi_json(server.app, "POST", ep, {"spec": spec})
                self.assertEqual(st, 400, f"{ep} ({label}) returned {st}: {body}")

        # 2) /api/v2/ply/build and /api/v2/llm/author-check (vsply/1)
        ply_base = _minimal_ply_spec("ok_ply")
        ply_bad_asset = {**ply_base, "asset_id": bad_id}
        ply_bad_part = {**ply_base, "parts": [{**ply_base["parts"][0], "id": bad_id}]}
        for ep in ("/api/v2/ply/build", "/api/v2/llm/author-check"):
            for label, spec in (("asset_id", ply_bad_asset), ("parts[].id", ply_bad_part)):
                st, body = await _asgi_json(server.app, "POST", ep, {"spec": spec})
                self.assertEqual(st, 400, f"{ep} ({label}) returned {st}: {body}")

        # 3) /api/v2/roster/build (factions[].id, units[].faction, units[].asset_id)
        trooper_src = str(ASSETS_DIR / "trooper.vsvox")
        roster_cases = [
            (
                "factions[].id",
                {
                    "schema": "vsroster/1",
                    "factions": [{"id": bad_id, "team_color": "#3dadea"}],
                    "units": [],
                },
            ),
            (
                "units[].faction",
                {
                    "schema": "vsroster/1",
                    "factions": [{"id": "vanguard", "team_color": "#3dadea"}],
                    "units": [{"asset_id": "ok_u", "faction": bad_id, "source_type": "vsvox", "source": trooper_src}],
                },
            ),
            (
                "units[].asset_id",
                {
                    "schema": "vsroster/1",
                    "factions": [{"id": "vanguard", "team_color": "#3dadea"}],
                    "units": [{"asset_id": bad_id, "faction": "vanguard", "source_type": "vsvox", "source": trooper_src}],
                },
            ),
        ]
        for label, manifest in roster_cases:
            st, body = await _asgi_json(server.app, "POST", "/api/v2/roster/build", {"manifest": manifest})
            self.assertEqual(st, 400, f"/api/v2/roster/build ({label}) returned {st}: {body}")

    async def test_pass10_import_sculta_bundle_rejects_malformed_glbs_http_400(self) -> None:
        import io
        import struct
        import numpy as np
        from PIL import Image

        def _make_glb(gltf_obj: dict[str, Any], bin_data: bytes = b"") -> bytes:
            json_raw = json.dumps(gltf_obj).encode("utf-8")
            json_raw += b" " * ((4 - (len(json_raw) % 4)) % 4)
            chunks = struct.pack("<II", len(json_raw), 0x4E4F534A) + json_raw
            if bin_data:
                bin_padded = bin_data + b"\x00" * ((4 - (len(bin_data) % 4)) % 4)
                chunks += struct.pack("<II", len(bin_padded), 0x004E4942) + bin_padded
            return struct.pack("<III", 0x46546C67, 2, 12 + len(chunks)) + chunks

        buf = io.BytesIO()
        Image.new("RGBA", (64, 16), (128, 128, 128, 255)).save(buf, format="PNG")
        tex_png = buf.getvalue()

        # 1) BufferView-less accessor with huge count=500_000_000
        bvless_glb = _make_glb(
            {
                "asset": {"version": "2.0"},
                "accessors": [{"componentType": 5126, "count": 500_000_000, "type": "VEC3"}],
                "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
            }
        )
        # 2) OOB sparse accessor index [999999] on count=3
        sparse_bin = struct.pack("<I", 999999) + np.array([1.0, 2.0, 3.0], dtype="<f4").tobytes()
        sparse_glb = _make_glb(
            {
                "asset": {"version": "2.0"},
                "buffers": [{"byteLength": len(sparse_bin)}],
                "bufferViews": [
                    {"buffer": 0, "byteOffset": 0, "byteLength": 4},
                    {"buffer": 0, "byteOffset": 4, "byteLength": 12},
                ],
                "accessors": [
                    {
                        "componentType": 5126,
                        "count": 3,
                        "type": "VEC3",
                        "sparse": {
                            "count": 1,
                            "indices": {"bufferView": 0, "componentType": 5125},
                            "values": {"bufferView": 1},
                        },
                    }
                ],
                "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
            },
            sparse_bin,
        )

        for fname, payload in (("huge_bvless.glb", bvless_glb), ("oob_sparse.glb", sparse_glb)):
            body, hdrs = _build_multipart(
                fields={"preset": "armor"},
                files={
                    "glb_file": (fname, payload, "model/gltf-binary"),
                    "texture_sheet": ("views_hd.png", tex_png, "image/png"),
                },
            )
            st, _rh, raw = await _asgi_call(
                server.app, "POST", "/api/import-sculta-bundle", body=body, headers=hdrs
            )
            self.assertEqual(
                st,
                400,
                f"Expected HTTP 400 for {fname}, got {st}: {raw.decode('utf-8', errors='ignore')}",
            )
            self.assertIn("Invalid Sculta 3D bundle or mesh", raw.decode("utf-8", errors="ignore"))

    async def test_pass11_image_decompression_bombs_rejected_http_400(self) -> None:
        import struct
        import tempfile
        import warnings
        import zlib
        from PIL import Image

        def _make_solid_rgba_png(w: int, h: int) -> bytes:
            comp = zlib.compressobj(level=1)
            row = b"\x00" + b"\x00" * (w * 4)
            idat = b"".join([comp.compress(row) for _ in range(h)] + [comp.flush()])

            def _chunk(tag: bytes, data: bytes) -> bytes:
                return (
                    struct.pack(">I", len(data))
                    + tag
                    + data
                    + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
                )

            ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
            return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")

        bombs = [
            ("bomb_8k.png", _make_solid_rgba_png(8000, 8000)),
            ("bomb_16k.png", _make_solid_rgba_png(16384, 16384)),
        ]
        with tempfile.TemporaryDirectory() as tmp_up:
            tmp_up_path = Path(tmp_up)
            with patch.object(server, "UPLOADS_DIR", tmp_up_path):
                with warnings.catch_warnings(record=True) as caught:
                    warnings.simplefilter("always")
                    for fname, png_bytes in bombs:
                        # POST /api/v2/ref/refine
                        body, hdrs = _build_multipart(
                            files={"ref_file": (fname, png_bytes, "image/png")},
                        )
                        st, _rh, raw = await _asgi_call(
                            server.app, "POST", "/api/v2/ref/refine", body=body, headers=hdrs
                        )
                        self.assertEqual(
                            st,
                            400,
                            f"/api/v2/ref/refine {fname} returned {st}: {raw.decode('utf-8', errors='ignore')}",
                        )

                        # POST /api/upload
                        body, hdrs = _build_multipart(
                            files={"file": (fname, png_bytes, "image/png")},
                        )
                        st, _rh, raw = await _asgi_call(
                            server.app, "POST", "/api/upload", body=body, headers=hdrs
                        )
                        self.assertEqual(
                            st,
                            400,
                            f"/api/upload {fname} returned {st}: {raw.decode('utf-8', errors='ignore')}",
                        )

                    self.assertEqual(list(tmp_up_path.iterdir()), [], "Rejected bomb upload leaked file into UPLOADS_DIR")
                    bomb_warns = [w for w in caught if issubclass(w.category, Image.DecompressionBombWarning)]
                    res_warns = [w for w in caught if issubclass(w.category, ResourceWarning)]
                    self.assertEqual(bomb_warns, [], f"Unexpected DecompressionBombWarning: {bomb_warns}")
                    self.assertEqual(res_warns, [], f"Unexpected ResourceWarning: {res_warns}")

    async def test_pass11_import_sculta_bundle_cleans_up_on_invalid_glb(self) -> None:
        import io
        import struct
        import tempfile
        from PIL import Image

        def _make_glb(gltf_obj: dict[str, Any]) -> bytes:
            json_raw = json.dumps(gltf_obj).encode("utf-8")
            json_raw += b" " * ((4 - (len(json_raw) % 4)) % 4)
            chunks = struct.pack("<II", len(json_raw), 0x4E4F534A) + json_raw
            return struct.pack("<III", 0x46546C67, 2, 12 + len(chunks)) + chunks

        buf = io.BytesIO()
        Image.new("RGBA", (64, 16), (128, 128, 128, 255)).save(buf, format="PNG")
        tex_png = buf.getvalue()
        bad_glb = _make_glb(
            {
                "asset": {"version": "2.0"},
                "accessors": [{"componentType": 5126, "count": 500_000_000, "type": "VEC3"}],
                "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
            }
        )

        with tempfile.TemporaryDirectory() as tmp_sculta:
            tmp_sculta_path = Path(tmp_sculta)
            before_sessions = set(server._SCULTA_SESSIONS.keys())
            with patch.object(server, "SCULTA_UPLOADS_DIR", tmp_sculta_path):
                body, hdrs = _build_multipart(
                    fields={"preset": "armor"},
                    files={
                        "glb_file": ("invalid_bomb.glb", bad_glb, "model/gltf-binary"),
                        "texture_sheet": ("views_hd.png", tex_png, "image/png"),
                    },
                )
                st, _rh, raw = await _asgi_call(
                    server.app, "POST", "/api/import-sculta-bundle", body=body, headers=hdrs
                )
                self.assertEqual(
                    st,
                    400,
                    f"Expected HTTP 400 for invalid GLB, got {st}: {raw.decode('utf-8', errors='ignore')}",
                )
                self.assertEqual(
                    list(tmp_sculta_path.iterdir()),
                    [],
                    "Failed /api/import-sculta-bundle leaked directory into SCULTA_UPLOADS_DIR",
                )
                self.assertEqual(
                    set(server._SCULTA_SESSIONS.keys()),
                    before_sessions,
                    "Failed /api/import-sculta-bundle leaked entry into _SCULTA_SESSIONS",
                )


if __name__ == "__main__":
    unittest.main()
