// agent-guard.mjs - the one hook entry point of the Global Agent Framework. Reads one hook event as JSON on stdin.
//   PreToolUse Agent            workers (events with agent_id) may not call agents; `commander` cannot run as a subagent
//   PreToolUse Edit/Write/      read-only agents may not write; test-engineer: tests only; documentation-writer: docs only
//     NotebookEdit
//   PreToolUse Bash/PowerShell  searcher: read-only allowlist (searcher-routing.mjs); researcher, auditor, commit-writer,
//                               documentation-writer: no shell; framework workers: no run_in_background (evidence rule)
//   PostToolUse Agent           proves which model the searcher ran on (searcher-routing.mjs)
//   SubagentStart/Stop          for test-engineer and documentation-writer: git-status snapshot, then report files changed
//                               outside their scope (catches shell writes the path guard cannot see)
//   SessionStart                warn when project/local/managed config overrides the framework (never changes it)
// The main session is never restricted. Main vs worker: worker events carry agent_id (verified on Claude Code 2.1.323).
// Concurrency is NOT tracked here: settings set the native CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=3.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { isAbsolute, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { postToolUse as searcherPost, preToolUse as searcherPre } from './searcher-routing.mjs';

export const AGENTS = ['commander', 'searcher', 'researcher', 'developer', 'debugger', 'test-engineer', 'documentation-writer', 'commit-writer', 'opus-auditor'];
const READ_ONLY = new Set(['searcher', 'researcher', 'commit-writer', 'opus-auditor']);
const NO_SHELL = new Set(['researcher', 'commit-writer', 'opus-auditor', 'documentation-writer']);
const NO_BACKGROUND = new Set(['developer', 'debugger', 'test-engineer']);
export const SCOPED = {
  'test-engineer': /(^|\/)(tests?|__tests__|specs?|testing|testdata|test-?utils?|test-?helpers?|fixtures?|__fixtures__|mocks?|__mocks__|e2e)\/|[._-](tests?|specs?)\.[^/.]+$|(^|\/)test_[^/]*\.py$|(^|\/)conftest\.py$|Tests?\.(cs|java|kt|swift)$/i,
  'documentation-writer': /\.(md|mdx|markdown|rst|txt|adoc|asciidoc)$|(^|\/)docs?\/|(^|\/)(README|CHANGELOG|CHANGES|CONTRIBUTING|LICENSE|NOTICE|AUTHORS|HISTORY)([./][^/]*)?$/i,
};
const SCOPE_TEXT = { 'test-engineer': 'tests and test support', 'documentation-writer': 'documentation' };

const deny = (reason) => ({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: `agent-guard: ${reason}` } });

/** Path relative to the project, with forward slashes, so a repo living under e.g. C:\test\ is not mistaken for a test dir. */
export function projectPath(path, cwd) {
  const rel = cwd && isAbsolute(path) && !relative(cwd, path).startsWith('..') ? relative(cwd, path) : path;
  return rel.replace(/\\/g, '/').replace(/^\/+/, '');
}

export function preToolUse({ tool_name: tool, tool_input: input = {}, agent_id: agentId, agent_type: type, cwd }) {
  if (tool === 'Agent') {
    if (agentId) return deny(`only the Commander (main session) may call agents. Worker '${type}' must report this need back to the Commander instead.`);
    if (input.subagent_type === 'commander') return deny("'commander' is the main-session profile and cannot run as a subagent. Delegate to a worker instead.");
    return null;
  }
  if (!agentId) return null; // the main session keeps its full rights
  if (['Edit', 'Write', 'NotebookEdit'].includes(tool)) {
    const path = input.file_path ?? input.notebook_path ?? '';
    if (READ_ONLY.has(type)) return deny(`${type} is read-only and may not change '${path}'.`);
    if (SCOPED[type] && !SCOPED[type].test(projectPath(path, cwd))) {
      return deny(`${type} may only change ${SCOPE_TEXT[type]}; '${path}' is outside that scope. Report the needed change to the Commander instead.`);
    }
    return null;
  }
  if (tool === 'Bash' || tool === 'PowerShell') {
    if (type === 'searcher') return searcherPre({ tool_name: tool, tool_input: input, agent_type: type });
    if (NO_SHELL.has(type)) return deny(`${type} has no shell access.`);
    if (NO_BACKGROUND.has(type) && input.run_in_background) {
      return deny('workers must run commands in the foreground and report their real exit code and output. If a command cannot finish in the foreground, report Partial or Blocked instead of DONE.');
    }
  }
  return null;
}

// --- Scope audit for workers whose shell can write anywhere ---
const STATE = join(tmpdir(), 'claude-agent-guard');
const git = (cwd, ...args) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8', env: { ...process.env, GIT_OPTIONAL_LOCKS: '0' }, stdio: ['ignore', 'pipe', 'ignore'] });

/** Dirty files of the repo containing cwd, as { root, files: { path: 'mtime:size' } }, or null outside a git repo. */
export function snapshot(cwd) {
  let root;
  try { root = git(cwd, 'rev-parse', '--show-toplevel').trim(); } catch { return null; }
  const files = {};
  for (const entry of git(root, 'status', '--porcelain=v1', '-z', '--untracked-files=all').split('\0')) {
    if (entry.length < 4) continue;
    const path = entry.slice(3);
    try { const s = statSync(join(root, path)); files[path] = `${s.mtimeMs}:${s.size}`; } catch { files[path] = 'deleted'; }
  }
  return { root, files };
}

/** Paths changed between two snapshots that fall outside the agent's scope. */
export function outOfScope(type, before, after) {
  return Object.keys(after.files).filter((p) => before.files[p] !== after.files[p] && !SCOPED[type].test(p));
}

function subagentStart({ agent_id: id, agent_type: type, cwd }) {
  if (!SCOPED[type] || !id || !cwd) return null;
  const snap = snapshot(cwd);
  if (snap) { mkdirSync(STATE, { recursive: true }); writeFileSync(join(STATE, `${id.replace(/[^\w-]/g, '_')}.json`), JSON.stringify(snap)); }
  return null;
}

function subagentStop({ agent_id: id, agent_type: type, stop_hook_active: again }) {
  if (!SCOPED[type] || !id) return null;
  const file = join(STATE, `${id.replace(/[^\w-]/g, '_')}.json`);
  if (!existsSync(file)) return null;
  const before = JSON.parse(readFileSync(file, 'utf8'));
  rmSync(file, { force: true });
  if (again) return null; // already sent back once; never loop
  const stray = outOfScope(type, before, snapshot(before.root) ?? { files: {} });
  if (!stray.length) return null;
  return {
    decision: 'block',
    reason: `agent-guard: files outside your scope (${SCOPE_TEXT[type]}) changed while you ran: ${stray.slice(0, 20).join(', ')}. ` +
      'If you changed them, undo only your own edits. Another worker may have changed them; if they are not yours, leave them. ' +
      'Either way, list them in your report to the Commander and mark the task Partial.',
  };
}

// --- Override detection ---
const readJson = (path) => { try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return undefined; } };

/** Configuration that overrides or constrains the framework. Paths and registry are injectable for tests. */
export function overrides({ project, managedPaths = [], registry = null }) {
  const out = [];
  for (const [file, label] of [['settings.json', 'project'], ['settings.local.json', 'local project']]) {
    const path = join(project, '.claude', file);
    if (!existsSync(path)) continue;
    const json = readJson(path);
    if (json === undefined) { out.push(`${label} settings ${path} is not valid JSON`); continue; }
    if ('agent' in json && json.agent !== 'commander') out.push(`${label} settings ${path} sets agent=${json.agent}, replacing the Commander profile`);
    if (json.disableAllHooks) out.push(`${label} settings ${path} sets disableAllHooks, turning off the framework guards`);
  }
  for (const name of AGENTS) {
    const path = join(project, '.claude', 'agents', `${name}.md`);
    if (existsSync(path)) out.push(`project agent ${path} shadows the framework agent '${name}'`);
  }
  for (const name of ['CLAUDE.md', join('.claude', 'CLAUDE.md'), 'CLAUDE.local.md']) {
    const path = join(project, name);
    if (existsSync(path) && /\b(subagent|Agent tool|commander|searcher|concurren)/i.test(readFileSync(path, 'utf8'))) {
      out.push(`project instructions ${path} mention agents and may conflict with the framework policy`);
    }
  }
  for (const path of managedPaths) {
    if (!existsSync(path)) continue;
    const json = readJson(path);
    if (json === undefined) { out.push(`managed settings ${path} is not valid JSON`); continue; }
    out.push(...managedConflicts(json, `managed settings ${path}`));
  }
  if (registry) out.push(...managedConflicts(registry.json, `managed policy ${registry.source}`));
  return out;
}

/** Keys in a managed (organization) policy that disable or override framework parts. */
export function managedConflicts(json, label) {
  const out = [];
  if ('agent' in json && json.agent !== 'commander') out.push(`${label} sets agent=${json.agent}`);
  if (json.allowManagedHooksOnly) out.push(`${label} sets allowManagedHooksOnly: the framework hooks do not run`);
  if (json.disableAllHooks) out.push(`${label} sets disableAllHooks: the framework hooks do not run`);
  if (json.allowManagedPermissionRulesOnly) out.push(`${label} sets allowManagedPermissionRulesOnly: only organization permission rules apply`);
  for (const key of ['CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS', 'CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH']) {
    if (json.env && key in json.env) out.push(`${label} sets ${key}=${json.env[key]}`);
  }
  return out.length ? out : [`${label} is present (no framework conflict found; organization policy takes precedence)`];
}

function sessionStart({ cwd }) {
  const programFiles = process.env.ProgramFiles || 'C:\\Program Files';
  const managedDir = join(programFiles, 'ClaudeCode');
  const dropIns = existsSync(join(managedDir, 'managed-settings.d'))
    ? readdirSync(join(managedDir, 'managed-settings.d')).filter((f) => f.endsWith('.json')).map((f) => join(managedDir, 'managed-settings.d', f)) : [];
  const warnings = overrides({
    project: process.env.CLAUDE_PROJECT_DIR || cwd,
    managedPaths: process.platform === 'win32' ? [join(managedDir, 'managed-settings.json'), ...dropIns] : [],
    registry: process.platform === 'win32' ? readRegistryPolicy() : null,
  });
  if (!warnings.length) return null;
  const msg = `Global Agent Framework: configuration overrides or constrains it: ${warnings.join('; ')}. Tell the user; do not change, delete or work around project or managed configuration.`;
  return { systemMessage: msg, hookSpecificOutput: { hookEventName: 'SessionStart', additionalContext: msg } };
}

/** Windows policy registry value Settings (HKLM, then HKCU), as documented for Claude Code managed settings. */
function readRegistryPolicy() {
  for (const hive of ['HKLM', 'HKCU']) {
    try {
      const out = execFileSync('reg', ['query', `${hive}\\SOFTWARE\\Policies\\ClaudeCode`, '/v', 'Settings'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
      const value = out.match(/Settings\s+REG_(?:EXPAND_)?SZ\s+(.*)/)?.[1];
      if (value) return { source: `${hive}\\SOFTWARE\\Policies\\ClaudeCode\\Settings`, json: readJsonText(value) };
    } catch { /* key absent */ }
  }
  return null;
}
const readJsonText = (text) => { try { return JSON.parse(text); } catch { return {}; } };

export function handle(event) {
  switch (event.hook_event_name) {
    case 'PreToolUse': return preToolUse(event);
    case 'PostToolUse': return event.tool_name === 'Agent' ? searcherPost(event) : null;
    case 'SubagentStart': return subagentStart(event);
    case 'SubagentStop': return subagentStop(event);
    case 'SessionStart': return sessionStart(event);
    default: return null;
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const output = handle(JSON.parse(readFileSync(0, 'utf8')));
  if (output) process.stdout.write(JSON.stringify(output));
}
