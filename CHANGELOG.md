# Thay đổi

Mọi thay đổi người dùng thấy được đều ghi ở đây. Định dạng theo [Keep a Changelog](https://keepachangelog.com/vi/1.1.0/), số phiên bản theo [SemVer](https://semver.org/lang/vi/).

Khi phát hành, đổi "Chưa phát hành" thành `[phiên bản] - ngày`, thêm một mục "Chưa phát hành" trống ở trên và sửa link cuối tệp; `scripts/release.sh` lấy mục của phiên bản làm ghi chú phát hành.

## [Chưa phát hành]

## [0.1.1] - 2026-12-26

### Thêm
- Hồ sơ ứng dụng cho Raycast, T3 Code, Codex, Orca, Antigravity, Windsurf, Dia, Aside, Zen, Comet, ChatGPT Atlas, Orion, DuckDuckGo, Helium, Opera GX, Chromium và các bản thử của Safari, Chrome, Edge, Brave, Firefox.
- Máy ảo và máy từ xa (Parallels, VMware Fusion, UTM, VirtualBox, BlueStacks, Windows App, TeamViewer, AnyDesk, RustDesk, Remote Desktop, Chia sẻ màn hình, Phản chiếu iPhone) tự dùng Chữ gạch chân thay cho Gõ đè.
- Mr TV báo khi phím đổi Việt ⇄ Anh trùng phím tắt đang bật của macOS (như ⌥⌘Space "Chọn nguồn tiếp theo"), trong menu và Cài đặt › Phím, và không cho đặt phím trùng.

### Sửa
- Tự cập nhật chạy từ bản này. Bản 0.1.0 không tự cài được bản mới: Mr TV báo có bản mới và mở trang tải, bạn tải về rồi cài đè lên.
- Gõ nhanh ở Electron, trình duyệt, IDE và các ứng dụng gõ đè không còn đảo chữ (*tiê ếng*), sót phím xoá (*khoó*), mất chữ (*nhất l*) hay sót dấu (*laf*): tách event tap sang tầng HID, gom gói UTF-16 và cân nhịp theo ứng dụng.
- Zalo không còn "tự điền" chữ của tin vừa gửi vào đầu tin sau.
- Zalo, Slack, Notion và các ứng dụng Electron: chữ đầu tiên trong ô trống không còn bị trộn với dòng gợi ý "Nhập @, tin nhắn tới…" (`sao` từng ra *ấno*, `nhes` ra nguyên *nhes*), và chữ ở đầu dòng không còn dính vào từ cuối của dòng trên.
- Zalo, Chrome và các ứng dụng Electron: vừa bấm chuột hay bấm phím mũi tên rồi gõ ngay thì ra từ mới, không gõ lẫn vào chữ cũ. Sửa dấu từ đã có ở đó: đặt con trỏ sau từ, chờ khoảng hai giây rồi gõ dấu.
- Raycast và các bảng nổi khác dùng đúng cách gõ và chế độ Việt/Anh của mình, đóng bảng nổi là trả ngay về ứng dụng đang đứng trước.
- Đổi sang tiếng Anh ở một ứng dụng không còn kéo theo các ứng dụng khác: ứng dụng chưa đổi bao giờ luôn là tiếng Việt.
- Terminal trên trang web nhận đủ chữ có dấu. Safari chuyển sang Gõ đè như các trình duyệt khác, nên gõ được ở đó và ở ô soạn tự vẽ chữ (kiểu Google Docs).
- Trình duyệt: chỉ áp dụng xử lý gợi ý tự điền ở thanh địa chỉ và Excel, không còn chèn ký tự ẩn hay mất từ khi xoá lùi trong trang web.
- Phím toàn cục (`fn`, `⌥⌥`) chạy trên luồng riêng, dừng kiểm tra quyền nền khi đóng cửa sổ Cài đặt/Bắt đầu, và tự bật lại event tap nếu macOS tắt âm thầm.
- Telex: `uw` + `o` tự chuyển thành *ươ* (`dduwocj` → *được*, `nguwoif` → *người*), hỗ trợ gõ lặp để bỏ dấu mũ/móc gõ sau (`toioo` → *toio*, `vietee` → *viete*, `duongww` → *duongw*), và tôn trọng cài đặt tắt tự giữ từ tiếng Anh.
- Ứng dụng khác đang bật chế độ nhập bảo mật (như trình quản lý mật khẩu), hay quyền Trợ năng vừa bị tắt: các ứng dụng gõ đè tạm chuyển sang Chữ gạch chân, không còn mất dấu.
- Gõ chuẩn ở ô tự điền: phần gợi ý đang bôi đen không còn làm mất từ đang gõ dở.
- ⌥⌥ ngay sau khi bôi đen ở Chrome, Zalo, VS Code lấy đúng đoạn vừa bôi đen. Không bôi đen gì thì không còn lấy nhầm cả dòng ở VS Code. Thay chữ ở ứng dụng phản hồi chậm không còn chèn hai lần; vùng bôi đen đã đổi thì kết quả nằm trong clipboard, không đè lên chữ khác.
- Xoá lùi về một từ rồi gõ thêm chữ làm nó không còn là tiếng Việt: từ đó giữ nguyên, không bị đổi thành phím gốc (*bạn* thêm `2` ra *bạn2*, không ra *banj2*).
- Chrome, Zalo và các ứng dụng gõ đè chỉ gõ tiếng Việt khi đang dùng bộ gõ Mr TV, như ứng dụng của Apple. Hết cảnh ứng dụng này có dấu, ứng dụng kia không, và hết gõ hai lần khi lỡ chọn Telex của Apple.

## [0.1.0] - 2026-10-28

Bản đầu tiên.

### Thêm
- Lõi gõ viết bằng Rust: Telex, VNI, Telex đơn giản; đặt dấu tự do; đặt dấu kiểu mới (hoà) hoặc cũ (hòa). Gõ đúng mọi âm tiết tiếng Việt (hơn 17 000 âm tiết, mỗi âm tiết thử 6 cách gõ).
- Dấu mũ, dấu móc gõ sau cũng được: `vietej` → *việt*, `truongw` → *trương*, `muaw` → *mưa*; `uow` ra *ươ* ngay.
- Giữ nguyên từ tiếng Anh khi bấm dấu cách (`progress`, `class`, `pass`, `keep`), nhờ luật âm tiết và từ điển SCOWL có sẵn trong lõi; bấm `esc` để trả lại đúng phím vừa gõ.
- Bộ gõ chuẩn của macOS: gõ không gạch chân ở ứng dụng của Apple, chữ đang soạn ở ứng dụng khác.
- Gõ đè cho Chrome, VS Code, Slack, Zalo, Terminal, JetBrains, Claude, Sublime Text…, chọn riêng cho từng ứng dụng.
- Nhớ Việt/Anh theo từng ứng dụng; bấm `fn` để đổi.
- Gõ tắt theo chữ hoa/thường.
- Sửa dấu từ đã gõ: đặt con trỏ ngay sau từ (bấm chuột, phím mũi tên hay xoá lùi về) rồi gõ dấu, *Viêt* thêm `j` thành *Việt*.
- Bảng lệnh (⌥⌥) chạy việc trên chữ đang bôi đen và thay thẳng vào đó: chuyển ngược, sửa chữ lỗi font (TCVN3, VIQR), sửa dấu bị tách, số thành chữ, bỏ dấu, VIẾT HOA. Không bôi đen thì chạy trên chữ vừa chép.
- Hướng dẫn ngay trong bảng lệnh (⌥⌥ rồi gõ `?`); mở bảng lệnh khi chưa có chữ là thấy mọi phím đang dùng.
- Phím `fn` và `⌥⌥` chỉ cần quyền Trợ năng.
- Cài đặt: tìm theo từng cài đặt (không dấu cũng được), mục Từ tiếng Anh dạng bảng, Gõ tắt sửa ngay trong Cài đặt, Phím tắt tự đặt và báo trùng.
- Màn Bắt đầu, mở khi bật máy, ẩn/hiện biểu tượng trên thanh menu.
- Chạy từ macOS 12, cả máy Intel lẫn Apple silicon.

[Chưa phát hành]: https://github.com/mrtungdev/mrtv/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/mrtungdev/mrtv/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/mrtungdev/mrtv/releases/tag/v0.1.0
