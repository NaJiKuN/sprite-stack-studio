import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

// Guard 5 prerequisite: importing the CLI module must not invoke main() or mutate exitCode.
import {
  AGENTS,
  MANIFEST_FILENAME,
  MANIFEST_SCHEMA,
  parseFrontmatter,
  safeLstat,
} from "../bin/voxelstack-skills.mjs";
assert.equal(process.exitCode, undefined, "ESM import must not execute CLI main()");

const TEST_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(TEST_DIR, "..");
const CLI_PATH = path.join(REPO_ROOT, "bin", "voxelstack-skills.mjs");
const PKG_JSON = JSON.parse(fs.readFileSync(path.join(REPO_ROOT, "package.json"), "utf8"));
const PACKAGE_VERSION = PKG_JSON.version;

const EXPECTED_SKILLS = Object.freeze([
  "voxelstack-2d-engine",
  "voxelstack-ai-craft-mcp",
  "voxelstack-godot-path-b",
  "voxelstack-maps-rosters-web",
  "voxelstack-sprite-stacking",
  "voxelstack-studio",
  "voxelstack-vfx-motion-tactical",
]);

const EXPECTED_AGENT_PATHS = Object.freeze({
  antigravity: { project: ".agents/skills", global: ".gemini/config/skills" },
  claude: { project: ".claude/skills", global: ".claude/skills" },
  cursor: { project: ".cursor/skills", global: ".cursor/skills" },
  codex: { project: ".codex/skills", global: ".codex/skills" },
  windsurf: { project: ".windsurf/skills", global: ".codeium/windsurf/skills" },
  copilot: { project: ".github/skills", global: ".copilot/skills" },
  cline: { project: ".cline/skills", global: ".cline/skills" },
  opencode: { project: ".opencode/skills", global: ".config/opencode/skills" },
});

function withTempDir(prefix, fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  try {
    return fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function runCliProc(args, { cwd = REPO_ROOT, env = process.env } = {}) {
  return spawnSync(process.execPath, [CLI_PATH, ...args], {
    cwd,
    env,
    encoding: "utf8",
    timeout: 20000,
  });
}

function parseJsonStdout(res, label) {
  assert.doesNotThrow(
    () => JSON.parse(res.stdout),
    `${label}: expected valid JSON stdout, got:\nSTDOUT:\n${res.stdout}\nSTDERR:\n${res.stderr}`
  );
  return JSON.parse(res.stdout);
}

function collectFilesRecursive(rootDir, baseDir = rootDir) {
  const out = [];
  if (!fs.existsSync(rootDir)) return out;
  for (const entry of fs.readdirSync(rootDir, { withFileTypes: true })) {
    const full = path.join(rootDir, entry.name);
    if (entry.isDirectory()) {
      out.push(...collectFilesRecursive(full, baseDir));
    } else {
      out.push(path.relative(baseDir, full).split(path.sep).join("/"));
    }
  }
  return out.sort();
}

function assertSortedKeysDeep(value, trail = "$") {
  if (Array.isArray(value)) {
    value.forEach((item, idx) => assertSortedKeysDeep(item, `${trail}[${idx}]`));
    return;
  }
  if (value !== null && typeof value === "object") {
    const keys = Object.keys(value);
    const sorted = [...keys].sort();
    assert.deepEqual(keys, sorted, `Keys not sorted at ${trail}`);
    for (const key of keys) {
      assertSortedKeysDeep(value[key], `${trail}.${key}`);
    }
  }
}

function assertNoManifestInsideRepoSkills() {
  const repoSkillsDir = path.join(REPO_ROOT, "skills");
  assert.equal(safeLstat(path.join(repoSkillsDir, MANIFEST_FILENAME)), null);
  for (const skill of EXPECTED_SKILLS) {
    assert.equal(
      safeLstat(path.join(repoSkillsDir, skill, MANIFEST_FILENAME)),
      null,
      `Manifest must never be written inside source skills/${skill}/`
    );
  }
}

// ---------------------------------------------------------------------------
// 1. list --json & --version
// ---------------------------------------------------------------------------

test("list --json returns all 7 valid skills and matching packageVersion", () => {
  const res = runCliProc(["list", "--json"]);
  assert.equal(res.status, 0, res.stderr);
  const data = parseJsonStdout(res, "list --json");

  assert.equal(data.ok, true);
  assert.equal(data.packageVersion, PACKAGE_VERSION);
  assert.ok(Array.isArray(data.skills));

  const names = data.skills.map((s) => s.name).sort();
  assert.deepEqual(names, [...EXPECTED_SKILLS]);

  for (const skill of data.skills) {
    assert.equal(typeof skill.description, "string");
    assert.ok(skill.description.trim().length > 0, `${skill.name}: empty description`);
    assert.equal(typeof skill.lines, "number");
    assert.ok(skill.lines > 0 && skill.lines <= 140, `${skill.name}: lines=${skill.lines} > 140`);
    assert.equal(typeof skill.references, "number");
    assert.ok(skill.references >= 2, `${skill.name}: references=${skill.references} < 2`);
  }
});

test("list human output and --version / -v match package.json", () => {
  const human = runCliProc(["list"]);
  assert.equal(human.status, 0, human.stderr);
  for (const name of EXPECTED_SKILLS) {
    assert.ok(human.stdout.includes(name), `list output missing ${name}`);
  }

  for (const flag of ["--version", "-v"]) {
    const res = runCliProc([flag]);
    assert.equal(res.status, 0, res.stderr);
    assert.equal(res.stdout.trim(), PACKAGE_VERSION);
  }
});

// ---------------------------------------------------------------------------
// 2. install (copy, symlink, --dry-run, selective, 8 agents + all, project/global)
// ---------------------------------------------------------------------------

test("install --dry-run creates zero files or directories for project and global scopes", () => {
  withTempDir("vs-skills-dry-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    const fakeHome = path.join(tmp, "home");
    fs.mkdirSync(projectDir, { recursive: true });
    fs.mkdirSync(fakeHome, { recursive: true });
    const env = { ...process.env, HOME: fakeHome };

    const cases = [
      ["install", "--agent", "all", "--scope", "project", "--mode", "copy", "--cwd", projectDir, "--dry-run", "--json"],
      ["install", "--agent", "all", "--scope", "project", "--mode", "symlink", "--cwd", projectDir, "--dry-run", "--json"],
      ["install", "--agent", "all", "--scope", "global", "--mode", "copy", "--cwd", projectDir, "--dry-run", "--json"],
    ];

    for (const args of cases) {
      const res = runCliProc(args, { env });
      assert.equal(res.status, 0, res.stderr);
      const data = parseJsonStdout(res, args.join(" "));
      assert.equal(data.ok, true);
      assert.equal(data.dryRun, true);
      assert.equal(data.results.length, 8);
      assert.deepEqual(fs.readdirSync(projectDir), []);
      assert.deepEqual(fs.readdirSync(fakeHome), []);
    }
  });
});

test("install copies to exact directories for all 8 agents individually and --agent all (project & global)", () => {
  assert.deepEqual(AGENTS, EXPECTED_AGENT_PATHS);
  const agentNames = Object.keys(EXPECTED_AGENT_PATHS);

  // Individual project & global installs
  withTempDir("vs-skills-agents-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    const fakeHome = path.join(tmp, "home");
    fs.mkdirSync(projectDir, { recursive: true });
    fs.mkdirSync(fakeHome, { recursive: true });
    const env = { ...process.env, HOME: fakeHome };

    for (const agent of agentNames) {
      const pRes = runCliProc(
        ["install", "--agent", agent, "--scope", "project", "--mode", "copy", "--cwd", projectDir, "--json"],
        { env }
      );
      assert.equal(pRes.status, 0, `project ${agent}: ${pRes.stderr}`);
      const pRoot = path.join(projectDir, EXPECTED_AGENT_PATHS[agent].project);
      assert.ok(fs.statSync(path.join(pRoot, MANIFEST_FILENAME)).isFile());
      for (const skill of EXPECTED_SKILLS) {
        const dest = path.join(pRoot, skill);
        assert.equal(fs.lstatSync(dest).isDirectory(), true);
        assert.equal(fs.lstatSync(dest).isSymbolicLink(), false);
        assert.ok(fs.statSync(path.join(dest, "SKILL.md")).isFile());
      }

      const gRes = runCliProc(
        ["install", "--agent", agent, "--scope", "global", "--mode", "copy", "--cwd", projectDir, "--json"],
        { env }
      );
      assert.equal(gRes.status, 0, `global ${agent}: ${gRes.stderr}`);
      const gRoot = path.join(fakeHome, EXPECTED_AGENT_PATHS[agent].global);
      assert.ok(fs.statSync(path.join(gRoot, MANIFEST_FILENAME)).isFile());
      for (const skill of EXPECTED_SKILLS) {
        const dest = path.join(gRoot, skill);
        assert.equal(fs.lstatSync(dest).isDirectory(), true);
        assert.ok(fs.statSync(path.join(dest, "SKILL.md")).isFile());
      }
    }
  });

  // --agent all in clean project & isolated HOME
  withTempDir("vs-skills-all-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    const fakeHome = path.join(tmp, "home");
    fs.mkdirSync(projectDir, { recursive: true });
    fs.mkdirSync(fakeHome, { recursive: true });
    const env = { ...process.env, HOME: fakeHome };

    const pAll = runCliProc(
      ["install", "--agent", "all", "--scope", "project", "--cwd", projectDir, "--json"],
      { env }
    );
    assert.equal(pAll.status, 0, pAll.stderr);
    const pData = parseJsonStdout(pAll, "install --agent all project");
    assert.equal(pData.results.length, 8);
    for (const agent of agentNames) {
      const targetRoot = path.join(projectDir, EXPECTED_AGENT_PATHS[agent].project);
      assert.ok(fs.statSync(path.join(targetRoot, MANIFEST_FILENAME)).isFile());
      for (const skill of EXPECTED_SKILLS) {
        assert.ok(fs.statSync(path.join(targetRoot, skill, "SKILL.md")).isFile());
      }
    }

    const gAll = runCliProc(
      ["install", "--agent", "all", "--scope", "global", "--cwd", projectDir, "--json"],
      { env }
    );
    assert.equal(gAll.status, 0, gAll.stderr);
    const gData = parseJsonStdout(gAll, "install --agent all global");
    assert.equal(gData.results.length, 8);
    for (const agent of agentNames) {
      const targetRoot = path.join(fakeHome, EXPECTED_AGENT_PATHS[agent].global);
      assert.ok(fs.statSync(path.join(targetRoot, MANIFEST_FILENAME)).isFile());
      for (const skill of EXPECTED_SKILLS) {
        assert.ok(fs.statSync(path.join(targetRoot, skill, "SKILL.md")).isFile());
      }
    }
  });
});

test("install --mode symlink writes manifest in targetRoot and never inside source skills/", () => {
  withTempDir("vs-skills-symlink-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    fs.mkdirSync(projectDir, { recursive: true });

    const res = runCliProc([
      "install",
      "--agent",
      "claude",
      "--scope",
      "project",
      "--mode",
      "symlink",
      "--skills",
      "voxelstack-2d-engine,voxelstack-studio",
      "--cwd",
      projectDir,
      "--json",
    ]);
    assert.equal(res.status, 0, res.stderr);

    const targetRoot = path.join(projectDir, ".claude/skills");
    const manifestPath = path.join(targetRoot, MANIFEST_FILENAME);
    assert.ok(fs.lstatSync(manifestPath).isFile());
    const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
    assert.deepEqual(Object.keys(manifest.skills), ["voxelstack-2d-engine", "voxelstack-studio"]);
    assert.equal(manifest.skills["voxelstack-2d-engine"].mode, "symlink");
    assert.equal(manifest.skills["voxelstack-studio"].mode, "symlink");

    for (const skill of ["voxelstack-2d-engine", "voxelstack-studio"]) {
      const linkPath = path.join(targetRoot, skill);
      const st = fs.lstatSync(linkPath);
      assert.equal(st.isSymbolicLink(), true, `${skill} must be a symlink`);
      assert.equal(
        fs.realpathSync(linkPath),
        fs.realpathSync(path.join(REPO_ROOT, "skills", skill))
      );
      assert.equal(safeLstat(path.join(linkPath, MANIFEST_FILENAME)), null);
    }

    assert.equal(safeLstat(path.join(targetRoot, "voxelstack-godot-path-b")), null);
    assertNoManifestInsideRepoSkills();
  });
});

// ---------------------------------------------------------------------------
// 3. Guard 3 — Cumulative manifest merge, deterministic JSON & 3rd-party protection
// ---------------------------------------------------------------------------

test("Guard 3: cumulative selective install merges deterministically with zero timestamps or absolute paths", () => {
  withTempDir("vs-skills-manifest-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    fs.mkdirSync(projectDir, { recursive: true });
    const targetRoot = path.join(projectDir, ".agents/skills");
    const manifestPath = path.join(targetRoot, MANIFEST_FILENAME);

    const r1 = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-2d-engine", "--cwd", projectDir, "--json",
    ]);
    assert.equal(r1.status, 0, r1.stderr);

    const r2 = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-studio", "--cwd", projectDir, "--json",
    ]);
    assert.equal(r2.status, 0, r2.stderr);

    const rawFirst = fs.readFileSync(manifestPath, "utf8");
    const parsed = JSON.parse(rawFirst);
    assert.equal(parsed.schema, MANIFEST_SCHEMA);
    assert.equal(parsed.managedBy, "voxelstack-skills");
    assert.equal(parsed.version, PACKAGE_VERSION);
    assert.deepEqual(Object.keys(parsed.skills), ["voxelstack-2d-engine", "voxelstack-studio"]);
    assertSortedKeysDeep(parsed);

    // Re-running must yield byte-identical JSON.
    const r3 = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-studio", "--cwd", projectDir, "--json",
    ]);
    assert.equal(r3.status, 0, r3.stderr);
    const rawSecond = fs.readFileSync(manifestPath, "utf8");
    assert.equal(rawSecond, rawFirst, "Manifest must be byte-identical across re-runs");

    // Zero timestamps & zero local absolute paths.
    const forbiddenSubstrings = [
      "/tmp",
      "/root",
      os.tmpdir(),
      "C:\\",
      "C:/",
      REPO_ROOT,
      projectDir,
      "updatedAt",
      "createdAt",
      "installedAt",
      "timestamp",
    ];
    for (const token of forbiddenSubstrings) {
      assert.equal(
        rawFirst.includes(token),
        false,
        `Manifest must not contain "${token}":\n${rawFirst}`
      );
    }
    assert.equal(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(rawFirst), false, "Manifest must not contain ISO timestamps");

    // Add 3rd-party skill and verify uninstall only removes managed skills.
    const customDir = path.join(targetRoot, "my-custom-skill");
    const customMd = path.join(customDir, "SKILL.md");
    const customContent = "---\nname: my-custom-skill\ndescription: Custom third-party skill sentinel content.\n---\n# Custom\n";
    fs.mkdirSync(customDir, { recursive: true });
    fs.writeFileSync(customMd, customContent, "utf8");

    // Partial uninstall keeps the other managed skill and manifest.
    const u1 = runCliProc([
      "uninstall", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-studio", "--cwd", projectDir, "--json",
    ]);
    assert.equal(u1.status, 0, u1.stderr);
    const u1Data = parseJsonStdout(u1, "partial uninstall");
    assert.equal(u1Data.results[0].manifestDeleted, false);
    assert.deepEqual(u1Data.results[0].remainingManifestSkills, ["voxelstack-2d-engine"]);
    assert.equal(safeLstat(path.join(targetRoot, "voxelstack-studio")), null);
    assert.ok(safeLstat(path.join(targetRoot, "voxelstack-2d-engine")));
    assert.equal(fs.readFileSync(customMd, "utf8"), customContent);

    // Full uninstall removes remaining managed skill, deletes empty manifest, preserves 3rd-party skill byte-for-byte.
    const u2 = runCliProc([
      "uninstall", "--agent", "antigravity", "--scope", "project",
      "--cwd", projectDir, "--json",
    ]);
    assert.equal(u2.status, 0, u2.stderr);
    const u2Data = parseJsonStdout(u2, "full uninstall");
    assert.equal(u2Data.results[0].manifestDeleted, true);
    assert.deepEqual(u2Data.results[0].removed, ["voxelstack-2d-engine"]);
    assert.deepEqual(u2Data.results[0].skippedUnmanaged, ["my-custom-skill"]);
    assert.equal(safeLstat(manifestPath), null, "Empty manifest must be deleted");
    assert.equal(safeLstat(path.join(targetRoot, "voxelstack-2d-engine")), null);
    assert.equal(fs.readFileSync(customMd, "utf8"), customContent);
  });
});

test("Guard 3: unmanaged collision refuses without --force and succeeds with --force", () => {
  withTempDir("vs-skills-collision-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    const targetRoot = path.join(projectDir, ".agents/skills");
    const existingDir = path.join(targetRoot, "voxelstack-2d-engine");
    const existingMd = path.join(existingDir, "SKILL.md");
    const sentinel = "# User unmanaged content\n";
    fs.mkdirSync(existingDir, { recursive: true });
    fs.writeFileSync(existingMd, sentinel, "utf8");

    const refused = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-2d-engine", "--cwd", projectDir, "--json",
    ]);
    assert.notEqual(refused.status, 0);
    const refusedData = parseJsonStdout(refused, "collision refusal");
    assert.equal(refusedData.ok, false);
    assert.match(refusedData.error, /unmanaged/i);
    assert.equal(fs.readFileSync(existingMd, "utf8"), sentinel);

    const forced = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-2d-engine", "--cwd", projectDir, "--force", "--json",
    ]);
    assert.equal(forced.status, 0, forced.stderr);
    assert.equal(
      fs.readFileSync(existingMd, "utf8"),
      fs.readFileSync(path.join(REPO_ROOT, "skills/voxelstack-2d-engine/SKILL.md"), "utf8")
    );
  });
});

// ---------------------------------------------------------------------------
// 4. Guard 1 — _npx cache symlink block
// ---------------------------------------------------------------------------

test("Guard 1: _npx cache blocks --mode symlink unless --force, while --mode copy succeeds", () => {
  withTempDir("vs-skills-npx-", (tmp) => {
    const fakeNpxPkgRoot = path.join(tmp, "_npx", "deadbeef1234", "node_modules", "voxelstack-skills");
    fs.mkdirSync(fakeNpxPkgRoot, { recursive: true });
    fs.copyFileSync(path.join(REPO_ROOT, "package.json"), path.join(fakeNpxPkgRoot, "package.json"));
    fs.symlinkSync(path.join(REPO_ROOT, "skills"), path.join(fakeNpxPkgRoot, "skills"), "dir");

    const env = { ...process.env, VOXELSTACK_SKILLS_PACKAGE_ROOT: fakeNpxPkgRoot };
    const projectBlocked = path.join(tmp, "proj-blocked");
    const projectCopy = path.join(tmp, "proj-copy");
    const projectForced = path.join(tmp, "proj-forced");
    fs.mkdirSync(projectBlocked, { recursive: true });
    fs.mkdirSync(projectCopy, { recursive: true });
    fs.mkdirSync(projectForced, { recursive: true });

    const blocked = runCliProc(
      ["install", "--agent", "cursor", "--scope", "project", "--mode", "symlink", "--cwd", projectBlocked, "--json"],
      { env }
    );
    assert.notEqual(blocked.status, 0);
    const blockedData = parseJsonStdout(blocked, "_npx symlink block");
    assert.equal(blockedData.ok, false);
    assert.match(blockedData.error, /_npx/i);
    assert.match(blockedData.error, /copy/i);
    assert.deepEqual(fs.readdirSync(projectBlocked), []);

    const copied = runCliProc(
      ["install", "--agent", "cursor", "--scope", "project", "--mode", "copy", "--cwd", projectCopy, "--json"],
      { env }
    );
    assert.equal(copied.status, 0, copied.stderr);
    assert.equal(
      fs.lstatSync(path.join(projectCopy, ".cursor/skills/voxelstack-studio")).isDirectory(),
      true
    );

    const forced = runCliProc(
      ["install", "--agent", "cursor", "--scope", "project", "--mode", "symlink", "--force", "--cwd", projectForced, "--json"],
      { env }
    );
    assert.equal(forced.status, 0, forced.stderr);
    assert.equal(
      fs.lstatSync(path.join(projectForced, ".cursor/skills/voxelstack-studio")).isSymbolicLink(),
      true
    );
  });
});

// ---------------------------------------------------------------------------
// 5. Guard 2 — Broken symlink safety (lstatSync)
// ---------------------------------------------------------------------------

test("Guard 2: broken symlinks are detected by doctor, guarded on install, and cleanly handled on --force / uninstall", () => {
  withTempDir("vs-skills-broken-", (tmp) => {
    const projectDir = path.join(tmp, "proj");
    const targetRoot = path.join(projectDir, ".agents/skills");
    fs.mkdirSync(targetRoot, { recursive: true });

    const unmanagedLink = path.join(targetRoot, "voxelstack-studio");
    fs.symlinkSync(path.join(tmp, "does-not-exist-outside"), unmanagedLink, "dir");
    assert.equal(safeLstat(unmanagedLink)?.isSymbolicLink(), true);

    // doctor detects broken_symlink and exits non-zero.
    const doc1 = runCliProc([
      "doctor", "--agent", "antigravity", "--scope", "project", "--cwd", projectDir, "--json",
    ]);
    assert.notEqual(doc1.status, 0);
    const doc1Data = parseJsonStdout(doc1, "doctor broken symlink");
    assert.equal(doc1Data.ok, false);
    const studioStatus = doc1Data.targets[0].skills.find((s) => s.name === "voxelstack-studio");
    assert.equal(studioStatus?.status, "broken_symlink");
    assert.equal(studioStatus?.ok, false);

    // install refuses unmanaged broken symlink without --force.
    const refused = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-studio", "--cwd", projectDir, "--json",
    ]);
    assert.notEqual(refused.status, 0);
    const refusedData = parseJsonStdout(refused, "install broken symlink refusal");
    assert.match(refusedData.error, /broken symlink/i);
    assert.equal(safeLstat(unmanagedLink)?.isSymbolicLink(), true);

    // install --force cleanly replaces broken symlink (zero EEXIST).
    const replaced = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-studio", "--cwd", projectDir, "--force", "--json",
    ]);
    assert.equal(replaced.status, 0, replaced.stderr);
    assert.equal(safeLstat(unmanagedLink)?.isDirectory(), true);
    assert.equal(safeLstat(unmanagedLink)?.isSymbolicLink(), false);
    assert.ok(fs.statSync(path.join(unmanagedLink, "SKILL.md")).isFile());

    // Now prepare managed broken symlink, package-pointing broken symlink, and external unmanaged broken symlink.
    const managedInstall = runCliProc([
      "install", "--agent", "antigravity", "--scope", "project",
      "--skills", "voxelstack-2d-engine", "--mode", "symlink", "--cwd", projectDir, "--json",
    ]);
    assert.equal(managedInstall.status, 0, managedInstall.stderr);
    const managedLink = path.join(targetRoot, "voxelstack-2d-engine");
    fs.unlinkSync(managedLink);
    fs.symlinkSync(path.join(tmp, "gone-managed-target"), managedLink, "dir");

    const pkgBrokenLink = path.join(targetRoot, "voxelstack-maps-rosters-web");
    fs.symlinkSync(path.join(REPO_ROOT, "skills", "voxelstack-maps-rosters-web-deleted"), pkgBrokenLink, "dir");

    const externalBrokenLink = path.join(targetRoot, "voxelstack-godot-path-b");
    fs.symlinkSync(path.join(tmp, "gone-external-target"), externalBrokenLink, "dir");

    // doctor flags all three broken symlinks.
    const doc2 = runCliProc([
      "doctor", "--agent", "antigravity", "--scope", "project", "--cwd", projectDir, "--json",
    ]);
    assert.notEqual(doc2.status, 0);
    const doc2Data = parseJsonStdout(doc2, "doctor multiple broken symlinks");
    const brokenNames = doc2Data.targets[0].skills
      .filter((s) => s.status === "broken_symlink")
      .map((s) => s.name)
      .sort();
    assert.deepEqual(brokenNames, [
      "voxelstack-2d-engine",
      "voxelstack-godot-path-b",
      "voxelstack-maps-rosters-web",
    ]);

    // uninstall removes managed + package-pointing broken symlinks, preserves unmanaged external broken symlink.
    const un = runCliProc([
      "uninstall", "--agent", "antigravity", "--scope", "project", "--cwd", projectDir, "--json",
    ]);
    assert.equal(un.status, 0, un.stderr);
    const unData = parseJsonStdout(un, "uninstall broken symlinks");
    assert.equal(safeLstat(managedLink), null);
    assert.equal(safeLstat(pkgBrokenLink), null);
    assert.equal(safeLstat(path.join(targetRoot, "voxelstack-studio")), null);
    assert.equal(safeLstat(path.join(targetRoot, MANIFEST_FILENAME)), null);
    assert.equal(safeLstat(externalBrokenLink)?.isSymbolicLink(), true, "Unmanaged external broken symlink must be preserved");
    assert.deepEqual(unData.results[0].removedBrokenSymlinks.sort(), [
      "voxelstack-2d-engine",
      "voxelstack-maps-rosters-web",
    ]);
    assert.ok(unData.results[0].skippedUnmanaged.includes("voxelstack-godot-path-b"));
  });
});

// ---------------------------------------------------------------------------
// 6. Guard 4 — Self-install collision guard (.agents/skills.json)
// ---------------------------------------------------------------------------

test("Guard 4: repo root .agents/skills.json blocks self-install without --force and doctor reports autoDiscovered", () => {
  const manifestPath = path.join(REPO_ROOT, ".agents/skills", MANIFEST_FILENAME);
  const skillsDirPath = path.join(REPO_ROOT, ".agents/skills");
  const hadManifestBefore = safeLstat(manifestPath) !== null;
  const hadSkillsDirBefore = safeLstat(skillsDirPath) !== null;

  const refused = runCliProc([
    "install", "--agent", "antigravity", "--scope", "project", "--cwd", REPO_ROOT, "--json",
  ]);
  assert.notEqual(refused.status, 0);
  const refusedData = parseJsonStdout(refused, "self-install guard");
  assert.equal(refusedData.ok, false);
  assert.match(refusedData.error, /skills\.json/i);

  const dryForced = runCliProc([
    "install", "--agent", "antigravity", "--scope", "project",
    "--cwd", REPO_ROOT, "--force", "--dry-run", "--json",
  ]);
  assert.equal(dryForced.status, 0, dryForced.stderr);
  const dryForcedData = parseJsonStdout(dryForced, "self-install --force --dry-run");
  assert.equal(dryForcedData.ok, true);
  assert.equal(dryForcedData.dryRun, true);
  assert.equal(safeLstat(manifestPath) !== null, hadManifestBefore);
  assert.equal(safeLstat(skillsDirPath) !== null, hadSkillsDirBefore);

  const doc = runCliProc([
    "doctor", "--agent", "antigravity", "--scope", "project", "--cwd", REPO_ROOT, "--json",
  ]);
  assert.equal(doc.status, 0, doc.stdout + "\n" + doc.stderr);
  const docData = parseJsonStdout(doc, "doctor repo root");
  assert.equal(docData.ok, true);
  assert.equal(docData.packageSkills.ok, true);
  assert.equal(docData.packageSkills.count, EXPECTED_SKILLS.length);
  assert.equal(docData.environment.mcpReady, true);
  assert.equal(docData.targets[0].autoDiscovered, true);
  assert.equal(docData.targets[0].ok, true);
});

// ---------------------------------------------------------------------------
// 7. Guard 5 — Multi-line YAML parseFrontmatter + Security / Input validation
// ---------------------------------------------------------------------------

test("Guard 5: ESM import of bin/voxelstack-skills.mjs does not execute CLI main()", () => {
  const res = spawnSync(
    process.execPath,
    [
      "--input-type=module",
      "-e",
      'import { parseFrontmatter } from "./bin/voxelstack-skills.mjs"; process.stdout.write(typeof parseFrontmatter);',
    ],
    { cwd: REPO_ROOT, encoding: "utf8", timeout: 10000 }
  );
  assert.equal(res.status, 0, res.stderr);
  assert.equal(res.stdout, "function");
  assert.equal(res.stderr, "");
});

test("Guard 5: parseFrontmatter handles >, >-, |, |-, quotes, escapes, and comment-only values", () => {
  const foldedClip = parseFrontmatter([
    "---",
    "name: demo-folded",
    "description: >",
    "  First line",
    "  second line.",
    "",
    "  Second paragraph.",
    "---",
    "# Body",
  ].join("\n"));
  assert.equal(foldedClip.name, "demo-folded");
  assert.equal(foldedClip.description, "First line second line.\nSecond paragraph.\n");

  const foldedStrip = parseFrontmatter([
    "---",
    "name: demo-folded-strip",
    "description: >-",
    "  Alpha beta",
    "  gamma delta.",
    "---",
  ].join("\n"));
  assert.equal(foldedStrip.description, "Alpha beta gamma delta.");

  const literalClip = parseFrontmatter([
    "---",
    "name: demo-literal",
    "description: |",
    "  Line one",
    "  Line two",
    "---",
  ].join("\n"));
  assert.equal(literalClip.description, "Line one\nLine two\n");

  const literalStrip = parseFrontmatter([
    "---",
    "name: demo-literal-strip",
    "description: |-",
    "  Row A",
    "  Row B",
    "---",
  ].join("\n"));
  assert.equal(literalStrip.description, "Row A\nRow B");

  const quoted = parseFrontmatter([
    "\uFEFF---",
    'name: "demo-quoted" # trailing comment',
    'description: "Hello #not-comment \\"world\\"\\nnext"',
    "single: 'It''s a #literal test' # stripped",
    "comment_only: # nothing here",
    "---",
  ].join("\r\n"));
  assert.equal(quoted.name, "demo-quoted");
  assert.equal(quoted.description, 'Hello #not-comment "world"\nnext');
  assert.equal(quoted.single, "It's a #literal test");
  assert.equal(quoted.comment_only, "");
});

test("security and input validation reject path traversal and malformed CLI arguments", () => {
  const invalidCases = [
    ["install", "--skills", "../etc"],
    ["install", "--skills", "voxelstack-studio/../../x"],
    ["install", "--skills", "voxelstack-studio,../etc"],
    ["install", "--agent", "../bad"],
    ["install", "--cwd", "--dry-run"],
    ["install", "--cwd", ""],
    ["install", "--cwd="],
    ["install", "--scope", "system"],
    ["install", "--mode", "hardlink"],
    ["unknown-cmd"],
    ["list", "--unknown-flag"],
    ["list", "unexpected-positional"],
  ];

  for (const args of invalidCases) {
    const res = runCliProc(args);
    assert.notEqual(
      res.status,
      0,
      `Expected non-zero exit for args: ${JSON.stringify(args)}\nSTDOUT: ${res.stdout}\nSTDERR: ${res.stderr}`
    );
  }
});

// ---------------------------------------------------------------------------
// 8. npm pack --dry-run --json exact inventory & zero leaks
// ---------------------------------------------------------------------------

test("npm pack --dry-run --json contains exact expected inventory and zero leaked repo files", () => {
  const res = spawnSync("npm", ["pack", "--dry-run", "--json"], {
    cwd: REPO_ROOT,
    encoding: "utf8",
    timeout: 30000,
  });
  assert.equal(res.status, 0, res.stderr);
  const parsed = JSON.parse(res.stdout);
  assert.ok(Array.isArray(parsed) && parsed.length === 1);
  const packedPaths = parsed[0].files.map((f) => f.path).sort();

  const repoSkillFiles = collectFilesRecursive(path.join(REPO_ROOT, "skills")).map(
    (rel) => `skills/${rel}`
  );
  assert.ok(
    repoSkillFiles.length >= 25,
    `Expected >= 25 files under skills/, got ${repoSkillFiles.length}`
  );

  const expectedFiles = [
    "LICENSE",
    "README.md",
    "VERSION",
    "bin/voxelstack-skills.mjs",
    "package.json",
    ...repoSkillFiles,
  ].sort();

  assert.deepEqual(packedPaths, expectedFiles);

  const forbiddenPrefixes = [
    "tests/",
    "adapters/",
    "exports/",
    "uploads/",
    "docs/media/",
    ".agents/",
  ];
  for (const p of packedPaths) {
    for (const prefix of forbiddenPrefixes) {
      assert.equal(p.startsWith(prefix), false, `Packed archive leaked forbidden path: ${p}`);
    }
  }
});

// ---------------------------------------------------------------------------
// 9. v1.8.0 mcp-config & capabilities CLI commands + security guards
// ---------------------------------------------------------------------------

test("mcp-config generates validated client config, writes/merges cleanly, and rejects traversal/_npx", () => {
  withTempDir("vs-mcp-cfg-", (tmp) => {
    const gameDir = path.join(tmp, "my_game");
    fs.mkdirSync(gameDir, { recursive: true });

    // Preview JSON for antigravity
    const prev = runCliProc([
      "mcp-config",
      "--client",
      "antigravity",
      "--repo",
      REPO_ROOT,
      "--allow-dir",
      gameDir,
      "--cwd",
      gameDir,
      "--json",
    ]);
    assert.equal(prev.status, 0, prev.stderr);
    const prevData = parseJsonStdout(prev, "mcp-config preview");
    assert.equal(prevData.ok, true);
    assert.equal(prevData.wrote, false);
    assert.equal(prevData.client, "antigravity");
    const srv = prevData.config.mcpServers["voxelstack-studio"];
    assert.equal(srv.command, "python3");
    assert.ok(srv.args[0].endsWith("scripts/voxelstack_mcp.py"));
    assert.ok(srv.args.includes("--allow-dir"));
    assert.equal(safeLstat(prevData.targetConfigPath), null);

    // Pre-populate .mcp.json with another server and verify --write merges non-destructively
    const claudeCfg = path.join(gameDir, ".mcp.json");
    fs.writeFileSync(
      claudeCfg,
      JSON.stringify({ mcpServers: { "other-tool": { command: "node", args: ["other.js"] } } }, null, 2),
      "utf8"
    );
    const wroteRes = runCliProc([
      "mcp-config",
      "--client",
      "claude",
      "--repo",
      REPO_ROOT,
      "--allow-dir",
      gameDir,
      "--cwd",
      gameDir,
      "--write",
      "--json",
    ]);
    assert.equal(wroteRes.status, 0, wroteRes.stderr);
    const wroteData = parseJsonStdout(wroteRes, "mcp-config write");
    assert.equal(wroteData.wrote, true);
    const merged = JSON.parse(fs.readFileSync(claudeCfg, "utf8"));
    assert.ok(merged.mcpServers["other-tool"], "Must preserve existing MCP server entries");
    assert.ok(merged.mcpServers["voxelstack-studio"], "Must write voxelstack-studio MCP entry");

    // Security rejections: traversal, _npx cache, non-studio repo, invalid client
    const badCases = [
      ["mcp-config", "--repo", "../../etc", "--cwd", gameDir, "--json"],
      ["mcp-config", "--repo", path.join(tmp, "_npx", "abc", "studio"), "--cwd", gameDir, "--json"],
      ["mcp-config", "--repo", gameDir, "--cwd", gameDir, "--json"],
      ["mcp-config", "--client", "unknown-client", "--repo", REPO_ROOT, "--json"],
      ["mcp-config", "--repo", REPO_ROOT, "--allow-dir", "../escape", "--cwd", gameDir, "--json"],
    ];
    for (const bad of badCases) {
      const r = runCliProc(bad);
      assert.notEqual(r.status, 0, `Expected mcp-config failure for ${JSON.stringify(bad)}`);
    }
  });
});

test("capabilities returns live Studio index in repo and standalone manifest outside repo", () => {
  const live = runCliProc(["capabilities", "--domain", "all", "--detail", "index", "--json"]);
  assert.equal(live.status, 0, live.stderr);
  const liveData = parseJsonStdout(live, "capabilities live");
  assert.equal(liveData.ok, true);
  assert.equal(liveData.mode, "studio_live");
  assert.equal(liveData.capabilities.counts.skills, EXPECTED_SKILLS.length);
  assert.equal(liveData.capabilities.counts.mcp_tools, 12);

  // Standalone fallback when packageRoot is isolated without scripts/voxelstack_mcp.py
  withTempDir("vs-caps-standalone-", (tmp) => {
    const fakePkg = path.join(tmp, "pkg");
    fs.mkdirSync(fakePkg, { recursive: true });
    fs.copyFileSync(path.join(REPO_ROOT, "package.json"), path.join(fakePkg, "package.json"));
    fs.symlinkSync(path.join(REPO_ROOT, "skills"), path.join(fakePkg, "skills"), "dir");
    const env = { ...process.env, VOXELSTACK_SKILLS_PACKAGE_ROOT: fakePkg };
    const st = runCliProc(["capabilities", "--cwd", tmp, "--json"], { cwd: tmp, env });
    assert.equal(st.status, 0, st.stderr);
    const stData = parseJsonStdout(st, "capabilities standalone");
    assert.equal(stData.ok, true);
    assert.equal(stData.mode, "packaged_standalone");
    assert.equal(stData.skillsCount, EXPECTED_SKILLS.length);
  });
});
