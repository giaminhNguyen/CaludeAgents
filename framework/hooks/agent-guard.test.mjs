// Run: node --test framework/hooks/
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { handle, managedConflicts, outOfScope, overrides, preToolUse, projectPath, snapshot } from './agent-guard.mjs';

const GUARD = fileURLToPath(new URL('./agent-guard.mjs', import.meta.url));
const decision = (e) => preToolUse(e)?.hookSpecificOutput?.permissionDecision ?? 'pass';
const worker = (type, tool, tool_input, extra = {}) => ({ hook_event_name: 'PreToolUse', agent_id: 'w1', agent_type: type, tool_name: tool, tool_input, cwd: 'C:\\repo', ...extra });
const main = (tool, tool_input) => ({ hook_event_name: 'PreToolUse', agent_type: 'commander', tool_name: tool, tool_input, cwd: 'C:\\repo' });

test('built-in, plugin and framework agents may be called by the main session', () => {
  for (const t of ['Explore', 'Plan', 'general-purpose', 'claude-code-guide', 'plugin:agent', 'searcher', 'commit-writer', 'opus-auditor', undefined]) {
    assert.equal(decision(main('Agent', { subagent_type: t })), 'pass', String(t));
  }
});

test('commander cannot run as a subagent; workers cannot call any agent', () => {
  assert.equal(decision(main('Agent', { subagent_type: 'commander' })), 'deny');
  for (const t of ['searcher', 'commit-writer', 'Explore']) assert.equal(decision(worker('developer', 'Agent', { subagent_type: t })), 'deny', t);
});

test('the main session is never restricted', () => {
  assert.equal(decision(main('Write', { file_path: 'C:\\repo\\src\\a.js' })), 'pass');
  for (const command of ['claude --version', 'git --version', 'rm -rf build', '$PSVersionTable.PSVersion']) {
    assert.equal(decision(main('Bash', { command, run_in_background: true })), 'pass', command);
  }
});

test('read-only agents cannot write or use a shell (except the searcher allowlist)', () => {
  for (const type of ['searcher', 'researcher', 'commit-writer', 'opus-auditor']) {
    for (const tool of ['Edit', 'Write', 'NotebookEdit']) assert.equal(decision(worker(type, tool, { file_path: 'C:\\repo\\x.md' })), 'deny', `${type} ${tool}`);
  }
  for (const type of ['researcher', 'commit-writer', 'opus-auditor', 'documentation-writer']) {
    assert.equal(decision(worker(type, 'Bash', { command: 'git status' })), 'deny', type);
  }
  assert.equal(decision(worker('searcher', 'Bash', { command: 'git log --oneline' })), 'allow');
  assert.equal(decision(worker('searcher', 'Bash', { command: 'rm f' })), 'deny');
  assert.equal(decision(worker('searcher', 'PowerShell', { command: 'Remove-Item f' })), 'deny');
});

test('test-engineer edits only tests; documentation-writer only docs', () => {
  const ok = { 'test-engineer': ['tests/foo.py', 'src/foo.test.ts', 'src/__tests__/a.js', 'Tests/PlayerTests.cs', 'pkg/x_test.go', 'test_api.py', 'conftest.py', 'spec/fixtures/a.json'],
    'documentation-writer': ['README.md', 'docs/setup.md', 'CHANGELOG', 'docs/api/index.rst', 'LICENSE.txt'] };
  const bad = { 'test-engineer': ['src/foo.ts', 'src/Player.cs', 'package.json', 'src/latest.py'], 'documentation-writer': ['src/main.py', 'settings.json', 'docsgen.py'] };
  for (const [type, paths] of Object.entries(ok)) for (const p of paths) assert.equal(decision(worker(type, 'Write', { file_path: `C:\\repo\\${p.replace(/\//g, '\\')}` })), 'pass', `${type} ${p}`);
  for (const [type, paths] of Object.entries(bad)) for (const p of paths) assert.equal(decision(worker(type, 'Edit', { file_path: `C:\\repo\\${p.replace(/\//g, '\\')}` })), 'deny', `${type} ${p}`);
  assert.equal(decision(worker('test-engineer', 'Write', { file_path: 'C:\\test\\repo\\src\\app.js' }, { cwd: 'C:\\test\\repo' })), 'deny', 'repo under a folder named test');
  assert.equal(decision(worker('developer', 'Write', { file_path: 'C:\\repo\\src\\main.py' })), 'pass');
  assert.equal(projectPath('C:\\repo\\src\\a.js', 'C:\\repo'), 'src/a.js');
});

test('workers must not move commands to the background; foreground commands pass', () => {
  for (const type of ['developer', 'debugger', 'test-engineer']) {
    assert.equal(decision(worker(type, 'Bash', { command: 'npm test', run_in_background: true })), 'deny', type);
    assert.equal(decision(worker(type, 'PowerShell', { command: 'npm test' })), 'pass', type);
    assert.equal(decision(worker(type, 'Bash', { command: 'Start-Sleep 45' })), 'pass', `${type} foreground sleep`);
  }
});

test('scope audit reports shell writes outside the scope, not files that were already dirty', () => {
  const repo = mkdtempSync(join(tmpdir(), 'guard-scope-'));
  const g = (...a) => execFileSync('git', ['-C', repo, ...a], { stdio: 'ignore' });
  g('init', '-q');
  writeFileSync(join(repo, 'app.js'), 'a'); writeFileSync(join(repo, 'dirty.js'), 'a');
  g('add', '-A'); g('-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-qm', 'init');
  writeFileSync(join(repo, 'dirty.js'), 'user work in progress');
  const before = snapshot(repo);
  mkdirSync(join(repo, 'tests'));
  writeFileSync(join(repo, 'tests', 'app.test.js'), 'x');
  writeFileSync(join(repo, 'app.js'), 'changed by shell');
  assert.deepEqual(outOfScope('test-engineer', before, snapshot(repo)), ['app.js']);
  assert.equal(snapshot(tmpdir()), null, 'outside a git repo');

  const id = `scope-${Date.now()}`;
  handle({ hook_event_name: 'SubagentStart', agent_id: id, agent_type: 'test-engineer', cwd: repo });
  writeFileSync(join(repo, 'dirty.js'), 'changed again');
  const out = handle({ hook_event_name: 'SubagentStop', agent_id: id, agent_type: 'test-engineer', stop_hook_active: false });
  assert.equal(out.decision, 'block');
  assert.match(out.reason, /dirty\.js/);
  assert.equal(handle({ hook_event_name: 'SubagentStop', agent_id: id, agent_type: 'test-engineer', stop_hook_active: true }), null, 'never loops');
  assert.equal(handle({ hook_event_name: 'SubagentStart', agent_id: 'd1', agent_type: 'developer', cwd: repo }), null, 'other agents are not audited');
});

test('override detection separates project, local, instructions, shadowed agents and managed policy', () => {
  const project = mkdtempSync(join(tmpdir(), 'guard-proj-'));
  assert.deepEqual(overrides({ project }), [], 'clean project');
  mkdirSync(join(project, '.claude', 'agents'), { recursive: true });
  writeFileSync(join(project, '.claude', 'settings.json'), JSON.stringify({ agent: 'reviewer' }));
  writeFileSync(join(project, '.claude', 'settings.local.json'), JSON.stringify({ disableAllHooks: true }));
  writeFileSync(join(project, '.claude', 'agents', 'searcher.md'), '---');
  writeFileSync(join(project, 'CLAUDE.md'), 'Always use the Explore subagent.');
  const managed = join(project, 'managed-settings.json');
  writeFileSync(managed, JSON.stringify({ allowManagedHooksOnly: true, env: { CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS: '8' } }));
  const found = overrides({ project, managedPaths: [managed, join(project, 'absent.json')] }).join('\n');
  assert.match(found, /^project settings .* agent=reviewer/m);
  assert.match(found, /^local project settings .* disableAllHooks/m);
  assert.match(found, /shadows the framework agent 'searcher'/);
  assert.match(found, /project instructions .*CLAUDE\.md/);
  assert.match(found, /managed settings .* allowManagedHooksOnly/);
  assert.match(found, /CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=8/);
  assert.doesNotMatch(found, /absent\.json/);
  assert.match(managedConflicts({}, 'x')[0], /present/);
  assert.match(overrides({ project: mkdtempSync(join(tmpdir(), 'p-')), registry: { source: 'HKLM', json: { agent: 'x' } } })[0], /managed policy HKLM sets agent=x/);
});

test('CLI: real stdin/stdout round trip with apostrophes and Unicode in paths', () => {
  const run = (event) => spawnSync(process.execPath, [GUARD], { input: JSON.stringify(event), encoding: 'utf8' });
  const r = run(worker('test-engineer', 'Write', { file_path: "C:\\repo\\src\\Tiếng Việt's \"app\".js" }));
  assert.equal(r.status, 0);
  const reason = JSON.parse(r.stdout).hookSpecificOutput.permissionDecisionReason;
  assert.ok(reason.includes("Tiếng Việt's \"app\".js"), reason);
  assert.equal(run(worker('test-engineer', 'Write', { file_path: 'C:\\repo\\tests\\ở đây.test.js' })).stdout, '');
  assert.notEqual(spawnSync(process.execPath, [GUARD], { input: '{"hook_event_name":"PreToolUse",', encoding: 'utf8' }).status, 0, 'broken input exits non-zero');
});

test('settings wrapper fails closed for subagents and open for the main session (Git Bash)', (t) => {
  const bash = join(dirname(dirname(dirname(execFileSync('git', ['--exec-path'], { encoding: 'utf8' }).trim()))), 'bin', 'bash.exe');
  if (!existsSync(bash)) return t.skip('Git Bash not found');
  const settings = JSON.parse(execFileSync(process.execPath, ['-e', `process.stdout.write(require('fs').readFileSync(${JSON.stringify(fileURLToPath(new URL('../settings.json', import.meta.url)))}, 'utf8'))`], { encoding: 'utf8' }));
  const wrapper = settings.hooks.PreToolUse[0].hooks[0].command.replace('{{CLAUDE_DIR}}/hooks/agent-guard.mjs', join(tmpdir(), 'missing-guard.mjs').replace(/\\/g, '/'));
  const run = (event) => spawnSync(bash, ['-c', wrapper], { input: JSON.stringify(event), encoding: 'utf8' });
  assert.equal(run(worker('developer', 'Bash', { command: 'ls' })).status, 2);
  assert.notEqual(run(main('Bash', { command: 'ls' })).status, 2);
});
