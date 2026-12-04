<div align="center">

# clawd-popup

**Biết ngay khi Claude Code làm xong — hoặc đang chờ bạn.**

Một popup nhỏ có hoạt hình hiện trên thanh taskbar, Clawd đi dạo trên mép.<br>
Bấm vào là quay về đúng cửa sổ terminal đang chạy phiên đó.

<img src="assets/demo-done.gif" width="600" alt="Popup 'Claude is done' với Clawd rơi xuống, đi bộ, nhảy ăn mừng rồi đi về">

[English](README.md)

</div>

---

Bạn giao cho Claude Code một việc dài, chuyển qua trình duyệt rồi quên mất. Tệ hơn: nó dừng từ phút thứ hai để xin quyền và chờ bạn từ đó tới giờ.

- **Claude đã trả lời**: Clawd rơi xuống, đi qua, nhảy ăn mừng có tia lấp lánh, đi về rồi vẫy tay.
- **Claude đang chờ bạn** (xin quyền, hỏi lại): màu khác và bong bóng **!**, nhìn từ xa cũng phân biệt được.
- **Bấm vào** để nhảy về cửa sổ Windows Terminal của phiên đó (VS Code và console thường cũng được).
- **Rê chuột vào** thì popup đứng lại. Popup mới thay popup cũ, không chồng lên nhau.
- **Mượt** theo tần số quét màn hình (~60 khung hình/giây).
- **Không cần cài thêm gì**: một file PowerShell dùng WPF có sẵn trong Windows. Không gửi dữ liệu đi đâu.

## Cài đặt

Trong Claude Code:

```
/plugin marketplace add KenPTNK/clawd-popup
/plugin install clawd-popup@clawd-popup
```

Khởi động lại Claude Code là xong. Nếu đang có hook thông báo khác trong `~/.claude/settings.json` thì gỡ đi để khỏi bị báo hai lần.

## Tuỳ chỉnh

Tạo file `%USERPROFILE%\.claude\clawd-popup.json` (mẫu: [`clawd-popup.example.json`](clawd-popup.example.json)):

| Khoá | Mặc định | Ý nghĩa |
|---|---|---|
| `theme` | `"light"` | `light`, `paper`, `dark`, `navy` |
| `seconds` | `7.5` | Số giây popup hiện |
| `mascot` | `true` | `false` để ẩn Clawd |
| `sound` | `true` | Âm thanh thông báo |
| `lang` | tự động | `vi` hoặc `en`, mặc định theo ngôn ngữ Windows |
| `background` | không có | Đường dẫn ảnh nền, hoặc đặt file `clawd-popup-bg.jpg` vào `%USERPROFILE%\.claude\` |

Ảnh nền nên là ảnh ngang khổ rộng (2560×1080), phần đẹp nằm ở dải giữa, ít chi tiết lặt vặt.

## Gỡ cài đặt

```
/plugin uninstall clawd-popup@clawd-popup
```

Clawd là linh vật của Claude Code (Anthropic). Đây là dự án fan làm, không liên kết với Anthropic. Giấy phép MIT.
