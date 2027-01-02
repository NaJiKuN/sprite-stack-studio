#!/usr/bin/env node
/**
 * VoxelStack Studio Agent Skills CLI (zero-dependency ESM installer).
 * Node.js >= 18 built-ins only.
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

export const AGENTS = Object.freeze({
  antigravity: Object.freeze({
    project: ".agents/skills",
    global: ".gemini/config/skills",
  }),
  claude: Object.freeze({
    project: ".claude/skills",
    global: ".claude/skills",
  }),
  cursor: Object.freeze({
    project: ".cursor/skills",
    global: ".cursor/skills",
  }),
  codex: Object.freeze({
    project: ".codex/skills",
    global: ".codex/skills",
  }),
  windsurf: Object.freeze({
    project: ".windsurf/skills",
    global: ".codeium/windsurf/skills",
  }),
  copilot: Object.freeze({
    project: ".github/skills",
    global: ".copilot/skills",
  }),
  cline: Object.freeze({
    project: ".cline/skills",
    global: ".cline/skills",
  }),
  opencode: Object.freeze({
    project: ".opencode/skills",
    global: ".config/opencode/skills",
  }),
});

export const AGENT_NAMES = Object.freeze(Object.keys(AGENTS));
export const SKILL_NAME_RE = /^[a-z0-9]+(-[a-z0-9]+)*$/;
export const MAX_SKILL_NAME_LENGTH = 64;
export const MAX_SKILL_LINES = 140;
export const MIN_DESCRIPTION_LENGTH = 30;
export const MAX_DESCRIPTION_LENGTH = 1024;
export const MANIFEST_FILENAME = ".voxelstack-skills-manifest.json";
export const MANIFEST_SCHEMA = "voxelstack-skills-manifest/1";

const VALID_SCOPES = new Set(["project", "global"]);
const VALID_MODES = new Set(["copy", "symlink"]);
const MCP_CLIENT_TARGETS = Object.freeze({
  antigravity: ".antigravity/mcp.json",
  claude: ".mcp.json",
  cursor: ".cursor/mcp.json",
  codex: ".codex/mcp.json",
  generic: "voxelstack-mcp.json",
});
const MCP_CLIENT_NAMES = Object.freeze(Object.keys(MCP_CLIENT_TARGETS));
const VALID_CAPABILITY_DETAILS = new Set(["index", "contract", "full"]);
const NPX_CACHE_RE = /(?:^|[/\\])_npx(?:[/\\]|$)/;
const FORBIDDEN_DOC_TOKENS = ["file://", "/tmp/", "/root/"];
const MD_LINK_RE = /\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g;

const SCRIPT_FILE_PATH = fileURLToPath(import.meta.url);
const DEFAULT_PACKAGE_ROOT = path.resolve(path.dirname(SCRIPT_FILE_PATH), "..");

/**
 * Like fs.lstatSync, but returns null on ENOENT (never follows symlinks).
 * Unlike fs.existsSync, broken symlinks return a valid Stats object.
 */
export function safeLstat(targetPath) {
  try {
    return fs.lstatSync(targetPath);
  } catch (err) {
    if (err && err.code === "ENOENT") {
      return null;
    }
    throw err;
  }
}

function safeRealpath(targetPath) {
  try {
    return fs.realpathSync(targetPath);
  } catch {
    return null;
  }
}

function resolveWithRealAncestor(inputPath) {
  const abs = path.resolve(inputPath);
  const trailing = [];
  let current = abs;

  while (true) {
    const stat = safeLstat(current);
    if (stat !== null) {
      const real = safeRealpath(current);
      if (real !== null) {
        return trailing.length > 0 ? path.join(real, ...trailing) : real;
      }
      // Broken symlink or unreadable target: walk up to its parent.
      const parent = path.dirname(current);
      if (parent === current) {
        return trailing.length > 0 ? path.join(current, ...trailing) : current;
      }
      trailing.unshift(path.basename(current));
      current = parent;
      continue;
    }
    const parent = path.dirname(current);
    if (parent === current) {
      return abs;
    }
    trailing.unshift(path.basename(current));
    current = parent;
  }
}

function isStrictlyInside(childPath, rootPath) {
  const rootWithSep = rootPath.endsWith(path.sep) ? rootPath : rootPath + path.sep;
  return childPath.startsWith(rootWithSep);
}

function isSameOrInside(candidatePath, rootPath) {
  return candidatePath === rootPath || isStrictlyInside(candidatePath, rootPath);
}

function isValidSkillName(name) {
  return (
    typeof name === "string" &&
    name.length > 0 &&
    name.length <= MAX_SKILL_NAME_LENGTH &&
    SKILL_NAME_RE.test(name)
  );
}

function isEscaped(str, index) {
  let backslashes = 0;
  for (let i = index - 1; i >= 0 && str[i] === "\\"; i--) {
    backslashes++;
  }
  return backslashes % 2 === 1;
}

function stripInlineComment(value) {
  let inSingle = false;
  let inDouble = false;
  for (let i = 0; i < value.length; i++) {
    const ch = value[i];
    if (ch === "'" && !inDouble) {
      if (inSingle && value[i + 1] === "'") {
        i++;
      } else {
        inSingle = !inSingle;
      }
    } else if (ch === '"' && !inSingle && !isEscaped(value, i)) {
      inDouble = !inDouble;
    } else if (ch === "#" && !inSingle && !inDouble && (i === 0 || /\s/.test(value[i - 1]))) {
      return value.slice(0, i).trimEnd();
    }
  }
  return value.trimEnd();
}

function unescapeDoubleQuoted(raw) {
  let out = "";
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    if (ch === "\\" && i + 1 < raw.length) {
      const next = raw[i + 1];
      if (next === "n") out += "\n";
      else if (next === "r") out += "\r";
      else if (next === "t") out += "\t";
      else if (next === "\\") out += "\\";
      else if (next === '"') out += '"';
      else if (next === "/") out += "/";
      else out += next;
      i++;
    } else {
      out += ch;
    }
  }
  return out;
}

function countLeadingSpaces(line) {
  let n = 0;
  while (n < line.length && line[n] === " ") {
    n++;
  }
  return n;
}

function parseBlockScalar(lines, startIndex, header) {
  const match = header.match(/^([>|])([+-]?[1-9]?|[1-9]?[+-]?)\s*(?:#.*)?$/);
  if (!match) {
    return { value: header, nextIndex: startIndex };
  }

  const style = match[1];
  const modifiers = match[2] || "";
  const chomp = modifiers.includes("-") ? "strip" : modifiers.includes("+") ? "keep" : "clip";
  const indentDigitMatch = modifiers.match(/[1-9]/);
  let blockIndent = indentDigitMatch ? Number(indentDigitMatch[0]) : null;

  const rawBlockLines = [];
  let i = startIndex;
  while (i < lines.length) {
    const line = lines[i];
    if (line.trim() === "") {
      rawBlockLines.push(line);
      i++;
      continue;
    }
    const indent = countLeadingSpaces(line);
    if (blockIndent === null) {
      if (indent === 0) {
        break;
      }
      blockIndent = indent;
    } else if (indent < blockIndent) {
      break;
    }
    rawBlockLines.push(line);
    i++;
  }

  // Separate trailing blank lines for chomping.
  let trailingBlanks = 0;
  while (rawBlockLines.length > 0 && rawBlockLines[rawBlockLines.length - 1].trim() === "") {
    rawBlockLines.pop();
    trailingBlanks++;
  }

  const effectiveIndent = blockIndent ?? 0;
  const stripped = rawBlockLines.map((line) => {
    if (line.trim() === "") {
      return "";
    }
    return line.length >= effectiveIndent ? line.slice(effectiveIndent) : line.trimStart();
  });

  let value = "";
  if (style === "|") {
    value = stripped.join("\n");
  } else {
    // Folded scalar ('>'): fold single newlines between non-blank normal-indent lines.
    const parts = [];
    for (let idx = 0; idx < stripped.length; idx++) {
      const curr = stripped[idx];
      if (idx === 0) {
        parts.push(curr);
        continue;
      }
      const prev = stripped[idx - 1];
      const currMoreIndented = curr.length > 0 && (curr[0] === " " || curr[0] === "\t");
      const prevMoreIndented = prev.length > 0 && (prev[0] === " " || prev[0] === "\t");
      if (curr === "") {
        parts.push("\n");
      } else if (prev === "") {
        parts.push(curr);
      } else if (currMoreIndented || prevMoreIndented) {
        parts.push("\n" + curr);
      } else {
        parts.push(" " + curr);
      }
    }
    value = parts.join("");
  }

  if (chomp === "keep") {
    if (stripped.length > 0) {
      value += "\n";
    }
    if (trailingBlanks > 0) {
      value += "\n".repeat(trailingBlanks);
    }
  } else if (chomp === "clip") {
    if (stripped.length > 0) {
      value += "\n";
    }
  }
  // chomp === "strip" adds no trailing newlines.

  return { value, nextIndex: i };
}

/**
 * Zero-dependency YAML frontmatter parser supporting inline scalars,
 * single/double-quoted strings, and multi-line block scalars (>, >-, |, |-).
 */
export function parseFrontmatter(markdownText) {
  if (typeof markdownText !== "string") {
    return {};
  }
  const normalized = markdownText.replace(/^\uFEFF/, "").replace(/\r\n/g, "\n");
  const lines = normalized.split("\n");
  if (lines.length === 0 || !/^---[ \t]*$/.test(lines[0])) {
    return {};
  }

  let endIndex = -1;
  for (let i = 1; i < lines.length; i++) {
    if (/^---[ \t]*$/.test(lines[i])) {
      endIndex = i;
      break;
    }
  }
  if (endIndex === -1) {
    return {};
  }

  const fmLines = lines.slice(1, endIndex);
  const data = {};
  let i = 0;

  while (i < fmLines.length) {
    const line = fmLines[i];
    if (line.trim() === "" || /^\s*#/.test(line)) {
      i++;
      continue;
    }

    const kvMatch = line.match(/^([A-Za-z0-9_-]+)[ \t]*:(.*)$/);
    if (!kvMatch) {
      i++;
      continue;
    }

    const key = kvMatch[1];
    const rawRest = kvMatch[2].trim();

    if (/^[>|](?:[+-][1-9]?|[1-9]?[+-]?)(?:\s+#.*)?$/.test(rawRest)) {
      const parsed = parseBlockScalar(fmLines, i + 1, rawRest);
      data[key] = parsed.value;
      i = parsed.nextIndex;
      continue;
    }

    const cleaned = stripInlineComment(rawRest);
    if (cleaned.startsWith('"')) {
      if (cleaned.length >= 2 && cleaned.endsWith('"') && !isEscaped(cleaned, cleaned.length - 1)) {
        data[key] = unescapeDoubleQuoted(cleaned.slice(1, -1));
        i++;
      } else {
        // Multi-line double-quoted string.
        let acc = cleaned.slice(1);
        i++;
        while (i < fmLines.length) {
          const next = fmLines[i];
          const trimmedEnd = next.trimEnd();
          if (trimmedEnd.endsWith('"') && !isEscaped(trimmedEnd, trimmedEnd.length - 1)) {
            acc += " " + trimmedEnd.slice(0, -1).trim();
            i++;
            break;
          }
          acc += " " + next.trim();
          i++;
        }
        data[key] = unescapeDoubleQuoted(acc);
      }
      continue;
    }

    if (cleaned.startsWith("'")) {
      if (cleaned.length >= 2 && cleaned.endsWith("'")) {
        data[key] = cleaned.slice(1, -1).replace(/''/g, "'");
        i++;
      } else {
        let acc = cleaned.slice(1);
        i++;
        while (i < fmLines.length) {
          const next = fmLines[i];
          const trimmedEnd = next.trimEnd();
          if (trimmedEnd.endsWith("'")) {
            acc += " " + trimmedEnd.slice(0, -1).trim();
            i++;
            break;
          }
          acc += " " + next.trim();
          i++;
        }
        data[key] = acc.replace(/''/g, "'");
      }
      continue;
    }

    data[key] = cleaned;
    i++;
  }

  return data;
}

function hasFrontmatterDelimiters(markdownText) {
  const normalized = markdownText.replace(/^\uFEFF/, "").replace(/\r\n/g, "\n");
  const lines = normalized.split("\n");
  if (lines.length === 0 || !/^---[ \t]*$/.test(lines[0])) {
    return false;
  }
  for (let i = 1; i < lines.length; i++) {
    if (/^---[ \t]*$/.test(lines[i])) {
      return true;
    }
  }
  return false;
}

function countLines(text) {
  if (text.length === 0) return 0;
  const normalized = text.replace(/\r\n/g, "\n");
  const parts = normalized.split("\n");
  if (parts.length > 0 && parts[parts.length - 1] === "") {
    parts.pop();
  }
  return parts.length;
}

function sortKeysDeep(value) {
  if (Array.isArray(value)) {
    return value.map(sortKeysDeep);
  }
  if (value !== null && typeof value === "object") {
    const out = {};
    for (const key of Object.keys(value).sort()) {
      out[key] = sortKeysDeep(value[key]);
    }
    return out;
  }
  return value;
}

function stableStringify(obj) {
  return JSON.stringify(sortKeysDeep(obj), null, 2) + "\n";
}

function getPackageRoot() {
  const override = process.env.VOXELSTACK_SKILLS_PACKAGE_ROOT;
  if (override && override.trim().length > 0) {
    return path.resolve(override.trim());
  }
  return DEFAULT_PACKAGE_ROOT;
}

function isRunningFromNpxCache(packageRoot) {
  const override = process.env.VOXELSTACK_SKILLS_PACKAGE_ROOT;
  const candidates = [];
  if (override && override.trim().length > 0) {
    candidates.push(override.trim(), packageRoot);
    const realPkg = safeRealpath(packageRoot);
    if (realPkg) candidates.push(realPkg);
  } else {
    candidates.push(SCRIPT_FILE_PATH, packageRoot);
    const realScript = safeRealpath(SCRIPT_FILE_PATH);
    if (realScript) candidates.push(realScript);
    const realPkg = safeRealpath(packageRoot);
    if (realPkg) candidates.push(realPkg);
  }
  return candidates.some((p) => NPX_CACHE_RE.test(p));
}

function readPackageVersion(packageRoot) {
  const pkgJsonPath = path.join(packageRoot, "package.json");
  if (safeLstat(pkgJsonPath) !== null) {
    try {
      const parsed = JSON.parse(fs.readFileSync(pkgJsonPath, "utf8"));
      if (typeof parsed.version === "string" && parsed.version.trim()) {
        return parsed.version.trim();
      }
    } catch {
      // Fall through to VERSION file.
    }
  }
  const versionFilePath = path.join(packageRoot, "VERSION");
  if (safeLstat(versionFilePath) !== null) {
    try {
      const raw = fs.readFileSync(versionFilePath, "utf8").trim();
      if (raw) return raw;
    } catch {
      // Fall through.
    }
  }
  return "0.0.0";
}

function getHomeDir() {
  return process.env.HOME || process.env.USERPROFILE || os.homedir();
}

function getTargetRoot(agentName, scope, cwd, homeDir) {
  const spec = AGENTS[agentName];
  const base = scope === "global" ? homeDir : cwd;
  const rel = scope === "global" ? spec.global : spec.project;
  return path.join(base, rel);
}

function collectMarkdownFiles(dirPath, rootDir = dirPath) {
  const out = [];
  const entries = fs.readdirSync(dirPath, { withFileTypes: true });
  entries.sort((a, b) => a.name.localeCompare(b.name));
  for (const entry of entries) {
    const full = path.join(dirPath, entry.name);
    if (entry.isDirectory()) {
      out.push(...collectMarkdownFiles(full, rootDir));
    } else if (entry.isFile() && entry.name.endsWith(".md")) {
      out.push({ full, rel: path.relative(rootDir, full) });
    }
  }
  return out;
}

function countReferenceFiles(skillDir) {
  const refsDir = path.join(skillDir, "references");
  const stat = safeLstat(refsDir);
  if (!stat || !stat.isDirectory()) {
    return 0;
  }
  let count = 0;
  const stack = [refsDir];
  while (stack.length > 0) {
    const curr = stack.pop();
    const entries = fs.readdirSync(curr, { withFileTypes: true });
    for (const entry of entries) {
      const full = path.join(curr, entry.name);
      if (entry.isDirectory()) {
        stack.push(full);
      } else if (entry.isFile()) {
        count++;
      }
    }
  }
  return count;
}

function isDirectoryFollowingSymlinks(targetPath) {
  try {
    return fs.statSync(targetPath).isDirectory();
  } catch {
    return false;
  }
}

function isFileFollowingSymlinks(targetPath) {
  try {
    return fs.statSync(targetPath).isFile();
  } catch {
    return false;
  }
}

function discoverSkills(packageRoot) {
  const skillsDir = path.join(packageRoot, "skills");
  if (!isDirectoryFollowingSymlinks(skillsDir)) {
    return [];
  }

  const entries = fs.readdirSync(skillsDir, { withFileTypes: true });
  entries.sort((a, b) => a.name.localeCompare(b.name));

  const skills = [];
  for (const entry of entries) {
    if (!entry.isDirectory() && !entry.isSymbolicLink()) continue;
    const skillDir = path.join(skillsDir, entry.name);
    if (!isDirectoryFollowingSymlinks(skillDir)) continue;
    const skillMdPath = path.join(skillDir, "SKILL.md");
    if (!isFileFollowingSymlinks(skillMdPath)) continue;

    const text = fs.readFileSync(skillMdPath, "utf8");
    const fm = parseFrontmatter(text);
    const lines = countLines(text);
    const references = countReferenceFiles(skillDir);
    skills.push({
      dirName: entry.name,
      dirPath: skillDir,
      skillMdPath,
      name: typeof fm.name === "string" && fm.name.length > 0 ? fm.name : entry.name,
      frontmatterName: typeof fm.name === "string" ? fm.name : "",
      description: typeof fm.description === "string" ? fm.description.trim() : "",
      hasFrontmatter: hasFrontmatterDelimiters(text),
      lines,
      references,
      text,
    });
  }

  return skills;
}

function isBrokenSymlink(p) {
  const lstat = safeLstat(p);
  if (!lstat || !lstat.isSymbolicLink()) {
    return false;
  }
  try {
    fs.statSync(p);
    return false;
  } catch (err) {
    if (err && (err.code === "ENOENT" || err.code === "ENOTDIR" || err.code === "ELOOP")) {
      return true;
    }
    return false;
  }
}

function symlinkPointsIntoPackageSkills(linkPath, packageSkillsDir) {
  const lstat = safeLstat(linkPath);
  if (!lstat || !lstat.isSymbolicLink()) {
    return false;
  }
  let rawTarget;
  try {
    rawTarget = fs.readlinkSync(linkPath);
  } catch {
    return false;
  }
  const absRawTarget = path.isAbsolute(rawTarget)
    ? path.resolve(rawTarget)
    : path.resolve(path.dirname(linkPath), rawTarget);

  const absPkgSkills = path.resolve(packageSkillsDir);
  const realPkgSkills = safeRealpath(absPkgSkills) || absPkgSkills;
  const resolvedTarget = resolveWithRealAncestor(absRawTarget);

  return (
    isStrictlyInside(absRawTarget, absPkgSkills) ||
    isStrictlyInside(absRawTarget, realPkgSkills) ||
    isStrictlyInside(resolvedTarget, realPkgSkills) ||
    isStrictlyInside(resolvedTarget, absPkgSkills)
  );
}

function readManifest(targetRoot) {
  const manifestPath = path.join(targetRoot, MANIFEST_FILENAME);
  const stat = safeLstat(manifestPath);
  if (stat === null) {
    return { exists: false, path: manifestPath, data: null, error: null };
  }
  if (!stat.isFile()) {
    return {
      exists: true,
      path: manifestPath,
      data: null,
      error: `Manifest path exists but is not a regular file: ${MANIFEST_FILENAME}`,
    };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return {
        exists: true,
        path: manifestPath,
        data: null,
        error: `Invalid manifest format in ${MANIFEST_FILENAME}`,
      };
    }
    const skillsObj =
      parsed.skills && typeof parsed.skills === "object" && !Array.isArray(parsed.skills)
        ? parsed.skills
        : {};
    return {
      exists: true,
      path: manifestPath,
      data: {
        managedBy: typeof parsed.managedBy === "string" ? parsed.managedBy : "voxelstack-skills",
        schema: typeof parsed.schema === "string" ? parsed.schema : MANIFEST_SCHEMA,
        skills: skillsObj,
        version: typeof parsed.version === "string" ? parsed.version : "0.0.0",
      },
      error: null,
    };
  } catch (err) {
    return {
      exists: true,
      path: manifestPath,
      data: null,
      error: `Failed to parse ${MANIFEST_FILENAME}: ${err.message}`,
    };
  }
}

function buildManifest(skillsMap, packageVersion) {
  const sortedSkills = {};
  for (const name of Object.keys(skillsMap).sort()) {
    const entry = skillsMap[name];
    sortedSkills[name] = {
      mode: entry.mode,
      version: entry.version,
    };
  }
  return {
    managedBy: "voxelstack-skills",
    schema: MANIFEST_SCHEMA,
    skills: sortedSkills,
    version: packageVersion,
  };
}

function writeManifest(manifestPath, manifestObj) {
  fs.mkdirSync(path.dirname(manifestPath), { recursive: true });
  fs.writeFileSync(manifestPath, stableStringify(manifestObj), "utf8");
}

function checkSelfCollision(cwd, packageSkillsDir) {
  const skillsJsonPath = path.join(cwd, ".agents", "skills.json");
  const stat = safeLstat(skillsJsonPath);
  if (stat === null || (!stat.isFile() && !stat.isSymbolicLink())) {
    return { collided: false, skillsJsonPath: null, matchingEntry: null };
  }
  const realPkgSkills = safeRealpath(packageSkillsDir);
  if (!realPkgSkills) {
    return { collided: false, skillsJsonPath, matchingEntry: null };
  }

  let parsed;
  try {
    parsed = JSON.parse(fs.readFileSync(skillsJsonPath, "utf8"));
  } catch {
    return { collided: false, skillsJsonPath, matchingEntry: null };
  }

  const entries = Array.isArray(parsed?.entries) ? parsed.entries : [];
  for (const entry of entries) {
    if (typeof entry?.path !== "string" || entry.path.trim() === "") continue;
    const candidate = path.resolve(cwd, entry.path);
    const realCandidate = safeRealpath(candidate);
    if (realCandidate && realCandidate === realPkgSkills) {
      return { collided: true, skillsJsonPath, matchingEntry: entry.path };
    }
  }
  return { collided: false, skillsJsonPath, matchingEntry: null };
}

function removeExistingEntry(targetPath) {
  const stat = safeLstat(targetPath);
  if (stat === null) return;
  if (stat.isSymbolicLink()) {
    fs.unlinkSync(targetPath);
  } else {
    fs.rmSync(targetPath, { recursive: true, force: true });
  }
}

function formatHelp() {
  return [
    "voxelstack-skills — VoxelStack Studio Agent Skills & MCP CLI",
    "",
    "Usage:",
    "  voxelstack-skills list [--json]",
    "  voxelstack-skills install [options]",
    "  voxelstack-skills uninstall [options]",
    "  voxelstack-skills doctor [options]",
    "  voxelstack-skills mcp-config [options]",
    "  voxelstack-skills capabilities [options]",
    "",
    "Options:",
    `  --agent <list|all>      Comma-separated agents or 'all' (default: antigravity)`,
    `                          Agents: ${AGENT_NAMES.join(", ")}`,
    "  --scope <project|global> Install scope (default: project)",
    "  --skills <all|list>     'all' or comma-separated skill names (default: all)",
    "  --mode <copy|symlink>   Install mode for install (default: copy)",
    `  --client <name>         MCP client for mcp-config (${MCP_CLIENT_NAMES.join("|")}; default: antigravity)`,
    "  --repo <dir>            VoxelStack Studio repo path (must contain scripts/voxelstack_mcp.py)",
    "  --allow-dir <dir>       Allowlisted workspace path(s) for MCP server (comma-separated)",
    "  --write                 Write/merge generated MCP config into the client config file",
    "  --domain <name>         Capability domain for capabilities (default: all)",
    "  --detail <level>        Capability detail: index|contract|full (default: index)",
    "  --query <text>          Optional substring filter for capabilities",
    "  --cwd <dir>             Project root directory (default: current directory)",
    "  --dry-run               Preview actions without modifying the filesystem",
    "  --force                 Override unmanaged targets, _npx symlink, or self-collision guards",
    "  --yes                   Accepted for non-interactive scripting (always non-interactive)",
    "  --json                  Emit structured JSON output",
    "  -h, --help              Show this help text",
    "  -v, --version           Show package version",
  ].join("\n");
}

function parseCliArgs(rawArgv) {
  const argv = [...rawArgv];
  if (argv.length === 0 || argv[0] === "-h" || argv[0] === "--help") {
    return { command: "help", flags: {} };
  }
  if (argv[0] === "-v" || argv[0] === "--version") {
    return { command: "version", flags: {} };
  }

  const command = argv[0];
  const validCommands = new Set([
    "list",
    "install",
    "uninstall",
    "doctor",
    "mcp-config",
    "capabilities",
  ]);
  if (!validCommands.has(command)) {
    throw new CliError(`Unknown command: "${command}". Use --help to see available commands.`, 2);
  }

  const allowedFlagsByCmd = {
    list: new Set(["json", "help"]),
    install: new Set([
      "agent",
      "scope",
      "skills",
      "mode",
      "cwd",
      "dry-run",
      "force",
      "yes",
      "json",
      "help",
    ]),
    uninstall: new Set(["agent", "scope", "skills", "cwd", "dry-run", "json", "help"]),
    doctor: new Set(["agent", "scope", "cwd", "json", "help"]),
    "mcp-config": new Set(["client", "repo", "allow-dir", "write", "cwd", "json", "help"]),
    capabilities: new Set(["domain", "detail", "query", "repo", "cwd", "json", "help"]),
  };

  const valueFlags = new Set([
    "agent",
    "scope",
    "skills",
    "mode",
    "cwd",
    "client",
    "repo",
    "allow-dir",
    "domain",
    "detail",
    "query",
  ]);
  const allowed = allowedFlagsByCmd[command];
  const flags = {};

  for (let i = 1; i < argv.length; i++) {
    const token = argv[i];
    if (token === "-h") {
      flags.help = true;
      continue;
    }
    if (!token.startsWith("--")) {
      throw new CliError(`Unexpected positional argument: "${token}".`, 2);
    }
    if (token === "--") {
      if (i + 1 < argv.length) {
        throw new CliError(`Unexpected positional argument: "${argv[i + 1]}".`, 2);
      }
      break;
    }

    const eqIdx = token.indexOf("=");
    let key;
    let inlineVal;
    if (eqIdx !== -1) {
      key = token.slice(2, eqIdx);
      inlineVal = token.slice(eqIdx + 1);
    } else {
      key = token.slice(2);
      inlineVal = undefined;
    }

    if (!allowed.has(key)) {
      throw new CliError(`Unknown flag "--${key}" for command "${command}".`, 2);
    }

    if (valueFlags.has(key)) {
      if (inlineVal !== undefined) {
        flags[key] = inlineVal;
      } else {
        const nextToken = argv[i + 1];
        if (
          i + 1 >= argv.length ||
          nextToken.startsWith("--") ||
          nextToken === "-h" ||
          nextToken === "-v"
        ) {
          throw new CliError(`Flag "--${key}" requires a value.`, 2);
        }
        flags[key] = nextToken;
        i++;
      }
    } else {
      if (inlineVal !== undefined) {
        throw new CliError(`Flag "--${key}" does not accept a value.`, 2);
      }
      flags[key] = true;
    }
  }

  return { command, flags };
}

class CliError extends Error {
  constructor(message, exitCode = 1) {
    super(message);
    this.name = "CliError";
    this.exitCode = exitCode;
  }
}

function parseAgentsFlag(rawValue) {
  const value = rawValue === undefined ? "antigravity" : String(rawValue).trim();
  if (!value) {
    throw new CliError('Flag "--agent" cannot be empty.', 2);
  }
  if (value === "all") {
    return [...AGENT_NAMES];
  }
  const parts = value.split(",").map((s) => s.trim());
  const selected = [];
  const seen = new Set();
  for (const part of parts) {
    if (!part) {
      throw new CliError(`Invalid empty entry in "--agent ${value}".`, 2);
    }
    if (part === "all") {
      for (const name of AGENT_NAMES) {
        if (!seen.has(name)) {
          seen.add(name);
          selected.push(name);
        }
      }
      continue;
    }
    if (!Object.prototype.hasOwnProperty.call(AGENTS, part)) {
      throw new CliError(
        `Unknown agent "${part}". Valid agents: ${AGENT_NAMES.join(", ")}, all.`,
        2
      );
    }
    if (!seen.has(part)) {
      seen.add(part);
      selected.push(part);
    }
  }
  return selected;
}

function parseScopeFlag(rawValue) {
  const value = rawValue === undefined ? "project" : String(rawValue).trim();
  if (!VALID_SCOPES.has(value)) {
    throw new CliError(`Invalid scope "${value}". Valid scopes: project, global.`, 2);
  }
  return value;
}

function parseModeFlag(rawValue) {
  const value = rawValue === undefined ? "copy" : String(rawValue).trim();
  if (!VALID_MODES.has(value)) {
    throw new CliError(`Invalid mode "${value}". Valid modes: copy, symlink.`, 2);
  }
  return value;
}

function parseSkillsFlag(rawValue, validNameSet) {
  const value = rawValue === undefined ? "all" : String(rawValue).trim();
  if (!value) {
    throw new CliError('Flag "--skills" cannot be empty.', 2);
  }
  if (value === "all") {
    return { all: true, names: [] };
  }
  const parts = value.split(",").map((s) => s.trim());
  const selected = [];
  const seen = new Set();
  for (const part of parts) {
    if (!isValidSkillName(part)) {
      throw new CliError(
        `Invalid skill name "${part}". Must match ${SKILL_NAME_RE} (max ${MAX_SKILL_NAME_LENGTH} chars).`,
        2
      );
    }
    if (!validNameSet.has(part)) {
      throw new CliError(
        `Unknown skill "${part}". Known skills: ${[...validNameSet].sort().join(", ") || "(none)"}.`,
        2
      );
    }
    if (!seen.has(part)) {
      seen.add(part);
      selected.push(part);
    }
  }
  return { all: false, names: selected };
}

function validateSkillPackage(skill) {
  const issues = [];
  const realSkillDir = safeRealpath(skill.dirPath) || path.resolve(skill.dirPath);

  if (!skill.hasFrontmatter) {
    issues.push("Missing or unclosed YAML frontmatter");
  }
  if (!isValidSkillName(skill.frontmatterName)) {
    issues.push(`Invalid frontmatter name "${skill.frontmatterName}"`);
  } else if (skill.frontmatterName !== skill.dirName) {
    issues.push(`Frontmatter name "${skill.frontmatterName}" does not match folder "${skill.dirName}"`);
  }
  if (
    skill.description.length < MIN_DESCRIPTION_LENGTH ||
    skill.description.length > MAX_DESCRIPTION_LENGTH
  ) {
    issues.push(
      `Description length ${skill.description.length} outside [${MIN_DESCRIPTION_LENGTH}, ${MAX_DESCRIPTION_LENGTH}]`
    );
  }
  if (skill.lines > MAX_SKILL_LINES) {
    issues.push(`SKILL.md has ${skill.lines} lines (limit ${MAX_SKILL_LINES})`);
  }

  let mdFiles = [];
  try {
    mdFiles = collectMarkdownFiles(skill.dirPath);
  } catch (err) {
    issues.push(`Failed to scan markdown files: ${err.message}`);
  }

  for (const file of mdFiles) {
    let content;
    try {
      content = fs.readFileSync(file.full, "utf8");
    } catch (err) {
      issues.push(`Failed to read ${file.rel}: ${err.message}`);
      continue;
    }

    for (const token of FORBIDDEN_DOC_TOKENS) {
      if (content.includes(token)) {
        issues.push(`Forbidden path/scheme "${token}" found in ${file.rel}`);
      }
    }

    MD_LINK_RE.lastIndex = 0;
    let m;
    while ((m = MD_LINK_RE.exec(content)) !== null) {
      const rawTarget = m[1];
      if (
        rawTarget.startsWith("http://") ||
        rawTarget.startsWith("https://") ||
        rawTarget.startsWith("mailto:") ||
        rawTarget.startsWith("#")
      ) {
        continue;
      }
      const cleanTarget = rawTarget.split("#")[0].split("?")[0];
      if (!cleanTarget) continue;

      const resolvedTarget = path.resolve(path.dirname(file.full), cleanTarget);
      const realTarget = resolveWithRealAncestor(resolvedTarget);
      if (!isSameOrInside(realTarget, realSkillDir)) {
        issues.push(`Relative link "${rawTarget}" in ${file.rel} escapes skill directory`);
      } else if (safeLstat(resolvedTarget) === null || isBrokenSymlink(resolvedTarget)) {
        issues.push(`Broken relative link "${rawTarget}" in ${file.rel}`);
      }
    }
  }

  return {
    name: skill.dirName,
    ok: issues.length === 0,
    lines: skill.lines,
    references: skill.references,
    descriptionLength: skill.description.length,
    issues,
  };
}

function probeCommand(cmd, args) {
  try {
    const res = spawnSync(cmd, args, { encoding: "utf8", timeout: 5000 });
    if (res.error || res.status !== 0) {
      return { available: false, version: null };
    }
    const line = ((res.stdout || "") + "\n" + (res.stderr || "")).trim().split(/\r?\n/)[0] || null;
    return { available: true, version: line };
  } catch {
    return { available: false, version: null };
  }
}

function handleList(flags, packageRoot, packageVersion, io) {
  const skills = discoverSkills(packageRoot);
  const items = skills.map((s) => ({
    name: s.name,
    description: s.description,
    lines: s.lines,
    references: s.references,
  }));

  if (flags.json) {
    io.stdout(JSON.stringify({ ok: true, packageVersion, skills: items }, null, 2) + "\n");
    return 0;
  }

  if (items.length === 0) {
    io.stdout(`No skills found in ${path.join(packageRoot, "skills")}\n`);
    return 0;
  }

  io.stdout(`VoxelStack Studio Skills (v${packageVersion}) — ${items.length} skills\n\n`);
  const nameW = Math.max(...items.map((i) => i.name.length), 4);
  const linesW = 5;
  const refsW = 4;
  io.stdout(`${"NAME".padEnd(nameW)}  ${"LINES".padStart(linesW)}  ${"REFS".padStart(refsW)}  DESCRIPTION\n`);
  for (const item of items) {
    const shortDesc =
      item.description.length > 80 ? item.description.slice(0, 77) + "..." : item.description;
    io.stdout(
      `${item.name.padEnd(nameW)}  ${String(item.lines).padStart(linesW)}  ${String(item.references).padStart(refsW)}  ${shortDesc}\n`
    );
  }
  return 0;
}

function parseCwdFlag(rawValue) {
  if (rawValue === undefined) {
    return process.cwd();
  }
  const value = String(rawValue).trim();
  if (!value) {
    throw new CliError('Flag "--cwd" cannot be empty.', 2);
  }
  return path.resolve(value);
}

function handleInstall(flags, packageRoot, packageVersion, io) {
  const agents = parseAgentsFlag(flags.agent);
  const scope = parseScopeFlag(flags.scope);
  const mode = parseModeFlag(flags.mode);
  const cwd = parseCwdFlag(flags.cwd);
  const dryRun = Boolean(flags["dry-run"]);
  const force = Boolean(flags.force);
  const homeDir = getHomeDir();
  const packageSkillsDir = path.join(packageRoot, "skills");

  // Guard 1: Refuse --mode symlink when running from an ephemeral _npx cache.
  if (mode === "symlink" && isRunningFromNpxCache(packageRoot) && !force) {
    throw new CliError(
      "Refusing --mode symlink from an ephemeral _npx cache directory (symlinks break once the cache is evicted). Use --mode copy, install from a local clone/global install, or pass --force to override."
    );
  }

  const discovered = discoverSkills(packageRoot);
  if (discovered.length === 0) {
    throw new CliError(`No skills found under "${packageSkillsDir}".`);
  }
  const skillByName = new Map(discovered.map((s) => [s.dirName, s]));
  const parsedSkills = parseSkillsFlag(flags.skills, new Set(skillByName.keys()));
  const selectedSkills = parsedSkills.all
    ? discovered
    : parsedSkills.names.map((name) => skillByName.get(name));

  // Guard 4: Self-install collision guard for Antigravity project scope.
  if (scope === "project" && agents.includes("antigravity")) {
    const collision = checkSelfCollision(cwd, packageSkillsDir);
    if (collision.collided && !force) {
      throw new CliError(
        `Refusing to install into ".agents/skills": ${path.relative(cwd, collision.skillsJsonPath) || ".agents/skills.json"} already points to this package's skills/ directory ("${collision.matchingEntry}"), so Antigravity auto-discovers them with zero duplication. Pass --force to override.`
      );
    }
  }

  // Preflight all targets so we fail atomically before writing anything.
  const plans = [];
  for (const agent of agents) {
    const targetRoot = getTargetRoot(agent, scope, cwd, homeDir);
    const resolvedTargetRoot = resolveWithRealAncestor(targetRoot);
    const manifestInfo = readManifest(targetRoot);
    if (manifestInfo.error && !force) {
      throw new CliError(`Target "${targetRoot}": ${manifestInfo.error}`);
    }
    const existingManaged = manifestInfo.data ? manifestInfo.data.skills : {};
    const actions = [];

    for (const skill of selectedSkills) {
      if (!isValidSkillName(skill.dirName)) {
        throw new CliError(`Refusing invalid skill directory name "${skill.dirName}".`);
      }
      const destPath = path.join(targetRoot, skill.dirName);
      const resolvedDest = path.join(
        resolveWithRealAncestor(path.dirname(destPath)),
        path.basename(destPath)
      );
      if (!isStrictlyInside(resolvedDest, resolvedTargetRoot)) {
        throw new CliError(`Path traversal detected for skill "${skill.dirName}".`);
      }

      const existingStat = safeLstat(destPath);
      const isManaged = Object.prototype.hasOwnProperty.call(existingManaged, skill.dirName);
      const broken = existingStat !== null && isBrokenSymlink(destPath);

      if (existingStat !== null && !isManaged && !force) {
        const kind = broken ? "broken symlink" : existingStat.isSymbolicLink() ? "symlink" : "entry";
        throw new CliError(
          `Refusing to overwrite unmanaged ${kind} at "${destPath}". Pass --force to replace it.`
        );
      }

      actions.push({
        skill,
        destPath,
        hadExisting: existingStat !== null,
        wasBrokenSymlink: broken,
        replaced: existingStat !== null,
      });
    }

    plans.push({
      agent,
      scope,
      targetRoot,
      manifestPath: manifestInfo.path,
      existingManaged,
      actions,
    });
  }

  const results = [];
  for (const plan of plans) {
    if (!dryRun) {
      fs.mkdirSync(plan.targetRoot, { recursive: true });
    }

    const mergedSkills = {};
    for (const [k, v] of Object.entries(plan.existingManaged)) {
      if (isValidSkillName(k) && v && typeof v === "object") {
        mergedSkills[k] = {
          mode: v.mode === "symlink" ? "symlink" : "copy",
          version: typeof v.version === "string" ? v.version : packageVersion,
        };
      }
    }

    const installedNames = [];
    for (const action of plan.actions) {
      const { skill, destPath } = action;
      if (!dryRun) {
        if (action.hadExisting) {
          removeExistingEntry(destPath);
        }
        const realSource = safeRealpath(skill.dirPath) || path.resolve(skill.dirPath);
        if (mode === "symlink") {
          try {
            fs.symlinkSync(realSource, destPath, "dir");
          } catch (err) {
            if (err && (err.code === "EPERM" || err.code === "EACCES")) {
              throw new CliError(
                `Cannot create symlink at "${destPath}" (${err.code}). Re-run with --mode copy, or enable Windows Developer Mode.`
              );
            }
            throw err;
          }
        } else {
          fs.cpSync(skill.dirPath, destPath, {
            recursive: true,
            force: true,
            dereference: true,
          });
        }
      }

      mergedSkills[skill.dirName] = {
        mode,
        version: packageVersion,
      };
      installedNames.push(skill.dirName);
    }

    const manifestObj = buildManifest(mergedSkills, packageVersion);
    if (!dryRun) {
      writeManifest(plan.manifestPath, manifestObj);
    }

    results.push({
      agent: plan.agent,
      scope: plan.scope,
      targetRoot: plan.targetRoot,
      mode,
      dryRun,
      installed: installedNames,
      manifestSkills: Object.keys(manifestObj.skills),
    });
  }

  if (flags.json) {
    io.stdout(
      JSON.stringify(
        { ok: true, packageVersion, dryRun, mode, scope, results },
        null,
        2
      ) + "\n"
    );
    return 0;
  }

  const verb = dryRun ? "Would install" : "Installed";
  for (const r of results) {
    io.stdout(`${verb} ${r.installed.length} skill(s) for ${r.agent} (${r.scope}, ${r.mode}) -> ${r.targetRoot}\n`);
    for (const name of r.installed) {
      io.stdout(`  - ${name}\n`);
    }
  }
  return 0;
}

function handleUninstall(flags, packageRoot, packageVersion, io) {
  const agents = parseAgentsFlag(flags.agent);
  const scope = parseScopeFlag(flags.scope);
  const cwd = parseCwdFlag(flags.cwd);
  const dryRun = Boolean(flags["dry-run"]);
  const homeDir = getHomeDir();
  const packageSkillsDir = path.join(packageRoot, "skills");

  const discovered = discoverSkills(packageRoot);
  const discoveredNames = new Set(discovered.map((s) => s.dirName));

  // Build union of valid known names (discovered + any manifest entries across selected targets).
  const targetSnapshots = [];
  const allowedSkillNames = new Set(discoveredNames);
  for (const agent of agents) {
    const targetRoot = getTargetRoot(agent, scope, cwd, homeDir);
    const manifestInfo = readManifest(targetRoot);
    if (manifestInfo.error) {
      throw new CliError(`Target "${targetRoot}": ${manifestInfo.error}`);
    }
    const managedSkills = manifestInfo.data ? manifestInfo.data.skills : {};
    for (const key of Object.keys(managedSkills)) {
      if (isValidSkillName(key)) {
        allowedSkillNames.add(key);
      }
    }
    targetSnapshots.push({ agent, targetRoot, manifestInfo, managedSkills });
  }

  const parsedSkills = parseSkillsFlag(flags.skills, allowedSkillNames);
  const results = [];

  for (const snap of targetSnapshots) {
    const { agent, targetRoot, manifestInfo, managedSkills } = snap;
    const resolvedTargetRoot = resolveWithRealAncestor(targetRoot);

    const candidateNames = new Set();
    if (parsedSkills.all) {
      for (const name of Object.keys(managedSkills)) {
        if (isValidSkillName(name)) candidateNames.add(name);
      }
      if (isDirectoryFollowingSymlinks(targetRoot)) {
        for (const entry of fs.readdirSync(targetRoot)) {
          if (entry === MANIFEST_FILENAME) continue;
          if (isValidSkillName(entry)) candidateNames.add(entry);
        }
      }
    } else {
      for (const name of parsedSkills.names) {
        candidateNames.add(name);
      }
    }

    const nextSkills = { ...managedSkills };
    const removed = [];
    const skippedUnmanaged = [];
    const removedBrokenSymlinks = [];

    for (const name of [...candidateNames].sort()) {
      const destPath = path.join(targetRoot, name);
      const resolvedDest = path.join(
        resolveWithRealAncestor(path.dirname(destPath)),
        path.basename(destPath)
      );
      if (!isStrictlyInside(resolvedDest, resolvedTargetRoot)) {
        throw new CliError(`Path traversal detected for skill "${name}".`);
      }

      const existingStat = safeLstat(destPath);
      const isManaged = Object.prototype.hasOwnProperty.call(managedSkills, name);
      const pointsToPackage =
        existingStat !== null &&
        existingStat.isSymbolicLink() &&
        symlinkPointsIntoPackageSkills(destPath, packageSkillsDir);

      if (existingStat === null) {
        if (isManaged) {
          delete nextSkills[name];
          removed.push(name);
        }
        continue;
      }

      if (!isManaged && !pointsToPackage) {
        skippedUnmanaged.push(name);
        continue;
      }

      const wasBroken = isBrokenSymlink(destPath);
      if (!dryRun) {
        removeExistingEntry(destPath);
      }
      delete nextSkills[name];
      removed.push(name);
      if (wasBroken) {
        removedBrokenSymlinks.push(name);
      }
    }

    const remainingNames = Object.keys(nextSkills).sort();
    let manifestDeleted = false;
    if (manifestInfo.exists) {
      if (remainingNames.length === 0) {
        manifestDeleted = true;
        if (!dryRun) {
          fs.rmSync(manifestInfo.path, { force: true });
        }
      } else if (!dryRun) {
        writeManifest(manifestInfo.path, buildManifest(nextSkills, manifestInfo.data?.version || packageVersion));
      }
    }

    results.push({
      agent,
      scope,
      targetRoot,
      dryRun,
      removed,
      removedBrokenSymlinks,
      skippedUnmanaged,
      remainingManifestSkills: remainingNames,
      manifestDeleted,
    });
  }

  if (flags.json) {
    io.stdout(JSON.stringify({ ok: true, dryRun, scope, results }, null, 2) + "\n");
    return 0;
  }

  const verb = dryRun ? "Would remove" : "Removed";
  for (const r of results) {
    io.stdout(`${verb} ${r.removed.length} skill(s) from ${r.agent} (${r.scope}) -> ${r.targetRoot}\n`);
    for (const name of r.removed) {
      io.stdout(`  - ${name}\n`);
    }
    if (r.manifestDeleted) {
      io.stdout(`  (${dryRun ? "Would delete" : "Deleted"} empty ${MANIFEST_FILENAME})\n`);
    }
  }
  return 0;
}

function handleDoctor(flags, packageRoot, packageVersion, io) {
  const agents = parseAgentsFlag(flags.agent);
  const scope = parseScopeFlag(flags.scope);
  const cwd = parseCwdFlag(flags.cwd);
  const homeDir = getHomeDir();
  const packageSkillsDir = path.join(packageRoot, "skills");

  const discovered = discoverSkills(packageRoot);
  const skillChecks = discovered.map(validateSkillPackage);
  const skillsOk = discovered.length > 0 && skillChecks.every((c) => c.ok);

  const targets = [];
  let targetsOk = true;

  for (const agent of agents) {
    const targetRoot = getTargetRoot(agent, scope, cwd, homeDir);
    const manifestInfo = readManifest(targetRoot);
    const managed = manifestInfo.data ? manifestInfo.data.skills : {};
    const collision =
      scope === "project" && agent === "antigravity"
        ? checkSelfCollision(cwd, packageSkillsDir)
        : { collided: false, skillsJsonPath: null, matchingEntry: null };

    const entriesToInspect = new Set([
      ...discovered.map((s) => s.dirName),
      ...Object.keys(managed),
    ]);
    if (isDirectoryFollowingSymlinks(targetRoot)) {
      for (const entry of fs.readdirSync(targetRoot)) {
        if (entry === MANIFEST_FILENAME) continue;
        entriesToInspect.add(entry);
      }
    }

    const skillStatuses = [];
    let targetHasError = Boolean(manifestInfo.error);

    for (const name of [...entriesToInspect].sort()) {
      const full = path.join(targetRoot, name);
      const stat = safeLstat(full);
      const isManaged = Object.prototype.hasOwnProperty.call(managed, name);
      const isKnown = discovered.some((s) => s.dirName === name);

      if (stat !== null && stat.isSymbolicLink() && isBrokenSymlink(full)) {
        skillStatuses.push({
          name,
          status: "broken_symlink",
          managed: isManaged,
          ok: false,
        });
        targetHasError = true;
        continue;
      }

      if (stat === null) {
        if (isManaged) {
          skillStatuses.push({
            name,
            status: "missing",
            managed: true,
            ok: false,
          });
          targetHasError = true;
        } else if (isKnown) {
          skillStatuses.push({
            name,
            status: collision.collided ? "auto_discovered" : "not_installed",
            managed: false,
            ok: true,
          });
        }
        continue;
      }

      if (isManaged) {
        const expectedMode = managed[name]?.mode || "copy";
        const recordedVersion = managed[name]?.version || null;
        const versionMatch = recordedVersion === packageVersion;
        skillStatuses.push({
          name,
          status: stat.isSymbolicLink() ? "installed_symlink" : "installed_copy",
          mode: expectedMode,
          version: recordedVersion,
          versionMatch,
          managed: true,
          ok: true,
        });
      } else if (isKnown || stat.isSymbolicLink()) {
        skillStatuses.push({
          name,
          status: stat.isSymbolicLink() ? "unmanaged_symlink" : "unmanaged",
          managed: false,
          ok: true,
        });
      }
    }

    if (targetHasError) {
      targetsOk = false;
    }

    const manifestVersionMatch = manifestInfo.data
      ? manifestInfo.data.version === packageVersion
      : null;

    targets.push({
      agent,
      scope,
      targetRoot,
      ok: !targetHasError,
      autoDiscovered: collision.collided,
      manifestExists: manifestInfo.exists,
      manifestError: manifestInfo.error,
      manifestVersion: manifestInfo.data ? manifestInfo.data.version : null,
      manifestVersionMatch,
      skills: skillStatuses,
    });
  }

  const nodeMajor = Number(process.versions.node.split(".")[0]);
  const python3 = probeCommand("python3", ["--version"]);
  const godot = probeCommand("godot", ["--version"]);
  const cwdCliPy = safeLstat(path.join(cwd, "cli.py")) !== null;
  const cliPyPath = cwdCliPy
    ? path.join(cwd, "cli.py")
    : safeLstat(path.join(packageRoot, "cli.py")) !== null
      ? path.join(packageRoot, "cli.py")
      : null;
  const studioRoot = cliPyPath ? path.dirname(cliPyPath) : null;
  const mcpServerPath = studioRoot ? path.join(studioRoot, "scripts", "voxelstack_mcp.py") : null;
  const capabilitiesPyPath = studioRoot ? path.join(studioRoot, "engine", "capabilities.py") : null;
  const mcpServerFound = Boolean(mcpServerPath && isFileFollowingSymlinks(mcpServerPath));
  const capabilitiesFound = Boolean(capabilitiesPyPath && isFileFollowingSymlinks(capabilitiesPyPath));
  const mcpReady = Boolean(python3.available && mcpServerFound && capabilitiesFound);
  const versionFilePath = cwdCliPy
    ? path.join(cwd, "VERSION")
    : path.join(packageRoot, "VERSION");
  let versionFile = null;
  if (isFileFollowingSymlinks(versionFilePath)) {
    try {
      const rawVer = fs.readFileSync(versionFilePath, "utf8").trim();
      if (rawVer) versionFile = rawVer;
    } catch {
      versionFile = null;
    }
  }
  const versionMatch = versionFile === null ? null : versionFile === packageVersion;

  const envOk = nodeMajor >= 18;
  const ok = skillsOk && targetsOk && envOk;

  const report = {
    ok,
    packageVersion,
    environment: {
      node: { version: process.versions.node, ok: envOk },
      python3,
      godot,
      cliPyFound: cliPyPath !== null,
      mcpServerFound,
      capabilitiesFound,
      mcpReady,
      versionFile,
      versionMatch,
      npxCache: isRunningFromNpxCache(packageRoot),
    },
    packageSkills: {
      ok: skillsOk,
      count: discovered.length,
      skills: skillChecks,
    },
    targets,
  };

  if (flags.json) {
    io.stdout(JSON.stringify(report, null, 2) + "\n");
    return ok ? 0 : 1;
  }

  io.stdout(`VoxelStack Studio Skills Doctor (v${packageVersion}) — ${ok ? "OK" : "ISSUES FOUND"}\n`);
  io.stdout(`Node.js: v${process.versions.node} (${envOk ? "ok" : "need >=18"})\n`);
  io.stdout(`Python 3: ${python3.available ? python3.version : "not found"}\n`);
  io.stdout(`Godot: ${godot.available ? godot.version : "not found"}\n`);
  io.stdout(
    `MCP Server: ${mcpReady ? "ready" : mcpServerFound ? "present (python3/capabilities missing)" : "not in local repo"}\n`
  );
  if (versionMatch === false) {
    io.stdout(`VERSION mismatch: ${versionFile} != ${packageVersion}\n`);
  }
  io.stdout(`Package skills: ${discovered.length} (${skillsOk ? "ok" : "issues"})\n`);
  for (const sc of skillChecks) {
    io.stdout(`  - ${sc.name}: ${sc.ok ? "ok" : "FAIL"} (${sc.lines} lines, ${sc.references} refs)\n`);
    for (const issue of sc.issues) {
      io.stdout(`      ! ${issue}\n`);
    }
  }
  for (const t of targets) {
    const tag = t.ok ? (t.autoDiscovered ? "auto-discovered" : "ok") : "FAIL";
    io.stdout(`Target ${t.agent} (${t.scope}) ${t.targetRoot}: ${tag}\n`);
    if (t.manifestError) {
      io.stdout(`  ! ${t.manifestError}\n`);
    }
    for (const s of t.skills) {
      if (s.status === "not_installed") continue;
      const warn = s.versionMatch === false ? ` (version mismatch: ${s.version} != ${packageVersion})` : "";
      io.stdout(`  - ${s.name}: ${s.status}${warn}\n`);
    }
  }

  return ok ? 0 : 1;
}

function hasPathTraversalSegment(rawPath) {
  if (typeof rawPath !== "string" || rawPath.includes("\0")) {
    return true;
  }
  return rawPath.split(/[/\\]+/).some((seg) => seg === "..");
}

function resolveValidatedStudioRepo(rawRepo, cwd, packageRoot, { required = true } = {}) {
  let candidate;
  if (rawRepo !== undefined) {
    const trimmed = String(rawRepo).trim();
    if (!trimmed) {
      throw new CliError('Flag "--repo" cannot be empty.', 2);
    }
    if (hasPathTraversalSegment(trimmed)) {
      throw new CliError(`Refusing unsafe "--repo" path containing traversal or NUL: "${trimmed}".`, 2);
    }
    if (NPX_CACHE_RE.test(trimmed)) {
      throw new CliError(
        `Refusing ephemeral _npx cache path as "--repo": "${trimmed}". Point --repo to a persistent VoxelStack Studio clone.`,
        2
      );
    }
    candidate = path.resolve(cwd, trimmed);
  } else {
    const cwdMcp = path.join(cwd, "scripts", "voxelstack_mcp.py");
    const pkgMcp = path.join(packageRoot, "scripts", "voxelstack_mcp.py");
    if (isFileFollowingSymlinks(cwdMcp) && !NPX_CACHE_RE.test(cwd)) {
      candidate = cwd;
    } else if (isFileFollowingSymlinks(pkgMcp) && !isRunningFromNpxCache(packageRoot)) {
      candidate = packageRoot;
    } else if (!required) {
      return null;
    } else {
      throw new CliError(
        "Could not locate a VoxelStack Studio repository containing scripts/voxelstack_mcp.py. Pass --repo <studio_dir>."
      );
    }
  }

  const realCandidate = safeRealpath(candidate) || candidate;
  if (NPX_CACHE_RE.test(realCandidate) || NPX_CACHE_RE.test(candidate)) {
    throw new CliError(
      `Refusing ephemeral _npx cache directory as Studio repo: "${realCandidate}". Pass --repo <persistent_studio_dir>.`,
      2
    );
  }
  const mcpScript = path.join(realCandidate, "scripts", "voxelstack_mcp.py");
  if (!isFileFollowingSymlinks(mcpScript)) {
    if (!required && rawRepo === undefined) {
      return null;
    }
    throw new CliError(
      `Studio repo "${realCandidate}" does not contain scripts/voxelstack_mcp.py.`
    );
  }
  return {
    repoDir: realCandidate,
    mcpScript,
    capabilitiesScript: path.join(realCandidate, "engine", "capabilities.py"),
  };
}

function parseAllowDirsFlag(rawValue, cwd) {
  if (rawValue === undefined) {
    return [];
  }
  const parts = String(rawValue)
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  if (parts.length === 0) {
    throw new CliError('Flag "--allow-dir" cannot be empty.', 2);
  }
  const resolved = [];
  const seen = new Set();
  for (const raw of parts) {
    if (hasPathTraversalSegment(raw)) {
      throw new CliError(`Refusing unsafe "--allow-dir" path containing traversal or NUL: "${raw}".`, 2);
    }
    const abs = path.resolve(cwd, raw);
    const real = safeRealpath(abs) || abs;
    if (!seen.has(real)) {
      seen.add(real);
      resolved.push(real);
    }
  }
  return resolved;
}

function handleMcpConfig(flags, packageRoot, packageVersion, io) {
  const client = flags.client === undefined ? "antigravity" : String(flags.client).trim().toLowerCase();
  if (!Object.prototype.hasOwnProperty.call(MCP_CLIENT_TARGETS, client)) {
    throw new CliError(
      `Unknown MCP client "${client}". Valid clients: ${MCP_CLIENT_NAMES.join(", ")}.`,
      2
    );
  }
  const cwd = parseCwdFlag(flags.cwd);
  const studio = resolveValidatedStudioRepo(flags.repo, cwd, packageRoot, { required: true });
  const allowDirs = parseAllowDirsFlag(flags["allow-dir"], cwd);
  const shouldWrite = Boolean(flags.write);

  const serverArgs = [studio.mcpScript];
  for (const dir of allowDirs) {
    serverArgs.push("--allow-dir", dir);
  }

  const serverEntry = {
    command: "python3",
    args: serverArgs,
  };
  if (allowDirs.length > 0) {
    serverEntry.env = {
      VOXELSTACK_MCP_ALLOWED_DIRS: allowDirs.join(path.delimiter),
    };
  }

  const configObject = {
    mcpServers: {
      "voxelstack-studio": serverEntry,
    },
  };

  const targetConfigPath = path.join(cwd, MCP_CLIENT_TARGETS[client]);
  let wrote = false;

  if (shouldWrite) {
    let merged = { mcpServers: {} };
    const existingStat = safeLstat(targetConfigPath);
    if (existingStat !== null) {
      if (!existingStat.isFile()) {
        throw new CliError(`Refusing to overwrite non-file MCP config path: "${targetConfigPath}".`);
      }
      try {
        const parsed = JSON.parse(fs.readFileSync(targetConfigPath, "utf8"));
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
          throw new Error("Root JSON must be an object");
        }
        merged = { ...parsed };
        if (merged.mcpServers && (typeof merged.mcpServers !== "object" || Array.isArray(merged.mcpServers))) {
          throw new Error("Existing mcpServers field must be a JSON object");
        }
        merged.mcpServers = { ...(merged.mcpServers || {}) };
      } catch (err) {
        throw new CliError(`Cannot merge into existing "${targetConfigPath}": ${err.message}`);
      }
    }
    merged.mcpServers["voxelstack-studio"] = serverEntry;
    fs.mkdirSync(path.dirname(targetConfigPath), { recursive: true });
    fs.writeFileSync(targetConfigPath, JSON.stringify(merged, null, 2) + "\n", "utf8");
    wrote = true;
  }

  const payload = {
    ok: true,
    packageVersion,
    client,
    repoDir: studio.repoDir,
    mcpScript: studio.mcpScript,
    allowDirs,
    targetConfigPath,
    wrote,
    config: configObject,
  };

  if (flags.json) {
    io.stdout(JSON.stringify(payload, null, 2) + "\n");
    return 0;
  }

  io.stdout(`VoxelStack Studio MCP Config (${client}, v${packageVersion})\n`);
  io.stdout(`Server: ${studio.mcpScript}\n`);
  io.stdout(`Target: ${targetConfigPath}${wrote ? " (written)" : " (preview; pass --write to save)"}\n\n`);
  io.stdout(JSON.stringify(configObject, null, 2) + "\n");
  return 0;
}

function handleCapabilities(flags, packageRoot, packageVersion, io) {
  const domain = flags.domain === undefined ? "all" : String(flags.domain).trim();
  const detail = flags.detail === undefined ? "index" : String(flags.detail).trim();
  const query = flags.query === undefined ? "" : String(flags.query).trim();
  if (!domain) {
    throw new CliError('Flag "--domain" cannot be empty.', 2);
  }
  if (!VALID_CAPABILITY_DETAILS.has(detail)) {
    throw new CliError(`Invalid detail "${detail}". Valid values: index, contract, full.`, 2);
  }

  const cwd = parseCwdFlag(flags.cwd);
  const studio = resolveValidatedStudioRepo(flags.repo, cwd, packageRoot, {
    required: flags.repo !== undefined,
  });

  if (studio && isFileFollowingSymlinks(studio.capabilitiesScript)) {
    const pyCode = [
      "import json, sys",
      "from engine.capabilities import query_capabilities",
      "domain, detail, q = sys.argv[1], sys.argv[2], sys.argv[3] or None",
      "print(json.dumps(query_capabilities(domain=domain, detail=detail, query=q)))",
    ].join("; ");
    const res = spawnSync("python3", ["-c", pyCode, domain, detail, query], {
      cwd: studio.repoDir,
      encoding: "utf8",
      timeout: 15000,
    });
    if (!res.error && res.status === 0 && (res.stdout || "").trim()) {
      let data;
      try {
        data = JSON.parse(res.stdout.trim());
      } catch (err) {
        throw new CliError(`Failed to parse capabilities JSON from python3: ${err.message}`);
      }
      if (data && data.error) {
        throw new CliError(String(data.error), 2);
      }
      if (flags.json) {
        io.stdout(JSON.stringify({ ok: true, mode: "studio_live", repoDir: studio.repoDir, capabilities: data }, null, 2) + "\n");
        return 0;
      }
      io.stdout(`VoxelStack Studio Live Capabilities (v${data.version || packageVersion}, domain=${domain}, detail=${detail})\n`);
      if (data.counts) {
        io.stdout(
          "Counts: " +
            Object.entries(data.counts)
              .map(([k, v]) => `${k}=${v}`)
              .join(", ") +
            "\n"
        );
      }
      if (Array.isArray(data.domains)) {
        io.stdout(`Domains: ${data.domains.join(", ")}\n`);
      }
      if (Array.isArray(data.schemas)) {
        io.stdout(`Schemas: ${data.schemas.join(", ")}\n`);
      }
      return 0;
    }
    if (flags.repo !== undefined) {
      throw new CliError(
        `Failed to query live capabilities via python3 in "${studio.repoDir}": ${(res.stderr || res.error?.message || "unknown error").trim()}`
      );
    }
  }

  // Standalone packaged fallback (e.g., running from npm/npx cache outside the Studio repo).
  const skills = discoverSkills(packageRoot).map((s) => ({
    name: s.name,
    lines: s.lines,
    references: s.references,
    description: s.description,
  }));
  const standalonePayload = {
    ok: true,
    mode: "packaged_standalone",
    packageVersion,
    domain,
    detail,
    skillsCount: skills.length,
    skills,
    mcpSetupHint: "Run 'voxelstack-skills mcp-config --repo <studio_dir>' to wire the 12-tool live MCP server.",
  };
  if (flags.json) {
    io.stdout(JSON.stringify(standalonePayload, null, 2) + "\n");
    return 0;
  }
  io.stdout(`VoxelStack Skills Packaged Manifest (v${packageVersion}, standalone mode — ${skills.length} skills)\n`);
  for (const s of skills) {
    io.stdout(`  - ${s.name} (${s.lines}L, ${s.references} refs)\n`);
  }
  io.stdout(`${standalonePayload.mcpSetupHint}\n`);
  return 0;
}

export function runCli(
  argv = process.argv.slice(2),
  io = {
    stdout: (s) => process.stdout.write(s),
    stderr: (s) => process.stderr.write(s),
  }
) {
  const packageRoot = getPackageRoot();
  const packageVersion = readPackageVersion(packageRoot);
  let wantJson = argv.includes("--json");

  try {
    const { command, flags } = parseCliArgs(argv);
    wantJson = Boolean(flags.json);

    if (command === "help" || flags.help) {
      io.stdout(formatHelp() + "\n");
      return 0;
    }
    if (command === "version") {
      io.stdout(`${packageVersion}\n`);
      return 0;
    }
    if (command === "list") {
      return handleList(flags, packageRoot, packageVersion, io);
    }
    if (command === "install") {
      return handleInstall(flags, packageRoot, packageVersion, io);
    }
    if (command === "uninstall") {
      return handleUninstall(flags, packageRoot, packageVersion, io);
    }
    if (command === "doctor") {
      return handleDoctor(flags, packageRoot, packageVersion, io);
    }
    if (command === "mcp-config") {
      return handleMcpConfig(flags, packageRoot, packageVersion, io);
    }
    if (command === "capabilities") {
      return handleCapabilities(flags, packageRoot, packageVersion, io);
    }
    throw new CliError(`Unknown command: "${command}".`, 2);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    const exitCode = err instanceof CliError ? err.exitCode : 1;
    if (wantJson) {
      io.stdout(JSON.stringify({ ok: false, error: message }, null, 2) + "\n");
    } else {
      io.stderr(`Error: ${message}\n`);
    }
    return exitCode;
  }
}

function isDirectExecution() {
  if (!process.argv[1]) return false;
  try {
    return fs.realpathSync(SCRIPT_FILE_PATH) === fs.realpathSync(process.argv[1]);
  } catch {
    return false;
  }
}

if (isDirectExecution()) {
  const code = runCli(process.argv.slice(2));
  process.exitCode = code;
}
