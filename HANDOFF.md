# Global Agent Framework v1.1 — Handoff tích hợp

Tài liệu này đủ để một người hoặc một coding agent tích hợp framework vào bất kỳ scope nào mà không cần đọc lại hội thoại gốc. Đặc tả ban đầu ở [`GLOBAL_AGENT_FRAMEWORK_INPUT.md`](GLOBAL_AGENT_FRAMEWORK_INPUT.md). Nếu hai tài liệu khác nhau, mục **2. Quyết định đã chốt sau đặc tả** dưới đây là bản mới hơn.

**Trạng thái:** repository chứa bản framework đã kiểm thử. Bản này **chưa được cài vào scope nào** (theo quyết định của User). Muốn cài thì làm theo mục 4.

## 1. Hệ thống (giữ nguyên khi chuyển scope)

- **Commander**: main session chạy Opus 5.5 theo profile `commander`. Commander là authority duy nhất: tiếp nhận yêu cầu, lập kế hoạch, giao việc, tổng hợp, kiểm chứng và quyết định khi nào xong. Commander tự đọc file, tìm code, xem Git và chạy lệnh chẩn đoán; worker là trợ giúp, không phải bước bắt buộc.
- **Worker** chỉ làm việc được giao, không gọi agent, không đổi scope, kiến trúc, model hay policy.
- Agent built-in và agent của plugin (`Explore`, `Plan`, `general-purpose`, `claude-code-guide`...) vẫn dùng được.

| Profile | Model (ID cố định) | Tool | Giới hạn bổ sung (hook `agent-guard`) |
|---|---|---|---|
| `commander` (main) | `claude-opus-5-5` | Toàn bộ tool của session | Không bị giới hạn; không được gọi chính nó như subagent |
| `searcher` | `claude-haiku-5-5` | Read, Grep, Glob, Bash, PowerShell, codegraph_explore | Shell chỉ chạy lệnh đọc (allowlist trong `searcher-routing.mjs`); không ghi |
| `researcher` | `claude-haiku-5-5` | Read, Grep, Glob, WebFetch, WebSearch | Không ghi, không shell |
| `commit-writer` | `claude-haiku-5-5` | Read | Chỉ đọc file staged diff do Commander đưa; không ghi, không shell |
| `developer` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep, Bash, PowerShell | Không `run_in_background` |
| `debugger` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep, Bash, PowerShell | Không `run_in_background` |
| `test-engineer` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep, Bash, PowerShell | Edit/Write chỉ vào file test; ghi qua shell ngoài phạm vi bị phát hiện khi dừng; không `run_in_background` |
| `documentation-writer` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep | Edit/Write chỉ vào tài liệu; không shell |
| `opus-auditor` | `claude-opus-5-5` | Read, Grep, Glob | Chỉ cho Critical; không ghi, không shell |

Quy tắc điều hành (chi tiết trong body `framework/agents/commander.md`):

- Tối đa **3 subagent đang chạy đồng thời**, tính cả Auditor (giới hạn native). Task phụ thuộc chạy tuần tự.
- Retry tối đa 2 vòng sau lần đầu; hết thì báo User.
- Autonomy **Medium**: hỏi User ở các điểm Critical (kiến trúc lớn, migration/dữ liệu, auth/security, production, hành động phá hủy, mở rộng scope, đổi generation model).
- Chất lượng Low/Medium/High/Critical; Critical qua `opus-auditor` trước khi kết thúc.
- **Kiểm chứng worker**: `Done` chỉ là lời khai. Commander tự xem `git status`/`git diff`, exit code, output test và task nền còn chạy; thiếu bằng chứng thì coi là `Partial`/`Blocked`.
- Git: không thao tác phá hủy, không push. Commit message do `commit-writer` viết từ staged diff, tiếng Anh, không AI attribution, không đổi author/committer/identity, không viết lại lịch sử.
- Diff cho `commit-writer` và `opus-auditor` được Commander lưu vào thư mục `.git/` của repo (ví dụ `.git/commit-writer.diff`): nằm trong working directory nên worker đọc được mà không bị hỏi quyền, và Git không bao giờ commit nó. Lưu ra thư mục tạm ngoài repo làm worker bị từ chối quyền đọc (đã gặp trong E2E).

## 2. Quyết định đã chốt sau đặc tả

1. **Main session dùng setting `"agent": "commander"`** (User chọn). Đã kiểm chứng trên Claude Code 2.1.323: body của agent **thay** system prompt mặc định của Claude Code (còn lại prompt Agent SDK chung + body + CLAUDE.md + tool descriptions). Body của commander bổ sung các chỉ dẫn vận hành cốt lõi nhưng không tương đương prompt mặc định.
2. **Không dùng `tools: Agent(...)`** trong commander: khai báo `tools` làm main session mất MCP tools, skills và deferred tools.
3. **Không chặn agent ngoài framework.** Hook chỉ chặn: gọi `commander` như subagent, và worker gọi bất kỳ agent nào.
4. **Bỏ quy tắc mọi tra cứu phải qua `searcher`.** File `framework/CLAUDE.md` (khối `AGENT_FRAMEWORK_SEARCHER_*`) đã bị xoá khỏi bundle; `searcher-routing.mjs` giờ chỉ guard chính subagent `searcher`.
5. **Hook chạy bằng Node, đăng ký ở settings-level.** Đặc tả ban đầu ưu tiên PowerShell; đo thực tế PowerShell khởi động ~250 ms/lần so với Node ~40 ms, và Node vốn là dependency của `searcher-routing`. Hook khai trong frontmatter agent không chạy khi test, nên mọi guard nằm ở settings.
6. **Concurrency dùng native `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=3`** (có trong binary 2.1.323 và tài liệu chính thức; vượt giới hạn thì Agent call bị từ chối với `Concurrent subagent limit reached`). Bộ đếm slot tự viết đã bị gỡ.
7. **Thêm `commit-writer`** (Haiku 5.5). Roster: 9 profile (Commander + 7 worker + Auditor).
8. **Model ghi bằng ID đầy đủ** để generation không đổi khi alias trỏ sang model khác.
9. **Không cài vào scope nào**; test User Scope cô lập bị bỏ theo quyết định của User (cần token xác thực riêng).

## 3. Nội dung bundle và đích cài đặt

`{{CLAUDE_DIR}}` là placeholder cho thư mục cấu hình của scope đích, viết bằng dấu `/` (ví dụ `C:/Users/<user>/.claude`). Placeholder chỉ có trong `framework/settings.json`.

| File trong repo | Đích | Cách đưa vào |
|---|---|---|
| `framework/agents/*.md` (9 file) | `{{CLAUDE_DIR}}/agents/` | Copy. Nếu đích đã có file cùng tên (ví dụ `searcher.md`): diff, backup, rồi mới thay. |
| `framework/hooks/agent-guard.mjs`, `searcher-routing.mjs` | `{{CLAUDE_DIR}}/hooks/` | Copy cả hai (agent-guard import searcher-routing). File `*.test.mjs` không cần cài. |
| `framework/settings.json` | Merge vào `{{CLAUDE_DIR}}/settings.json` | Merge từng key, không thay file (mục 4). |

### Các key trong `framework/settings.json`

- `agent: "commander"`.
- `env.CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS: "3"`: giới hạn đồng thời native.
- `env.CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH: "1"`: tắt subagent lồng nhau (lớp thứ hai bên cạnh hook).
- `hooks.SessionStart`: phát hiện override/managed policy.
- `hooks.PreToolUse` `^(Agent|Edit|Write|NotebookEdit|Bash|PowerShell)$`: mọi guard. Wrapper bash **fail-closed cho subagent** (hook lỗi hoặc thiếu Node thì chặn tool call của worker) và fail-open cho main session.
- `hooks.PostToolUse` `^Agent$`: kiểm model thực tế của `searcher` từ transcript.
- `hooks.SubagentStart` / `SubagentStop` `^(test-engineer|documentation-writer)$`: chụp và so `git status` để phát hiện ghi ngoài phạm vi.

Merge mảng hooks bằng cách **thêm entry**; giữ mọi hook khác (statusline, orca, codegraph...).

## 4. Quy trình tích hợp (mặc định: User Scope, Windows native)

1. **Kiểm tra read-only**: `claude --version` (đã kiểm trên 2.1.323); Node trong PATH; Git for Windows (Claude Code chạy hook command bằng Git Bash); thư mục cấu hình thực tế (`%USERPROFILE%\.claude` hoặc `CLAUDE_CONFIG_DIR`). Xem `/status` để biết nguồn settings đang áp dụng, gồm managed.
2. **Backup** `settings.json`, `CLAUDE.md`, `agents/`, `hooks/` ra ngoài repository, có timestamp. Không commit backup.
3. **Copy và render** theo mục 3.
4. **Merge** `settings.json`. Trên máy đang dùng bản cũ của Searcher (máy của User): **gỡ** các entry cũ gọi `searcher-routing.mjs` trực tiếp (PreToolUse matcher `^(Read|Grep|Glob|Bash|PowerShell|Agent|...)$` và PostToolUse `^Agent$`), và gỡ khối "File lookup goes through `searcher`" trong `CLAUDE.md`; nếu giữ, main session vẫn bị buộc tra cứu qua searcher và hook chạy trùng. Parse lại JSON sau khi ghi; ở chế độ `-p`, settings sai bị bỏ qua im lặng.
5. **Kiểm chứng** theo mục 6, gồm `claude doctor` và một session ở project không có `.claude/`.
6. **Rollback**: chép lại các file đã backup; xoá các file framework mới thêm (`agents/{commander,researcher,developer,debugger,test-engineer,documentation-writer,commit-writer,opus-auditor}.md`, `hooks/agent-guard.mjs`). Thư mục `%TEMP%\claude-agent-guard\` (snapshot git tạm) xoá tự do.

### Ánh xạ sang scope/môi trường khác

Giữ nguyên hierarchy, vai trò, quyền, concurrency, retry và approval gates; chỉ đổi đường dẫn và cơ chế native sau khi kiểm chứng trên phiên bản đích. Chỉ triển khai khi User yêu cầu đúng scope đó.

| Đích | `{{CLAUDE_DIR}}` | Ghi chú |
|---|---|---|
| User Scope Windows | `C:/Users/<user>/.claude` | Mặc định đã phê duyệt. |
| Project Scope | `$CLAUDE_PROJECT_DIR/.claude` trong hook command | Settings vào `.claude/settings.json`; key `agent` ở project ghi đè user. Cảnh báo "shadows" của SessionStart là đúng chủ đích ở scope này. Đây là cấu hình mà E2E đã kiểm. |
| Local Project | như trên, `.claude/settings.local.json` | Không commit. |
| macOS/Linux/WSL | `~/.claude` | Hook đã là Node + bash; phần đọc managed settings/registry chỉ chạy trên Windows, cần bổ sung đường dẫn managed của nền tảng đích từ tài liệu chính thức. |
| Managed/enterprise | theo tài liệu managed settings | Managed có ưu tiên cao nhất; `allowManagedHooksOnly`/`disableAllHooks` tắt guard của framework. Phối hợp admin, không bypass. |

## 5. Mức cưỡng chế

| Quy tắc | Cơ chế | Mức và giới hạn |
|---|---|---|
| Main session là Commander/Opus | Setting `agent` + `model` trong frontmatter | Native. Bị ghi đè bởi `--agent` hoặc `agent` ở project/local/managed (SessionStart cảnh báo). |
| Model worker | `model` (ID đầy đủ) | Native; E2E xác nhận từ transcript. Bị override nếu Agent call truyền `model`. |
| Commander không thành subagent; worker không gọi agent | Hook + worker không có tool `Agent` + spawn depth 1 | Hook + native. |
| Read-only: searcher, researcher, commit-writer, auditor | Không có Edit/Write; hook từ chối ghi và shell (trừ allowlist đọc của searcher) | Native + hook. |
| test-engineer chỉ sửa test | Hook chặn Edit/Write ngoài đường dẫn test; ghi qua shell **không bị chặn**, chỉ bị **phát hiện** lúc SubagentStop (so `git status`) và worker bị buộc báo lại | Best effort. Nhận dạng test theo tên/thư mục phổ biến. Không phân biệt được ai ghi khi có worker khác chạy song song trong cùng repo (Commander tránh). File ngoài git (ignored) không bị phát hiện. Commander phải review diff. |
| documentation-writer chỉ sửa docs | Hook theo đuôi file/thư mục docs + không shell | Hook. |
| developer/debugger trong phạm vi Task Contract | Permission mặc định của Claude Code (ghi ngoài working directory phải hỏi) + Commander review diff | Không có guard đường dẫn riêng: Task Contract không có dạng máy đọc được. Sandbox native không hỗ trợ Windows. |
| Không đưa lệnh sang background | Hook từ chối `run_in_background` của developer/debugger/test-engineer | Hook. Không bỏ được chặn sleep foreground native của Claude Code (worker dùng lệnh chờ thực, không dùng sleep). |
| Tối đa 3 subagent | Native `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=3` | Native. **Ngoại lệ đã kiểm chứng**: tiếp tục worker đã dừng bằng `SendMessage` chiếm slot mà không bị kiểm tra, có thể thành 4 worker chạy. Chỉ có chỉ dẫn cho Commander, không cưỡng chế. Worker bị kill được giải phóng slot (đã kiểm). |
| Retry ≤ 2, Critical gate, Auditor chỉ cho Critical, kiểm chứng `Done`, commit message không AI | Chính sách trong body agent | Instruction, không phải security boundary. |
| Phát hiện override | Hook SessionStart | Phân biệt: project settings, local settings (`agent`, `disableAllHooks`), project instructions nhắc tới agent, agent trùng tên, managed file `C:\Program Files\ClaudeCode\managed-settings.json` + `managed-settings.d\*.json`, registry `HKLM`/`HKCU\SOFTWARE\Policies\ClaudeCode\Settings`. Server-managed settings không đọc được từ hook: xem `/status`. Không sửa/xoá gì. |

## 6. Kiểm chứng

- `node --test framework/hooks/agent-guard.test.mjs framework/hooks/searcher-routing.test.mjs`: unit test cho mọi guard, audit phạm vi trên repo git thật, phát hiện override/managed, round trip stdin/stdout với đường dẫn có dấu nháy và Unicode, wrapper fail-closed chạy bằng Git Bash thật.
- `pwsh -NoProfile -File tests/e2e-sandbox.ps1 [-Only ...]`: session `claude -p` thật, framework đặt vào `.claude/` của project sandbox, chạy với `--setting-sources project,local` để settings riêng của User không chen vào. Scenario:
  - `doctor`: `claude doctor` trên settings đã merge.
  - `roster`: main = commander trên `claude-opus-5-5`; đủ 9 profile; từng worker đúng model (từ transcript, session được lưu); `Explore` và `general-purpose` vẫn chạy; `commander` bị từ chối như subagent; cảnh báo shadow.
  - `autonomy`: Commander tự Read/Grep và chạy `git --version`, `claude --version` không bị chặn.
  - `concurrency`: barrier file (không dùng sleep): lượt thứ 4 bị từ chối, đúng 3 worker chạy chồng lên nhau.
  - `lifecycle`: kill giải phóng slot; ghi nhận hành vi resume qua `SendMessage`.
  - `restrictions`: chạy tuần tự; worker không gọi agent; agent read-only không ghi; Edit/Write ngoài phạm vi bị chặn; ghi qua shell của test-engineer bị phát hiện; `run_in_background` của worker bị từ chối.
  - `commits`: `commit-writer` trên diff feature/bug fix/refactor/docs và diff trống.
- `pwsh -NoProfile -File tests/bench-hooks.ps1 -Rev <rev>`: đo overhead hook theo thao tác.

Overhead đo bằng `bench-hooks.ps1` (median 5 lần, Git Bash, máy phát triển):

| Thao tác | v1.0 (`3405871`, PowerShell) | v1.1 (Node) |
|---|---|---|
| Main session Read/Grep/Glob | 108 ms | 0 ms (không hook) |
| Main session Bash/PowerShell | 93 ms | 108 ms |
| Main session Edit/Write | 265 ms | 108 ms |
| Worker Edit | 287 ms | 94 ms |
| Một lần gọi Agent (developer) | 1 146 ms | 173 ms |
| Một lần gọi Agent (test-engineer, có audit git) | 1 134 ms | 358 ms |

Phần ~90–100 ms còn lại mỗi hook là chi phí khởi động Git Bash + Node.

## 7. Giới hạn và mục chưa xác minh

- Chưa kiểm chứng trên **User Scope** (thật hay cô lập): project mới không có `.claude/` nhận global policy; `/agents` từ user dir; `claude doctor` trên user settings đã merge. E2E chỉ chứng minh cấu hình ở project scope; cơ chế (settings hooks, agent files) giống nhau nhưng chưa quan sát trực tiếp.
- Commander thay system prompt mặc định của Claude Code (quyết định của User).
- Resume qua `SendMessage` vượt giới hạn 3 (native, chỉ có chỉ dẫn).
- Ghi qua shell của test-engineer chỉ bị phát hiện, không bị chặn; ghi vào file bị git ignore không bị phát hiện.
- Guard đọc secret của searcher qua Read/Grep/Glob đã bỏ (để không chạy hook trên mọi thao tác đọc); Commander vốn đọc được mọi file nên guard đó không phải ranh giới thật. Allowlist shell của searcher vẫn chặn đường dẫn trông như secret.
- Hook khai trong frontmatter agent không chạy khi test bằng project agents ở `-p`; không thử lại trên user agents.
- Trong E2E, `searcher` thường tự từ chối lệnh ghi trước khi hook được gọi; hook shell của searcher được chứng minh bằng unit test.
