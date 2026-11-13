# Global Agent Framework v1.0 — Implementation Input & Handoff

> Tài liệu nguồn cho Coding Agent. Đây là đặc tả đã thống nhất để triển
> khai Global Agent Framework; không phải tài liệu tham khảo chung. Nếu
> chi tiết kỹ thuật trong tài liệu không khớp với phiên bản Claude Code
> đang cài, hãy ưu tiên hành vi mong muốn ở đây và cơ chế chính thức
> được phiên bản đó hỗ trợ; không bịa setting, hook, tool hay model ID.

## Mục tiêu và phạm vi đã chốt

Xây dựng một Global Agent Framework cho **Claude Code CLI trên
Windows**, dùng **Anthropic trực tiếp**, áp dụng ở **User Scope** để mọi
project local trên cùng máy dùng chung một hệ thống agent.

- Đích cấu hình global: `%USERPROFILE%\.claude` (xác minh đường dẫn thực
  tế mà Claude Code đang dùng trước khi ghi).
- Repository hiện tại là nơi lưu trữ phiên bản hóa các thành phần
  framework và tài liệu handoff. Agent phải khảo sát repository để chọn
  vị trí, cách tổ chức và quy ước phù hợp; không giả định cấu trúc repo.
- Cài đặt mặc định vào User Scope. Không tự chuyển sang Project Scope,
  Local Project Scope, WSL, macOS, cloud hay managed/enterprise scope.
- Giữ cấu hình portable, không đưa đường dẫn máy cá nhân, credential,
  API key, session data, log chứa nội dung nhạy cảm hoặc backup vào Git.
- Không hỏi hoặc thay đổi phương thức đăng nhập Claude Code.

## Mô hình điều hành

**Opus là Commander; Sonnet và Haiku là worker.** Mọi yêu cầu trong
project được main Claude Code session tiếp nhận và điều phối bởi Opus.
Worker chỉ thực hiện nhiệm vụ được giao; không có quyền tự đổi mục tiêu,
mở rộng scope, quyết định kiến trúc hoặc giao việc cho worker khác.

### Commander

- Main session phải dùng Opus và khởi động theo Commander profile mặc
  định ở User Scope, bằng cơ chế chính thức được phiên bản Claude Code
  đang cài hỗ trợ.
- Commander tiếp nhận yêu cầu, hiểu ngữ cảnh, đánh giá rủi ro, lập kế
  hoạch, chọn worker, giao việc, tổng hợp kết quả và quyết định hoàn
  thành.
- Commander có quyền tự quyết các lựa chọn kỹ thuật thông thường trong
  phạm vi yêu cầu đã giao.
- Commander phải hỏi User trước các quyết định Critical được định nghĩa
  bên dưới; không xin duyệt từng bước hoặc từng thao tác thông thường.
- Chỉ Commander được gọi các agent đã đăng ký. Allowlist gồm sáu worker
  và Opus Auditor; không cho phép gọi agent tùy ý.
- Commander là nơi duy nhất nhận báo cáo worker và điều phối vòng tiếp
  theo.

Không tạo một Commander subagent để main session phải gọi lại chính nó.
Nếu phiên bản Claude Code hỗ trợ custom agent profile cho main session,
dùng profile `commander` làm main agent mặc định và giữ system prompt
mặc định của Claude Code; đặt chính sách điều hành trong global
instructions/rules. Nếu cơ chế này không được phiên bản đang cài hỗ trợ,
không âm thầm thay bằng hướng dẫn không cưỡng chế rồi tuyên bố đã đạt
yêu cầu: xác minh lựa chọn native gần nhất và báo rõ giới hạn trước khi
áp dụng.

### Agent roster

| Agent                  | Model mục tiêu | Nhiệm vụ và giới hạn                                                                                                                 |
|------------------------|----------------|--------------------------------------------------------------------------------------------------------------------------------------|
| `searcher`             | Haiku 5.5      | Khám phá codebase; tìm file, symbol, dependency, luồng xử lý và vị trí liên quan. Read-only.                                         |
| `researcher`           | Haiku 5.5      | Tra cứu documentation, API, framework và nguồn kỹ thuật; nêu nguồn/bằng chứng và điểm chưa xác minh. Read-only.                      |
| `developer`            | Sonnet 5.5     | Triển khai feature, sửa code và refactor theo Task Contract đã được Commander giao.                                                  |
| `debugger`             | Sonnet 5.5     | Phân tích root cause, đề xuất và thực hiện sửa lỗi trong phạm vi được giao.                                                          |
| `test-engineer`        | Sonnet 5.5     | Thiết kế/chạy kiểm thử liên quan; chỉ sửa test và test support, không tự sửa product code.                                           |
| `documentation-writer` | Sonnet 5.5     | Viết/cập nhật README, API docs, architecture docs, setup/deployment docs và changelog dựa trên trạng thái thực tế. Chỉ sửa tài liệu. |
| `opus-auditor`         | Opus 5.5       | Audit độc lập cho thay đổi Critical. Read-only, không sửa file, không giao việc, không quyết định thay Commander.                    |

Dùng model alias hoặc model ID chính thức mà Claude Code/Anthropic hiện
hỗ trợ, nhưng phải xác minh model được resolve thực tế. Mục tiêu là đúng
các generation 5.5 nêu trên. Không tự ý đổi generation hoặc âm thầm
fallback sang model khác; nếu model mục tiêu không khả dụng hoặc alias
resolve sang generation khác, báo rõ và hỏi User trước khi thay đổi
quyết định model. Không ghi model ID suy đoán.

### Opus Auditor

- Chỉ gọi khi thay đổi được phân loại Critical.
- Là subagent độc lập, dùng Opus, quyền read-only và không có tool gọi
  agent.
- Đánh giá trực tiếp yêu cầu, acceptance criteria, diff thực tế, kết quả
  test và bằng chứng cần thiết.
- Không chỉ nhận kết luận hoặc bản tự đánh giá của Commander làm dữ kiện
  duy nhất.
- Báo cáo findings theo mức độ, thiếu sót kiểm thử, rủi ro và khuyến
  nghị. Commander giữ quyền quyết định cuối cùng trong phạm vi User đã
  duyệt.
- Auditor chiếm một slot trong giới hạn concurrency chung.

## Điều phối và thực thi

- Tối đa **3 subagent đang hoạt động đồng thời**, tính cả Auditor. Chỉ
  chạy song song khi các task độc lập và không tranh chấp file/tài
  nguyên; task phụ thuộc phải chạy tuần tự.
- Worker không được gọi `Agent` hoặc tự giao việc cho nhau. Mọi yêu cầu
  phối hợp, phát hiện ngoài scope và đề xuất thay đổi phải gửi về
  Commander.
- Không gọi đủ mọi agent cho mọi task. Commander chọn đúng worker cần
  thiết; task nhỏ có thể xử lý trực tiếp nếu phù hợp.
- Task Contract chỉ cần nêu mục tiêu, phạm vi, ràng buộc, acceptance
  criteria, quyền thao tác và đầu ra cần báo cáo. Không tạo thủ tục hoặc
  template dài nếu không giúp thực thi.
- Worker báo cáo ngắn gọn: trạng thái `Done`/`Partial`/`Blocked`, kết
  quả, file đã thay đổi, bằng chứng, test đã chạy, rủi ro và câu hỏi cần
  Commander quyết định.
- Commander quản lý trạng thái task trong phiên làm việc; không tạo hệ
  thống tracking/logging riêng nếu repository hoặc nhu cầu thực tế không
  đòi hỏi.
- Khi worker thất bại hoặc kết quả không đạt: Commander phân tích nguyên
  nhân, có thể đổi worker hoặc phương án. Cho phép tối đa **2 vòng retry
  sau lần thực hiện đầu tiên**. Không lặp lại cùng cách làm nếu không có
  thông tin hoặc giả thuyết mới. Hết retry thì báo User với blocker và
  lựa chọn xử lý.
- Chỉ kết thúc khi yêu cầu được xử lý, kiểm chứng phù hợp, tài liệu liên
  quan được cập nhật và thay đổi hợp lệ đã commit; hoặc khi có blocker
  không thể giải quyết an toàn.

## Quyền tự chủ và điểm cần hỏi User

Mức tự chủ của Commander là **Medium**: tự quyết định kỹ thuật thông
thường, tự phân công và điều chỉnh cách thực hiện trong scope; chỉ hỏi
User khi cần quyết định quan trọng hoặc không thể tiếp tục an toàn.

Phải dừng và hỏi User trước khi: - Thay đổi lớn về kiến trúc hoặc công
nghệ nền tảng. - Thay đổi schema/migration có nguy cơ ảnh hưởng hoặc mất
dữ liệu. - Thay đổi authentication, authorization, security policy hoặc
xử lý dữ liệu nhạy cảm. - Thực hiện thao tác production/deployment có
tác động bên ngoài. - Xóa, ghi đè hoặc thực hiện hành động không thể đảo
ngược. - Mở rộng mục tiêu/scope hoặc thay đổi acceptance criteria. -
Model mục tiêu đã chốt không khả dụng và cần đổi generation.

Không hỏi User để xin duyệt các quyết định triển khai thông thường, lựa
chọn file, cách tổ chức code, thứ tự task, test phù hợp hoặc retry trong
giới hạn đã thống nhất.

## Phân loại chất lượng và kiểm duyệt

- **Low:** thay đổi nhỏ, phạm vi hẹp. Commander kiểm tra kết quả và
  acceptance criteria.
- **Medium:** thay đổi chức năng thông thường. Commander kiểm tra logic,
  test và phạm vi ảnh hưởng.
- **High:** refactor hoặc thay đổi ảnh hưởng nhiều module. Commander
  review chuyên sâu, yêu cầu bằng chứng và regression test phù hợp.
- **Critical:** security/authentication/authorization, database
  migration, payment/financial logic, breaking API, thay đổi kiến trúc
  lớn, production/infrastructure hoặc hành động phá hủy/khó đảo ngược.
  Hỏi User khi thuộc điểm phê duyệt nêu trên và gọi Opus Auditor trước
  khi kết thúc.

Auditor đưa ra khuyến nghị độc lập; Commander xử lý findings, yêu cầu
worker sửa và kiểm tra lại. Không coi việc Auditor không tìm thấy lỗi là
bảo đảm tuyệt đối.

## Quyền và giới hạn worker

Áp dụng least privilege bằng cơ chế permission/tool allowlist/denylist
và hooks chính thức nếu cần:

- `searcher`, `researcher`: read-only; không Write/Edit, không chạy lệnh
  có tác dụng phụ, không gọi agent.
- `developer`, `debugger`: được Read/Edit/Write trong repository và đúng
  Task Contract; chỉ dùng shell/lệnh cần thiết cho nhiệm vụ.
- `test-engineer`: được đọc code và chỉnh sửa test/test support; được
  chạy test liên quan; không tự sửa product code.
- `documentation-writer`: được đọc code và chỉnh sửa tài liệu; không tự
  thay đổi implementation.
- `opus-auditor`: read-only; không Write/Edit, không chạy lệnh làm thay
  đổi trạng thái, không gọi agent.
- Tất cả worker: không có tool `Agent`; không được thay đổi scope, kiến
  trúc, model, permission hoặc global policy.
- Commander: chỉ được gọi đúng bảy agent đã đăng ký.

Giới hạn đường dẫn phải được enforce bằng cơ chế Claude Code thực sự hỗ
trợ (permission rules/hooks) khi có thể; instruction trong prompt không
được coi là security boundary. Kiểm tra schema hook/input của phiên bản
cài đặt trước khi viết hook. Không tạo regex guard mong manh rồi tuyên
bố bảo vệ tuyệt đối. Nếu không thể cưỡng chế chính xác phạm vi file bằng
cơ chế khả dụng, dùng giới hạn công cụ an toàn nhất và ghi rõ giới hạn.

Không cấp quyền bypass permissions hoặc quyền rộng không cần thiết.
Không tự động phê duyệt lệnh phá hủy, truy cập secret, thay đổi
production hay thao tác ngoài project.

## Tích hợp Global trên Windows và khả năng chuyển scope

- Xác minh thư mục cấu hình thực tế của Claude Code; đích User Scope dự
  kiến là `%USERPROFILE%\.claude`.
- Dùng PowerShell cho script/hook trên Windows native. Không giả định
  WSL đã cài. Có thể dùng Git Bash nếu môi trường thực tế có và cần
  thiết.
- Tạo/cập nhật global instructions, rules, agent profiles, settings và
  hooks tại đúng vị trí chính thức mà phiên bản Claude Code hỗ trợ.
- Cấu hình phải áp dụng cho mọi project local của user mà không cần copy
  agent vào từng project.
- Không tạo project-level agent hoặc project settings để thay thế Global
  User Scope.
- Repository lưu source/template/installer portable; triển khai vào User
  Scope bằng cơ chế an toàn, có thể lặp lại. Không đưa machine-specific
  settings, token, credential, session data, log nhạy cảm hoặc backup
  vào Git.
- Không ghi đè toàn bộ `settings.json` hay `CLAUDE.md` hiện có. Đọc và
  merge đúng các key/đoạn cần thiết; giữ nguyên mọi cấu hình và hướng
  dẫn không thuộc framework.
- Kiểm tra project-level/local/managed configuration có thể override
  hoặc xung đột; cảnh báo và không tự xóa policy do project hoặc tổ chức
  quản lý.
- Với yêu cầu tích hợp vào scope/môi trường khác trong tương lai, dùng
  tài liệu này làm handoff: giữ nguyên hierarchy, agent
  responsibilities, quyền, concurrency, retry và approval gates; chỉ ánh
  xạ sang đường dẫn/cơ chế native của scope đích sau khi kiểm chứng.
  Không tự triển khai sang scope khác nếu yêu cầu hiện tại chưa cho
  phép.

## Bảo toàn Searcher và cấu hình đang có

Đã có một Searcher ở User Scope, hiện dùng Haiku 5.5.

- Kiểm tra agent file, model, tools, permissions và các rule liên quan
  trước khi thay đổi.
- Giữ lại năng lực/cấu hình hữu ích và đảm bảo Searcher mới tương thích
  với đặc tả ở trên.
- Không ghi đè hoặc xóa Searcher hiện có một cách mù quáng. Nếu cần
  chỉnh sửa, backup trước và merge có chủ đích.
- Nếu Searcher hiện tại có hành vi hoặc quyền không tương thích mà không
  thể dung hòa an toàn, giữ nguyên bản gốc trong backup và báo rõ khác
  biệt cần User quyết định.
- Merge `settings.json`, `CLAUDE.md`, rules và hooks hiện có; không xóa
  cấu hình không liên quan.

## Git và an toàn thay đổi

- Trước khi sửa, kiểm tra repository, branch, `git status`, diff và các
  thay đổi chưa commit.
- Bảo vệ mọi thay đổi có sẵn của User. Không stage/commit thay đổi không
  thuộc nhiệm vụ.
- Tự chọn branch hoặc worktree khi thực sự cần và phù hợp với trạng thái
  repo; không tạo worktree chỉ để hình thức.
- Không chạy `git reset --hard`, `git clean -fd`, force checkout, force
  rebase, xóa thay đổi có sẵn hoặc thao tác Git phá hủy tương đương.
- Không push, không force-push.
- Commit hợp lý các thay đổi framework hợp lệ do nhiệm vụ tạo ra; tuân
  theo convention của repository. Không commit credential, backup, log,
  cache, generated state hoặc cấu hình cá nhân.
- Nếu thay đổi sẵn có làm cho việc tách phạm vi/commit an toàn không thể
  thực hiện, dừng ở blocker cụ thể và hỏi User.

## Kiểm chứng bắt buộc

Trước khi cài đặt, kiểm tra read-only: - Phiên bản Claude Code CLI và
các tính năng/setting/agent/hook thực sự được hỗ trợ. -
Windows/PowerShell và Git khả dụng. - Cấu hình User Scope hiện có, agent
Searcher hiện tại, project/local/managed overrides có liên quan. - Model
alias/model ID mục tiêu có khả dụng và resolve đúng generation đã chốt.

Sau khi triển khai, kiểm tra: - Main session khởi động bằng
Commander/Opus theo cơ chế global đã cấu hình. - Một project mới không
có cấu hình riêng vẫn nhận global policy và agents. - Bảy subagents được
nhận diện; model routing đúng thực tế. - Commander chỉ gọi được agent
trong allowlist; worker không gọi agent. - Searcher/Researcher/Auditor
read-only; quyền ghi của các worker đúng phạm vi. - Concurrency không
vượt 3; task độc lập có thể chạy song song; task phụ thuộc chạy tuần
tự. - Retry tối đa 2 vòng sau lần đầu; escalation và Critical approval
hoạt động. - Auditor chỉ được gọi cho Critical và không thể sửa file. -
Project override được phát hiện/cảnh báo, không bị ghi đè. - Searcher và
các cấu hình có sẵn được bảo toàn. - Backup/rollback hoạt động hoặc có
quy trình khôi phục đã kiểm chứng. - JSON/frontmatter/hooks hợp lệ; chạy
`claude doctor` và các kiểm tra CLI phù hợp với phiên bản cài đặt.

Chạy test đúng phạm vi framework và các ảnh hưởng liên quan. Không sửa
hoặc test lan sang phần project không liên quan. Không tuyên bố test
pass nếu chưa chạy hoặc không thể quan sát kết quả; ghi rõ mục nào chưa
xác minh.

## Cách thực thi và bàn giao

Thực hiện end-to-end, không dừng ở phân tích hay kế hoạch:

1.  Khảo sát repository và môi trường Windows/Claude Code hiện tại.
2.  Xác định cấu trúc triển khai phù hợp với repository; bảo toàn thay
    đổi có sẵn.
3.  Backup cấu hình global hiện có.
4.  Tạo source/config/scripts cần thiết trong repository theo convention
    thực tế.
5.  Cài/merge vào User Scope đã chốt bằng thao tác an toàn, có thể
    rollback.
6.  Chạy validation, sửa lỗi trong phạm vi nhiệm vụ và chạy lại kiểm tra
    liên quan.
7.  Commit các thay đổi hợp lệ, không push.
8.  Bàn giao ngắn gọn: files/commits, User Scope đã cài, agent/model
    thực tế, kiểm thử đã chạy và kết quả, backup/rollback, giới hạn hoặc
    mục chưa xác minh.

Chỉ hỏi User khi gặp blocker thực sự cần quyết định hoặc không thể giải
quyết an toàn theo các quy tắc trên. Nếu có khác biệt giữa ý định trong
tài liệu và khả năng thực tế của phiên bản Claude Code, không giả vờ đã
triển khai thành công: mô tả chính xác giới hạn và lựa chọn cần User
quyết định.

## Handoff nhanh cho lần tích hợp khác

Đây là **Global Agent Framework**, không phải bộ agent dành riêng cho
một ứng dụng. Mặc định đã được phê duyệt là Windows + Claude Code CLI +
Anthropic + User Scope (`%USERPROFILE%\.claude`), áp dụng cho mọi
project local. Hệ thống gồm main-session Opus Commander; Haiku
Searcher/Researcher; Sonnet Developer/Debugger/Test
Engineer/Documentation Writer; và Opus Auditor chỉ dùng cho Critical.
Commander là authority duy nhất; worker không gọi nhau; tối đa 3
subagents đồng thời; retry tối đa 2 vòng sau lần đầu; Medium autonomy;
hỏi User ở Critical gates; kiểm tra chất lượng theo rủi ro; giữ nguyên
Searcher/config hiện có; backup, merge, validate, rollback; Git commit
thay đổi hợp lệ và tuyệt đối không push. Khi đổi repository hoặc scope,
người tích hợp phải giữ nguyên các quyết định này, tự ánh xạ cấu
trúc/path/cơ chế theo môi trường thực tế và không triển khai sang scope
khác nếu chưa được yêu cầu.
