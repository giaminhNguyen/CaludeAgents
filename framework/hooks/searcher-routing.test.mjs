// Run: node --test "C:/Users/minhng/.claude/hooks/searcher-routing.test.mjs"
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { MODEL, postToolUse, preToolUse, shellDenied, shellLookup } from './searcher-routing.mjs';

const decision = (call, env = {}) => preToolUse(call, env)?.hookSpecificOutput?.permissionDecision ?? 'pass';
const sub = { agent_id: 'a1', agent_type: 'searcher' };

for (const command of [
  'cat f', 'cat "f g"', 'head -5 f', 'grep -rn a .', 'rg a', 'find . -name x', 'ls -la', 'cd x && ls', 'sed -n 1,2p f',
  'cat f | grep x', 'x=$(cat f)', 'FOO=1 cat f', '/usr/bin/cat f', 'C:/tools/rg.exe a', 'echo a | xargs cat', 'for f in $(find .); do :; done',
  'git grep a', 'git -C p ls-files', 'codegraph explore Foo', 'codegraph.cmd explore Foo',
  'Get-Content f', 'gc f', '$a = Get-Content f', 'Get-ChildItem -Recurse', 'Select-String a f', "[IO.File]::ReadAllText('f')", 'if (Test-Path x) { Get-Content x }',
]) test(`denies: ${command}`, () => assert.notEqual(shellLookup(command), null));

for (const command of [
  'npm test 2>&1 | tail -20', 'git log | head', 'dotnet test | grep FAIL', 'node --test', 'git status', 'git diff', 'git log --grep=x',
  'mkdir x && cd x', 'sed -i s/a/b/ f', 'echo "grep this; cat that"', "echo 'it; ls'", 'Test-Path x', '# cat f',
  "git commit -m \"$(cat <<'EOF'\nsubject; cat the file\nls here\nEOF\n)\"", 'cat > f <<EOF\nls\nEOF', 'codegraph status',
]) test(`allows: ${command.split('\n')[0]}`, () => assert.equal(shellLookup(command), null));

for (const command of [
  'cat f', 'cat "a b.txt"', 'head -5 f', 'tail -n 3 f', 'grep -rn "a b" src', 'rg --glob="*.cs" -n Foo', 'find . -name "*.cs"', 'fd foo', 'ls -la', 'tree -L 2', 'wc -l f',
  'cat f | grep x | sort | uniq -c', 'ls | xargs cat', 'cd src && ls', 'sed --sandbox -n 1,5p f', 'awk --sandbox "{print}" f', 'stat f', 'diff a b',
  'git status --short', 'git log --oneline -5', 'git show HEAD:a.cs', 'git diff --stat', 'git blame f', 'git grep Foo', 'git ls-files', 'git -C p log', 'git --no-pager log',
  'git --git-dir=.git_temp --work-tree=. status', 'git branch --show-current', 'git branch -a', 'git remote -v', 'git tag -l', 'git stash list', 'git config --get user.name',
  'codegraph explore Foo', 'echo hi', 'cat f 2>&1 | head', 'ls nope 2>/dev/null',
]) test(`searcher may run: ${command}`, () => assert.equal(shellDenied(command), null));

for (const command of [
  'Get-Content f', 'Get-ChildItem -Recurse -Filter "*.cs"', 'Select-String -Path f -Pattern "a"', 'gci | Where-Object { $_.Length -gt 5 } | Select-Object -First 3', 'Test-Path x', 'git status', 'ls 2>$null',
]) test(`searcher may run (PowerShell): ${command}`, () => assert.equal(shellDenied(command, 'PowerShell'), null));

for (const command of [
  // plain writes
  'rm f', 'mv a b', 'cp a b', 'touch f', 'mkdir d', 'tee f', 'cat f | tee g', 'chmod +x f', 'ln -s a b', 'dd of=f', 'truncate -s0 f',
  // redirects
  'echo hi > f', 'echo hi >> f', 'cat a >f', 'ls &> f', 'ls 2> err', 'echo > /dev/nullx',
  // write flags of allowed commands
  'find . -delete', 'find . -exec rm {} ;', 'find . -fprint f', 'fd x -x rm', 'rg --pre evil x', 'sort -o f g', 'sort -uo f g', 'sort --output=f g', 'tree -o f', 'uniq a b', 'file -C',
  'sed -i s/a/b/ f', 'sed --sandbox -i s/a/b/ f', 'sed --sandbox -ni 1p f', 'sed s/a/b/w_out f', 'awk "{print > \\"f\\"}" g', 'awk "{system(1)}" f',
  // git that writes
  'git add .', 'git commit -m x', 'git checkout f', 'git reset --hard', 'git clean -fd', 'git push', 'git pull', 'git fetch', 'git stash', 'git stash pop', 'git branch new', 'git branch -D x', 'git tag v1', 'git remote add a b',
  'git config user.name x', 'git diff --output=f', 'git log --output=f', 'git diff --ext-diff', 'git grep -O x', 'git -c core.pager=evil log', 'git tp status', 'git', 'git reflog expire', 'git worktree add x',
  // interpreters and indirection
  'python -c "x"', 'node -e "x"', 'bash -c "rm f"', 'sh x.sh', 'pwsh -c "x"', 'eval rm', 'source x', '. x', 'exec rm f', 'env rm f', 'command rm f', 'sudo cat f', './cat f', '/tmp/cat f', 'C:/x/cat f',
  // evasion
  '"rm" f', "'rm' f", 'r"m" f', 'r\\m f', 'c?t f', '$x f', 'x=rm; $x f', 'PATH=/evil cat f', 'GIT_EXTERNAL_DIFF=e git diff', 'find . "-delete"', "find . '-exec' rm", 'find . -de"lete"', 'git "--output=f"',
  'echo \\" ; rm f ; echo "x"', 'echo "a\\" "; rm f; echo \\"', 'find . $(echo -delete)', 'find . `echo -delete`', 'echo "$(rm f)"', 'cat f; rm f', 'cat f && rm f', 'cat f || rm f', 'cat f | rm', 'cat f & rm f', 'cat f\nrm f', '(rm f)', '{ rm f; }',
  'echo x | xargs rm', 'echo -delete | xargs find .', 'ls | xargs sh -c rm', 'for f in -delete; do find . $f; done', 'cat <<EOF\nx\nEOF', 'cat f # ok\nrm f', 'find . {-delete,-print}', 'echo "unbalanced',
  // secrets
  'cat .env', 'cat "a/.env.local"', 'cat ~/.ssh/id_rsa', 'git show HEAD:.env', 'cat ~/.claude/.credentials.json', 'head release.keystore', 'echo $ANTHROPIC_API_KEY', 'ls ~/.ssh', 'printenv', 'env',
]) test(`searcher must not run: ${command.split('\n').join(' / ')}`, () => assert.notEqual(shellDenied(command), null));

for (const command of [
  'Remove-Item f', 'rm f', 'Set-Content f x', 'Out-File f', 'Add-Content f x', 'New-Item f', 'Move-Item a b', 'Copy-Item a b', 'Tee-Object f', 'Invoke-Expression x', 'iex x', '& $x', '& "rm" f',
  'Get-Content f | Out-File g', 'Get-Content f > g', 'gci | Remove-Item', 'gci | ForEach-Object { Remove-Item $_ }', 'gci | Where-Object { $_.Delete() }', '(Get-Item f).Delete()', "[IO.File]::WriteAllText('f','x')",
  "[IO.File]::Delete('f')", 'Get-Content ([IO.File]::Delete("f"))', '$x = 1', '$env:PATH = 1', 'Remo`ve-Item f', 'New-Object x', 'Start-Process x', '<# x #> rm f', 'Get-Content .env', 'gc ~/.ssh/id_rsa', 'echo $env:GITHUB_TOKEN',
]) test(`searcher must not run (PowerShell): ${command}`, () => assert.notEqual(shellDenied(command, 'PowerShell'), null));

test('searcher shell is allowed only through the guard, with git locks off', () => {
  const ok = preToolUse({ tool_name: 'Bash', tool_input: { command: 'git status' }, ...sub }, {});
  assert.equal(ok.hookSpecificOutput.permissionDecision, 'allow');
  assert.equal(ok.hookSpecificOutput.updatedInput.command, 'export GIT_OPTIONAL_LOCKS=0; git status');
  const ps = preToolUse({ tool_name: 'PowerShell', tool_input: { command: 'gci' }, ...sub }, {});
  assert.match(ps.hookSpecificOutput.updatedInput.command, /^\$env:GIT_OPTIONAL_LOCKS='0'; gci$/);
  assert.equal(decision({ tool_name: 'Bash', tool_input: { command: 'rm f' }, ...sub }), 'deny');
  assert.equal(decision({ tool_name: 'Bash', tool_input: {}, agent_id: 'a2', agent_type: 'gameplay-programmer' }), 'pass');
});

test('main thread lookups are denied', () => {
  for (const tool of ['Grep', 'Glob', 'mcp__codegraph__codegraph_explore', 'mcp__ai-game-developer__script-read']) {
    assert.equal(decision({ tool_name: tool, tool_input: {} }), 'deny', tool);
  }
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'a.cs' } }), 'deny');
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'a.cs', limit: 50 } }), 'deny');
});

test('edit stamp and images stay readable in the main thread', () => {
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'a.cs', limit: 1 } }), 'pass');
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'shot.PNG' } }), 'pass');
});

test('non-lookup tools and every subagent pass', () => {
  assert.equal(decision({ tool_name: 'Edit', tool_input: {} }), 'pass');
  assert.equal(decision({ tool_name: 'Agent', tool_input: { subagent_type: 'gameplay-programmer' } }), 'pass');
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'a.cs' }, agent_id: 'a2', agent_type: 'gameplay-programmer' }), 'pass');
  assert.equal(decision({ tool_name: 'Grep', tool_input: { pattern: 'x' }, ...sub }), 'pass');
});

test('searcher cannot read secret paths', () => {
  for (const file_path of ['C:\\u\\.claude\\.credentials.json', 'a/.env.local', 'b/release.keystore', 'c/.ssh/config', 'd/id_rsa', 'e/server.pem']) {
    assert.equal(decision({ tool_name: 'Read', tool_input: { file_path }, ...sub }), 'deny', file_path);
  }
  assert.equal(decision({ tool_name: 'Grep', tool_input: { pattern: 'x', path: 'a/.env' }, ...sub }), 'deny');
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'a/Environment.cs' }, ...sub }), 'pass');
  assert.equal(decision({ tool_name: 'Read', tool_input: { file_path: 'a/KeyMap.cs' }, ...sub }), 'pass');
});

test('Agent calls are normalised to searcher on the pinned model', () => {
  for (const subagent_type of ['searcher', 'Explore']) {
    const out = preToolUse({ tool_name: 'Agent', tool_input: { subagent_type, prompt: 'p', model: 'opus', run_in_background: true } }, {});
    assert.deepEqual(out.hookSpecificOutput.updatedInput, { subagent_type: 'searcher', prompt: 'p', run_in_background: false });
  }
});

test('a global subagent model override is refused, not obeyed', () => {
  const call = { tool_name: 'Agent', tool_input: { subagent_type: 'searcher' } };
  assert.equal(decision(call, { CLAUDE_CODE_SUBAGENT_MODEL: 'opus' }), 'deny');
  assert.equal(decision(call, { CLAUDE_CODE_SUBAGENT_MODEL: MODEL }), 'allow');
});

test('post check names the wrong model and reports what it could not verify', () => {
  const dir = mkdtempSync(join(tmpdir(), 'searcher-routing-'));
  mkdirSync(join(dir, 's', 'subagents'), { recursive: true });
  const write = (id, ...models) => writeFileSync(join(dir, 's', 'subagents', `agent-${id}.jsonl`),
    models.map((model) => JSON.stringify({ type: 'assistant', message: { model } })).join('\n') + '\nnot json\n');
  const run = (agentId) => postToolUse({ tool_name: 'Agent', transcript_path: join(dir, 's.jsonl'), tool_response: { agentType: 'searcher', agentId } });

  write('ok', MODEL, '<synthetic>', MODEL);
  assert.equal(run('ok'), null);
  write('bad', MODEL, 'claude-opus-5-5');
  assert.match(run('bad').reason, /claude-opus-5-5, expected|expected claude-haiku-5-5/);
  assert.match(run('missing').reason, /NOT VERIFIED/);
  assert.equal(postToolUse({ tool_name: 'Agent', tool_response: { agentType: 'gameplay-programmer', agentId: 'x' } }), null);
});
