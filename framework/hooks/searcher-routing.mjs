// Forces file search/read in the main thread through the `searcher` subagent (Haiku 5.5).
// PreToolUse: denies direct lookups and normalises Agent calls. PostToolUse: proves which model ran.
// Subagents keep their own tools; searcher's shell is limited to an allowlist of read-only commands.
// A crash is non-blocking for everyone else so it cannot brick sessions; the settings.json wrapper turns it into exit 2 for searcher.
import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

export const AGENT = 'searcher';
export const MODEL = 'claude-haiku-5-5';

const IMAGE = /\.(png|jpe?g|gif|webp|bmp)$/i; // the main thread must see screenshots itself
const SECRET = /(^|[\\/])(\.env[^\\/]*|\.credentials\.json|\.claude\.json|\.netrc|\.npmrc|\.pypirc|\.ssh([\\/].*)?|\.aws([\\/].*)?|id_(rsa|ed25519|ecdsa|dsa)|secrets?\.[^\\/]+|[^\\/]*\.(pem|key|p12|pfx|keystore|jks))$/i;

// Read commands in any position. FILTERS only count when they do not read a pipe.
const READERS = new Set(['cat', 'tac', 'nl', 'less', 'more', 'bat', 'type', 'rg', 'ripgrep', 'ag', 'ack', 'find', 'fd', 'ls', 'dir', 'tree', 'strings', 'xxd', 'od', 'hexdump',
  'get-content', 'gc', 'get-childitem', 'gci', 'select-string', 'sls']);
const FILTERS = new Set(['grep', 'egrep', 'fgrep', 'head', 'tail', 'sed', 'awk', 'gawk', 'cut', 'sort', 'uniq', 'wc', 'jq']);
const WRAPPERS = /^(sudo|command|builtin|env|time|exec|nohup|if|then|elif|else|do|while|until|!)\s+/;
const DOTNET_READ = /\[(System\.)?IO\.(File\]::(Read|Open)|Directory\]::(Get|Enumerate))/i;

/** Returns the first shell command that reads or searches files, or null. Best effort, not a shell parser. */
export function shellLookup(command) {
  if (DOTNET_READ.test(command)) return '[IO.File]';
  const code = command
    .replace(/<<-?\s*(['"]?)([\w-]+)\1[^\n]*\n[\s\S]*?\n\s*\2(?=\s|$)/g, '<<HEREDOC') // bodies are data
    .replace(/'[^']*'|"(?:[^"\\]|\\.)*"/g, (q) => (q[0] === '"' && /\$\(|`/.test(q) ? q : '""')) // so is prose
    .replace(/(^|\s)#.*$/gm, '$1');

  const parts = code.split(/(\|\||&&|\||;|&|\n|\$\(|`|\(|\)|\{|\})/);
  for (let n = 0; n < parts.length; n += 2) {
    let seg = parts[n].trim().replace(/^\$[\w:]+\s*=\s*/, '').replace(/^"+/, '');
    while (/^\w+=\S*\s+/.test(seg)) seg = seg.replace(/^\w+=\S*\s+/, '');
    while (WRAPPERS.test(seg)) seg = seg.replace(WRAPPERS, '');
    let afterPipe = parts[n - 1] === '|';
    if (/^xargs\s/.test(seg)) { seg = seg.replace(/^xargs\s+(-\S+\s+)*/, ''); afterPipe = false; } // xargs feeds file names
    const tokens = seg.split(/\s+/);
    const name = (tokens[0].split(/[\\/]/).pop() ?? '').toLowerCase().replace(/\.(exe|cmd|bat|ps1)$/, '');
    if (!name) continue;

    if (name === 'cat' && /<</.test(seg)) continue; // cat <<EOF only prints its heredoc
    if (name === 'git' && /^git(\s+-C\s+\S+|\s+-\S+)*\s+(grep|ls-files)\b/.test(seg)) return 'git grep/ls-files';
    if (name === 'codegraph' && /^explore\b/.test(tokens[1] ?? '')) return 'codegraph explore';
    if (READERS.has(name)) return name;
    if (!afterPipe && FILTERS.has(name) && !(name === 'sed' && /\s-i\b/.test(seg))) return name;
  }
  return null;
}

// --- Shell commands searcher may run: an allowlist that fails closed. Anything unproven read-only is denied. ---
const SAFE_COMMANDS = new Set(['cat', 'tac', 'nl', 'rev', 'head', 'tail', 'bat', 'type', 'grep', 'egrep', 'fgrep', 'rg', 'rg.exe', 'find', 'fd', 'ls', 'dir', 'tree', 'pwd', 'cd',
  'wc', 'cut', 'tr', 'sort', 'uniq', 'paste', 'comm', 'column', 'jq', 'diff', 'cmp', 'stat', 'du', 'df', 'file', 'od', 'hexdump', 'strings', 'base64', 'md5sum', 'sha1sum', 'sha256sum',
  'basename', 'dirname', 'realpath', 'readlink', 'which', 'where', 'echo', 'printf', 'test', 'true', 'false', 'sed', 'awk', 'gawk', 'git', 'codegraph', 'codegraph.cmd', 'xargs',
  'get-content', 'gc', 'get-childitem', 'gci', 'select-string', 'sls', 'select-object', 'select', 'where-object', '?', 'measure-object', 'measure', 'sort-object', 'group-object',
  'test-path', 'resolve-path', 'split-path', 'join-path', 'get-item', 'gi', 'get-itemproperty', 'get-filehash', 'get-location', 'get-command', 'compare-object', 'convertfrom-json',
  'format-list', 'fl', 'format-table', 'ft', 'out-string', 'set-location', 'write-output']);
const WRITE_ARGS = { // flags that make an allowlisted command write files or run programs
  find: /\s-(delete|exec|execdir|ok|okdir|fprint0?|fprintf|fls)\b/,
  fd: /\s(-x|-X|--exec|--exec-batch)\b/,
  rg: /\s--(pre|hostname-bin)\b/,
  'rg.exe': /\s--(pre|hostname-bin)\b/,
  sort: /\s(-[a-zA-Z]*o|--output|--compress-program)/,
  tree: /\s-o\b/,
  file: /\s(-C|--compile)\b/,
  bat: /\s--pager/,
};
const XARGS_SAFE = new Set(['cat', 'head', 'tail', 'grep', 'wc', 'ls', 'stat']); // stdin becomes arguments, so only commands with no write flag
const GIT_READ = new Set(['status', 'log', 'show', 'diff', 'blame', 'grep', 'ls-files', 'ls-tree', 'rev-parse', 'cat-file', 'shortlog', 'describe', 'rev-list', 'merge-base',
  'show-ref', 'for-each-ref', 'name-rev', 'show-branch', 'diff-tree', 'count-objects']);
const GIT_FORMS = {
  branch: /^(\s+(--show-current|--list|-l|-a|--all|-r|--remotes|-vv?))*$/,
  tag: /^\s+(-l|--list)\b/,
  remote: /^(\s+-v)?$/,
  stash: /^\s+list\b/,
  config: /^\s+(--get|--get-all|--get-regexp|--list|-l)\b/,
  worktree: /^\s+list\b/,
  reflog: /^\s+show\b/,
};

function gitDenied(seg) {
  const tokens = seg.split(/\s+/).slice(1);
  let i = 0;
  while (tokens[i]?.startsWith('-')) {
    if (tokens[i] === '-C') i += 2;
    else if (/^(--no-pager|--git-dir=.*|--work-tree=.*)$/.test(tokens[i])) i += 1;
    else return `git option ${tokens[i]}`; // -c can run programs
  }
  const verb = tokens[i];
  const rest = tokens.slice(i + 1).join(' ').replace(/^(?=.)/, ' ');
  if (/\s(--output|--ext-diff|-O|--open-files-in-pager)/.test(rest)) return `git ${verb} with a flag that writes or runs programs`;
  if (GIT_READ.has(verb) || GIT_FORMS[verb]?.test(rest)) return null;
  return `git ${verb ?? ''}${verb && GIT_FORMS[verb] ? ' in this form' : ''}`;
}

function segmentDenied(seg, tool, nextDelimiter) {
  const tokens = seg.split(/\s+/);
  if (tokens[0].startsWith('$')) {
    if (tool === 'PowerShell' && !seg.includes('=') && nextDelimiter !== '(') return null; // $_.Length -gt 5
    return `"${tokens[0]}" as a command, an assignment or a method call`;
  }
  const name = tool === 'PowerShell' ? tokens[0].toLowerCase() : tokens[0];
  if (!SAFE_COMMANDS.has(name)) return `"${tokens[0]}" is not on the read-only list`;
  if (name === 'git') return gitDenied(seg);
  if (name.startsWith('codegraph')) return tokens[1] === 'explore' ? null : 'codegraph other than explore';
  if (name === 'xargs') {
    const next = tokens.slice(1).find((t) => !t.startsWith('-'));
    return XARGS_SAFE.has(next) ? null : `xargs ${next ?? ''}`;
  }
  if (name === 'sed' || name === 'awk' || name === 'gawk') {
    if (/\s-[a-zA-Z]*i|--in-place/.test(seg)) return `${name} in-place`;
    return /\s--sandbox\b/.test(seg) ? null : `${name} without --sandbox`; // --sandbox disables its write and exec features
  }
  if (name === 'uniq' && tokens.slice(1).filter((t) => !t.startsWith('-')).length > 1) return 'uniq with an output file';
  return WRITE_ARGS[name]?.test(seg) ? `${name} with a flag that writes or runs programs` : null;
}

/** Why searcher may not run this shell command, or null if it is proven read-only. */
export function shellDenied(command, tool = 'Bash') {
  if (/[\\`]["']/.test(command)) return 'an escaped quote';
  if (command.split(/[\s"'=:;|&()<>,]+/).some((t) => SECRET.test(t))) return 'a path that looks like a secret';
  if (/\$(env:)?\w*(key|token|secret|pass|cred|auth)\w*/i.test(command)) return 'a secret-looking variable';

  let problem = null;
  const code = command.replace(/'[^']*'|"[^"]*"/g, (quoted, at, all) => {
    const before = all[at - 1];
    const body = quoted.slice(1, -1);
    if (body.startsWith('-')) problem = 'a quoted flag';
    if (quoted[0] === '"' && /\$\(|`/.test(body)) problem = 'command substitution';
    if (before && !/[\s=(|;]/.test(before)) problem = 'a quote joined to other text';
    return '""';
  });
  if (problem) return problem;
  if (/['"](?!")/.test(code.replace(/""/g, ''))) return 'an unbalanced quote';
  if (/\$\(|`|<<|::|\$""/.test(code)) return 'command substitution, a heredoc or a .NET call';

  const noSafeRedirects = code.replace(/\d?>&\d/g, '').replace(/(&|\*|\d)?>\s*(\/dev\/null|\$null)(?=\s|$)/gi, '');
  if (noSafeRedirects.includes('>')) return 'an output redirect';

  const parts = noSafeRedirects.split(/(\|\||&&|\||;|&|\n|\(|\)|\{|\})/);
  if (parts.includes('&')) return 'a background or call operator';
  for (let n = 0; n < parts.length; n += 2) {
    const seg = parts[n].trim();
    if (seg === '') continue;
    const reason = segmentDenied(seg, tool, parts[n + 1]);
    if (reason) return reason;
  }
  return null;
}

const denyWith = (reason) => ({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } });

const deny = (what) => ({
  hookSpecificOutput: {
    hookEventName: 'PreToolUse',
    permissionDecision: 'deny',
    permissionDecisionReason:
      `searcher-routing: ${what} is not allowed in the main thread. Call Agent with subagent_type "searcher" and ` +
      'ask for paths, line numbers and verbatim excerpts, then work from its report without searching again. ' +
      'To edit an existing file, Read it with limit:1 (the runtime requires a Read before Edit) and take old_string from the report.',
  },
});

/** PreToolUse decision for one tool call, or null to leave it alone. */
export function preToolUse({ tool_name: tool, tool_input: input = {}, agent_id: agentId, agent_type: agentType }, env = process.env) {
  const paths = [input.file_path, input.path, input.glob, tool === 'Glob' ? input.pattern : undefined].filter(Boolean);

  if (agentType === AGENT && ['Read', 'Grep', 'Glob'].includes(tool) && paths.some((p) => SECRET.test(p))) {
    return denyWith('searcher-routing: this path looks like a secret. Do not read it; report it as not accessible.');
  }
  if (agentType === AGENT && (tool === 'Bash' || tool === 'PowerShell')) {
    const reason = shellDenied(input.command ?? '', tool);
    if (reason) {
      return denyWith(`searcher-routing: refused, ${reason}. searcher may only read and search; report this as not done and do not try to work around it. ` +
        'Keep commands simple: no redirects to files, command substitution, loops or variables as commands. sed and awk need --sandbox.');
    }
    // Stops git status/diff from refreshing .git/index, so even those write nothing.
    const quietGit = tool === 'Bash' ? 'export GIT_OPTIONAL_LOCKS=0; ' : "$env:GIT_OPTIONAL_LOCKS='0'; ";
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow', updatedInput: { ...input, command: quietGit + input.command } } };
  }
  if (agentId || agentType === AGENT) return null;

  if (tool === 'Read') return input.limit === 1 || IMAGE.test(input.file_path ?? '') ? null : deny(`Read ${input.file_path}`);
  if (tool === 'Grep' || tool === 'Glob') return deny(tool);
  if (/^mcp__codegraph__|__script-read$/.test(tool)) return deny(tool);
  if (tool === 'Bash' || tool === 'PowerShell') {
    const hit = shellLookup(input.command ?? '');
    return hit ? deny(`shell command "${hit}"`) : null;
  }
  if (tool === 'Agent' && (input.subagent_type === AGENT || input.subagent_type === 'Explore')) {
    const override = env.CLAUDE_CODE_SUBAGENT_MODEL;
    if (override && override !== MODEL) {
      return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny',
        permissionDecisionReason: `searcher-routing: CLAUDE_CODE_SUBAGENT_MODEL=${override} would replace ${MODEL}. Tell the user to unset it; do not treat this lookup as done.` } };
    }
    const { model: _model, ...rest } = input; // no per-call model override
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow',
      updatedInput: { ...rest, subagent_type: AGENT, run_in_background: false } } };
  }
  return null;
}

/** PostToolUse check: the report only counts if the subagent transcript shows Haiku 5.5. */
export function postToolUse({ tool_name: tool, tool_response: res, transcript_path: transcript }) {
  if (tool !== 'Agent' || res?.agentType !== AGENT) return null;
  const file = `${(transcript ?? '').replace(/\.jsonl$/, '')}/subagents/agent-${res.agentId}.jsonl`;
  const models = !existsSync(file) ? [] : [...new Set(readFileSync(file, 'utf8').split('\n')
    .flatMap((line) => { try { return [JSON.parse(line).message?.model]; } catch { return []; } })
    .filter((m) => m && m !== '<synthetic>'))];
  if (models.length === 1 && models[0] === MODEL) return null;
  const reason = models.length === 0
    ? `searcher-routing: NOT VERIFIED, no model found in ${file}. Tell the user the lookup's model could not be confirmed.`
    : `searcher-routing: searcher ran on ${models.join(', ')}, expected ${MODEL}. A project-scope searcher.md may be shadowing the user one. Tell the user; do not present this as a Haiku 5.5 lookup.`;
  return { decision: 'block', reason };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const input = JSON.parse(readFileSync(0, 'utf8'));
  const output = input.hook_event_name === 'PostToolUse' ? postToolUse(input) : preToolUse(input);
  if (output) process.stdout.write(JSON.stringify(output));
}
