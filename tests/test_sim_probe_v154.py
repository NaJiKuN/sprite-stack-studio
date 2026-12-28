"""Unit tests for v1.5.4 deterministic sim-probe CLI/runner and VERSION bump."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CLI_PY = REPO_ROOT / "cli.py"
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))


class TestSimProbeV154(unittest.TestCase):
    def _run_probe(self, *extra_args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(CLI_PY), "sim-probe", *extra_args],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )

    def test_version_matches_app_version(self) -> None:
        version_text = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertTrue(bool(version_text))
        import engine

        self.assertEqual(engine.APP_VERSION, version_text)

    def test_sim_probe_2p_determinism(self) -> None:
        proc1 = self._run_probe("--factions", "vanguard,synapse", "--ticks", "120", "--json")
        self.assertEqual(proc1.returncode, 0, msg=f"stdout={proc1.stdout}\nstderr={proc1.stderr}")
        res1 = json.loads(proc1.stdout)

        proc2 = self._run_probe("--factions", "vanguard,synapse", "--ticks", "120", "--json")
        self.assertEqual(proc2.returncode, 0, msg=f"stdout={proc2.stdout}\nstderr={proc2.stderr}")
        res2 = json.loads(proc2.stdout)

        self.assertIs(res1.get("ok"), True)
        self.assertIs(res2.get("ok"), True)
        self.assertEqual(res1["factions"], ["vanguard", "synapse"])
        self.assertEqual(res1["ticks"], 120)
        self.assertEqual(type(res1["ticks"]), int)
        self.assertEqual(type(res1["elapsed_ms"]), int)
        self.assertRegex(res1["lockstep_hash"], r"^[0-9a-f]{16}$")
        self.assertEqual(res1["lockstep_hash"], res2["lockstep_hash"])
        self.assertEqual(res1["winner"], res2["winner"])
        self.assertEqual(res1["victory_state"], res2["victory_state"])
        self.assertEqual(res1["per_faction"], res2["per_faction"])

        for fid in ("vanguard", "synapse"):
            self.assertIn(fid, res1["per_faction"])
            pf = res1["per_faction"][fid]
            for int_field in ("alive_units", "alive_buildings", "credits", "power_net", "tech_tier"):
                self.assertIn(int_field, pf)
                self.assertEqual(type(pf[int_field]), int)
            self.assertIsInstance(pf.get("tech_tags"), list)
            self.assertEqual(pf["tech_tags"], sorted(pf["tech_tags"]))

    def test_sim_probe_3ffa(self) -> None:
        proc = self._run_probe("--factions", "vanguard,synapse,nomad", "--ticks", "120", "--json")
        self.assertEqual(proc.returncode, 0, msg=f"stdout={proc.stdout}\nstderr={proc.stderr}")
        res = json.loads(proc.stdout)

        self.assertIs(res.get("ok"), True)
        self.assertEqual(res["factions"], ["vanguard", "synapse", "nomad"])
        self.assertEqual(res["ticks"], 120)
        self.assertRegex(res["lockstep_hash"], r"^[0-9a-f]{16}$")
        self.assertIn("victory_state", res)
        self.assertIn("winner", res)
        for fid in ("vanguard", "synapse", "nomad"):
            self.assertIn(fid, res["per_faction"])
            pf = res["per_faction"][fid]
            self.assertGreaterEqual(pf["alive_units"] + pf["alive_buildings"], 0)
            self.assertEqual(type(pf["credits"]), int)
            self.assertEqual(type(pf["power_net"]), int)
            self.assertIsInstance(pf["tech_tags"], list)

    def test_sim_probe_invalid_faction_fails_cleanly(self) -> None:
        proc = self._run_probe("--factions", "vanguard,bogus_faction", "--ticks", "10", "--json")
        self.assertNotEqual(proc.returncode, 0)
        res = json.loads(proc.stdout)
        self.assertIs(res.get("ok"), False)
        self.assertIn("error", res)


if __name__ == "__main__":
    unittest.main()
