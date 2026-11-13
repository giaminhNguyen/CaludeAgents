# Global Agent Framework v1.0 — Handoff tích hợp

Tài liệu này đủ để một người hoặc một coding agent tích hợp framework vào bất kỳ scope nào mà không cần đọc lại hội thoại gốc. Đặc tả đầy đủ đã chốt nằm ở [`GLOBAL_AGENT_FRAMEWORK_INPUT.md`](GLOBAL_AGENT_FRAMEWORK_INPUT.md). Nếu hai tài liệu khác nhau, mục **Quyết định đã chốt sau đặc tả** dưới đây là bản mới hơn.

**Trạng thái:** repository chỉ chứa bản framework đã kiểm thử. Bản này **chưa được cài vào scope nào** (theo yêu cầu của User). Muốn cài vào đâu thì làm theo mục **Quy trình tích hợp**.

## 1. Hệ thống đã chốt (giữ nguyên khi chuyển scope)

- **Commander**: main session chạy Opus 5.5 theo profile `commander`. Commander là authority duy nhất: tiếp nhận yêu cầu, lập kế hoạch, giao việc, tổng hợp và quyết định khi nào xong.
- **Worker** chỉ làm việc được giao. Worker không gọi agent, không đổi scope, kiến trúc, model hay policy.

| Agent | Model (ID cố định) | Quyền tool | Giới hạn bổ sung |
|---|---|---|---|
| `commander` (main) | `claude-opus-5-5` | Toàn bộ tool của session | Chỉ được gọi 8 agent dưới đây |
| `searcher` | `claude-haiku-5-5` | Read, Grep, Glob, Bash, PowerShell, codegraph_explore | Shell chỉ chạy lệnh đọc (hook `searcher-routing`) |
| `researcher` | `claude-haiku-5-5` | Read, Grep, Glob, WebFetch, WebSearch | Không có tool ghi, không có shell |
| `developer` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep, Bash, PowerShell | — |
| `debugger` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep, Bash, PowerShell | — |
| `test-engineer` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep, Bash, PowerShell | Edit/Write chỉ vào file test (hook) |
| `documentation-writer` | `claude-sonnet-5-5` | Read, Edit, Write, Glob, Grep | Edit/Write chỉ vào file tài liệu (hook), không có shell |
| `commit-writer` | `claude-haiku-5-5` | Read | Chỉ đọc file staged diff do Commander đưa; không chạy lệnh, không commit |
| `opus-auditor` | `claude-opus-5-5` | Read, Grep, Glob | Chỉ dùng cho Critical, không ghi, không chạy lệnh |

Các quy tắc điều hành:

- Tối đa **3 subagent đang chạy đồng thời**, tính cả Auditor. Task phụ thuộc nhau thì chạy tuần tự.
- Mỗi task được **retry tối đa 2 vòng sau lần đầu**. Hết retry thì báo User.
- Mức tự chủ **Medium**. Phải hỏi User ở các điểm Critical: kiến trúc lớn, migration/dữ liệu, auth/security, production, hành động phá hủy, mở rộng scope, đổi generation model.
- Phân loại chất lượng Low/Medium/High/Critical. Thay đổi Critical phải qua `opus-auditor` trước khi kết thúc.
- Git: không thao tác phá hủy, không push. Không commit credential, backup, log hay cấu hình cá nhân.

Chi tiết từng vai trò nằm trong body của file agent tương ứng ở `framework/agents/`.

## 2. Quyết định đã chốt sau đặc tả

1. **Main session dùng setting `"agent": "commander"`** (User chọn phương án này). Đã kiểm chứng trên Claude Code 2.1.323: khi đặt main agent qua `agent` hoặc `--agent`, system prompt mặc định của Claude Code bị **thay** bằng prompt Agent SDK chung cộng body của `commander.md`. Không có cơ chế nào vừa giữ prompt mặc định vừa dùng agent profile. Vì vậy body của `commander.md` chứa đủ chính sách điều hành, kiểm soát chất lượng và an toàn Git. `CLAUDE.md` và tool descriptions vẫn được nạp như bình thường.
2. **Allowlist agent được cưỡng chế bằng hook, không bằng `tools: Agent(...)`** trong frontmatter của commander. Lý do: nếu khai báo `tools`, main session chỉ còn đúng những tool được liệt kê và mất MCP tools, skills và deferred tools. Commander vì thế giữ toàn bộ tool, còn hook `agent-guard` từ chối mọi `subagent_type` ngoài 7 agent đã đăng ký.
3. **Model ghi bằng ID đầy đủ** (`claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5`) để generation không đổi khi alias được trỏ sang model khác.
4. **Searcher hiện có được giữ nguyên.** Bản trong repo là `searcher.md` gốc của User với ba chỉnh sửa nhỏ: mô tả đổi từ "Agent tra cứu duy nhất" thành "Agent tra cứu codebase" để phân vai với `researcher`; thêm dòng trạng thái `Done`/`Partial`/`Blocked` vào báo cáo; thêm giới hạn không gọi agent khác. Hook `searcher-routing.mjs` và bộ test của nó được copy nguyên văn. Đoạn CLAUDE.md "File lookup goes through `searcher`" cũng được giữ, chỉ bỏ cụm "note above" vì không còn đứng sau khối CodeGraph.
5. **Không cài vào scope nào.** Repository là nguồn duy nhất; việc cài đặt do người tích hợp thực hiện theo mục 4.
6. **Thêm worker `commit-writer`** (Haiku 5.5), nâng roster lên 8 subagent: 7 worker và Auditor. Agent này viết commit message tiếng Anh: subject ngắn ở imperative mood, tối đa 72 ký tự, body chỉ khi cần. Message không nhắc tới AI và không có trailer attribution. Agent không được đổi author/committer và không viết lại lịch sử. Agent chỉ có tool `Read`: Commander lưu output thô của `git diff --cached` ra file tạm rồi đưa đường dẫn, nên `commit-writer` không chạy được bất kỳ lệnh git nào. Diff trống hoặc không đủ thông tin thì agent trả `Blocked: ...`, không đoán. Commander dùng message như được trả về và tự commit. Giới hạn 3 subagent đồng thời giữ nguyên; worker khác không gọi được `commit-writer` (hook chặn mọi Agent call từ worker).

## 3. Nội dung bundle và đích cài đặt

`{{CLAUDE_DIR}}` là placeholder cho thư mục cấu hình của scope đích, viết bằng dấu `/`. Ví dụ: `C:/Users/<user>/.claude` cho User Scope trên Windows.

| File trong repo | Đích | Cách đưa vào |
|---|---|---|
| `framework/agents/*.md` (9 file) | `{{CLAUDE_DIR}}/agents/` | Copy nguyên văn (không có placeholder). Nếu đích đã có `searcher.md`: diff trước, backup rồi mới thay. |
| `framework/hooks/agent-guard.ps1` | `{{CLAUDE_DIR}}/hooks/` | Copy. |
| `framework/hooks/searcher-routing.mjs` (+ `.test.mjs`) | `{{CLAUDE_DIR}}/hooks/` | Copy nếu đích chưa có. Nếu đã có thì so sánh, không ghi đè mù. |
| `framework/settings.json` | Merge vào `{{CLAUDE_DIR}}/settings.json` | **Merge từng key**, không thay file. Xem mục 4. |
| `framework/CLAUDE.md` | Merge vào `{{CLAUDE_DIR}}/CLAUDE.md` | Chèn hoặc thay đúng khối giữa marker `AGENT_FRAMEWORK_SEARCHER_START/END`. Không đụng nội dung khác. |
| `tests/agent-guard.tests.ps1` | — | Unit test cho hook, chạy từ repo. |
| `tests/e2e-sandbox.ps1`, `tests/e2e-logger.ps1` | — | Test E2E bằng session `claude -p` thật trong sandbox tạm. |

### Các key trong `framework/settings.json`

- `agent: "commander"`: main session chạy profile Commander.
- `env.CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH: "1"`: tắt subagent lồng nhau ở mức runtime. Đây là lớp bảo vệ thứ hai, bên cạnh việc worker không có tool `Agent`.
- `hooks.SessionStart`: `agent-guard` cảnh báo khi project/local config override framework.
- `hooks.PreToolUse` `^Agent$`: `agent-guard` kiểm allowlist, chặn worker gọi agent, giới hạn 3 subagent. Hook **fail-closed**: lỗi hoặc thiếu PowerShell thì chặn (`|| exit 2`).
- `hooks.PreToolUse` `^(Edit|Write|NotebookEdit)$`: `agent-guard` giới hạn đường dẫn ghi của `test-engineer` và `documentation-writer`. Edit của main session và các worker khác đi qua không bị đổi gì. Nếu hook lỗi khi đang xử lý input của hai worker bị giới hạn này thì chặn; lỗi ở các trường hợp còn lại thì cho qua. Guard nằm ở settings chứ không ở frontmatter của agent, vì hook khai trong frontmatter của agent không chạy trong test E2E.
- `hooks.SubagentStart` / `SubagentStop` / `PostToolUseFailure ^Agent$`: `agent-guard` đếm slot đang chạy.
- `hooks.PreToolUse` searcher-routing và `hooks.PostToolUse ^Agent$`: cấu hình có sẵn của Searcher. Bỏ qua nếu đích đã có entry giống hệt.

Merge mảng hooks theo kiểu **thêm entry**, không thay mảng hiện có. Giữ nguyên mọi hook khác (statusline, orca, codegraph...).

## 4. Quy trình tích hợp (mặc định: User Scope, Windows native)

1. **Kiểm tra read-only**:
   - Chạy `claude --version` và `claude --help`, xác nhận có `--agent` và setting `agent`.
   - Kiểm tra PowerShell (`powershell.exe` có sẵn trên Windows), Node (cần cho `searcher-routing.mjs`) và Git Bash (Claude Code trên Windows chạy hook command bằng Git Bash).
   - Xác định thư mục cấu hình thực tế: `%USERPROFILE%\.claude`, hoặc `CLAUDE_CONFIG_DIR` nếu biến này được đặt.
   - Kiểm tra override: `<project>/.claude/settings*.json` có key `agent`; `<project>/.claude/agents/` có tên trùng với 9 agent của framework; managed settings của tổ chức.
2. **Backup** các file sẽ đụng (`settings.json`, `CLAUDE.md`, `agents/`, `hooks/`) ra thư mục ngoài repository, có timestamp. Không commit backup.
3. **Copy và render**: copy agents và hooks. `{{CLAUDE_DIR}}` chỉ có trong `framework/settings.json`; thay bằng đường dẫn thật dùng dấu `/`.
4. **Merge** `settings.json` và `CLAUDE.md` như mục 3. Sau khi ghi, parse lại JSON để chắc file hợp lệ. Ở chế độ `-p`, settings file sai sẽ bị **bỏ qua im lặng**.
5. **Kiểm chứng** theo mục 6.
6. **Rollback**: chép lại các file đã backup vào đúng chỗ, xóa các file framework mới thêm (`agents/{commander,researcher,developer,debugger,test-engineer,documentation-writer,commit-writer,opus-auditor}.md`, `hooks/agent-guard.ps1`). Thư mục trạng thái `%TEMP%\claude-agent-guard\` có thể xóa tự do.

### Ánh xạ sang scope hoặc môi trường khác

Giữ nguyên hierarchy, vai trò, quyền, concurrency, retry và approval gates. Chỉ đổi đường dẫn và cơ chế native, sau khi đã kiểm chứng trên phiên bản đích. Chỉ triển khai khi User yêu cầu đúng scope đó.

| Đích | `{{CLAUDE_DIR}}` | Ghi chú |
|---|---|---|
| User Scope Windows | `C:/Users/<user>/.claude` | Mặc định đã phê duyệt. |
| Project Scope (commit vào repo) | Dùng `$CLAUDE_PROJECT_DIR/.claude` trong hook command | Settings vào `.claude/settings.json`. Lưu ý: key `agent` ở project ghi đè user. Hook SessionStart sẽ báo các agent trong project là "shadows"; ở scope này cảnh báo đó là đúng chủ đích, có thể bỏ qua. |
| Local Project | như trên, settings vào `.claude/settings.local.json` | Không commit. |
| macOS/Linux/WSL | `~/.claude` | Thay `powershell -NoProfile -ExecutionPolicy Bypass -File` bằng `pwsh -NoProfile -File` (cần PowerShell 7) hoặc port `agent-guard` sang ngôn ngữ có sẵn. Thư mục trạng thái tự theo `GetTempPath()`. |
| Managed/enterprise | theo tài liệu managed settings | Managed settings có ưu tiên cao nhất và có thể khóa hooks hoặc agents. Phải phối hợp admin. |

## 5. Mức cưỡng chế của từng quy tắc

| Quy tắc | Cơ chế | Mức |
|---|---|---|
| Main session là Commander/Opus | Setting `agent` + `model` trong frontmatter | Native. Bị override bởi `--agent` hoặc key `agent` ở project/local/managed (`agent-guard` cảnh báo trường hợp project/local). |
| Model của worker | `model` (ID đầy đủ) trong frontmatter | Native. Bị override nếu Agent call truyền `model`, hoặc nếu `CLAUDE_CODE_SUBAGENT_MODEL` chỉ áp lên agent không khai model. `searcher-routing` còn kiểm model của searcher từ transcript. |
| Chỉ gọi 8 agent | Hook `agent-guard` (PreToolUse Agent, fail-closed) | Hook. |
| Worker không gọi agent | Không có `Agent` trong `tools` + `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1` + hook | Native + hook. |
| Read-only (searcher, researcher, commit-writer, auditor) | Không có tool Edit/Write. Searcher có shell nhưng chỉ lệnh đọc (allowlist `searcher-routing`). Researcher, commit-writer và Auditor không có shell. | Native + hook. |
| commit-writer không commit, không đổi identity hay lịch sử | Chỉ có tool `Read` | Native. |
| Commit message không có AI attribution, đúng format | Body `commit-writer.md` + quy tắc Git trong `commander.md` | Instruction; E2E kiểm trên 4 loại diff. Commander commit bằng message trả về. |
| test-engineer chỉ sửa test | Hook settings-level kiểm Edit/Write/NotebookEdit theo đường dẫn | **Best effort**: nhận dạng theo tên/thư mục test phổ biến. Không chặn ghi qua Bash/PowerShell. Commander phải review diff. |
| documentation-writer chỉ sửa docs | Hook settings-level + không có shell | Hook theo đuôi file/thư mục docs. |
| developer/debugger trong repository | Permission mặc định của Claude Code (ghi ngoài working directory phải hỏi) | Native, phụ thuộc permission mode của session. |
| Tối đa 3 subagent | Hook `agent-guard` đếm slot theo session (file lock) | Hook. Agent được tiếp tục qua `SendMessage` không đi qua PreToolUse nên được đếm nhưng không bị chặn. Subagent bị kill mà không có SubagentStop giữ slot tối đa 6 giờ. |
| Retry ≤ 2, Critical gate, Auditor chỉ cho Critical, Task Contract, báo cáo | Chính sách trong body `commander.md` và worker | Instruction, không phải security boundary. |
| Cảnh báo override | Hook SessionStart | Phát hiện key `agent` và agent trùng tên ở project/local. Không kiểm managed settings. Không sửa hay xóa gì. |

## 6. Kiểm chứng

- `pwsh -NoProfile -File tests/agent-guard.tests.ps1 -Shell powershell` và `-Shell pwsh`: 50 case unit cho hook, gồm allowlist, chặn worker, giới hạn 3 kể cả burst song song, đường dẫn test/docs, cảnh báo override, fail-closed và fail-open.
- `node --test framework/hooks/searcher-routing.test.mjs`: test có sẵn của Searcher.
- `pwsh -NoProfile -File tests/e2e-sandbox.ps1`: session `claude -p` thật trong sandbox tạm, không ghi vào `~/.claude`, tốn API credit. Kiểm:
  - Main session là `commander` trên `claude-opus-5-5`.
  - 8 agent chạy đúng model.
  - `commit-writer` viết message cho staged diff thật thuộc 4 loại (feature, bug fix, refactor, docs), kiểm subject ≤ 72 ký tự, imperative, không chung chung, đúng nội dung, không nhắc AI. Diff trống thì phải trả `Blocked`. Không phát sinh commit nào.
  - `general-purpose` bị từ chối.
  - Agent thứ 4 chạy song song bị từ chối.
  - Worker không gọi được agent; auditor và researcher không ghi được file.
  - test-engineer và documentation-writer bị chặn ngoài phạm vi.
  - Cảnh báo override xuất hiện.
- Sau khi cài thật vào scope đích, cần kiểm thêm:
  - Chạy `claude doctor`.
  - Mở session mới ở một project không có `.claude/` và hỏi Commander danh sách agent.
  - Xác nhận `/agents` liệt kê đủ 9 file.

## 7. Giới hạn đã biết

- Phương án `agent: commander` làm mất system prompt mặc định của Claude Code: hướng dẫn coding, tone, git safety mặc định... Body của commander bù phần cốt lõi nhưng không tương đương 1:1.
- `commander.md` nằm trong thư mục agents nên cũng xuất hiện trong danh sách subagent. Hook chặn việc gọi nó như subagent.
- Agent built-in (`Explore`, `Plan`, `general-purpose`...) và agent của plugin bị hook từ chối. `searcher-routing` vẫn đổi `Explore` thành `searcher`, nhưng `agent-guard` đánh giá input gốc nên lệnh gọi `Explore` bị từ chối và Commander phải gọi lại bằng `searcher`.
- Mỗi lần gọi Agent tốn thêm khoảng 0,3–1 giây cho PowerShell khởi động (3 hook: PreToolUse, SubagentStart, SubagentStop). Mỗi lần Edit/Write, kể cả của main session, cũng tốn thêm một lần khởi động PowerShell, vì hook phải đọc input mới biết agent nào đang ghi.
- Hook khai trong frontmatter của agent không chạy khi test bằng project agents ở chế độ `-p`, có thể do workspace trust. Chưa thử trên user agents. Framework vì thế không dùng hook trong frontmatter.
- Chưa kiểm chứng trên scope thật: một project mới nhận global policy, `claude doctor` sau khi merge, managed settings. Lý do: User yêu cầu không cài vào scope nào.
