# Dùng qs_mcp với AI agent

Server đã đăng ký sẵn vào Claude Code (scope user). Việc còn lại chỉ là gõ.

---

## 1. Kiểm tra còn sống

```bash
claude mcp list
# lucretia: .../qs_mcp --allow-write - ✔ Connected
```

Nếu báo lỗi, chạy trực tiếp để xem nó nói gì:

```bash
bin/quickshell/mcp/qs_mcp --selftest
```

---

## 2. Dùng trong Claude Code

Mở `claude` ở bất kỳ thư mục nào rồi hỏi bằng tiếng Việt bình thường. Agent tự gọi tool.

```
máy đang thế nào
→ desktop_status

đang nghe nhạc gì
→ desktop_status (media)

mở cái launcher lên
→ widget_toggle {action: toggle, widget: launcher}

giảm âm lượng còn 30
→ volume_control {action: set, percent: 30}

hôm nay tôi dùng app gì nhiều nhất
→ focus_stats {range: today}

chụp màn hình lưu vào /tmp/shot.png
→ screenshot {output: /tmp/shot.png}

bật bluetooth lên
→ service_control {unit: bluetooth.service, command: start}

tìm app có chữ "code"
→ app_search {query: code}
```

Muốn xem agent đã gọi gì: `/mcp` trong phiên Claude Code.

---

## 3. Dùng trong công cụ khác

### Zed — `~/.config/zed/settings.json`

```jsonc
{
  "context_servers": {
    "lucretia": {
      "source": "custom",
      "command": "/home/khxnh/.config/niri/bin/quickshell/mcp/qs_mcp",
      "args": ["--allow-write"]
    }
  }
}
```

### VS Code (Copilot MCP) — `.vscode/mcp.json`

```json
{
  "servers": {
    "lucretia": {
      "type": "stdio",
      "command": "/home/khxnh/.config/niri/bin/quickshell/mcp/qs_mcp",
      "args": ["--allow-write"]
    }
  }
}
```

### Antigravity

Settings → MCP → thêm stdio server, cùng `command` và `args` như trên.

### Bất kỳ client nào

Đều cần đúng hai thứ: **command** là đường dẫn tuyệt đối tới `qs_mcp`, **args** là danh sách flag. Không cần biến môi trường — server tự tìm `qs_daemon.sock`, `NIRI_SOCKET`, `WAYLAND_DISPLAY` từ `$XDG_RUNTIME_DIR`.

---

## 4. Bốn mức quyền

Đặt trong `args` khi đăng ký. Không có config file để sửa — cố ý, để agent không tự nâng quyền cho mình.

| args | agent làm được gì |
|---|---|
| `[]` | chỉ đọc: trạng thái máy, nhạc, thời tiết, focus, theme, workspace |
| `["--allow-write"]` | + mở/đóng popup, đổi âm lượng, đổi theme, gửi notification, chụp màn hình, restart unit trong allowlist |
| `["--allow-write","--allow-system"]` | + `networkmanager.service` (unit hệ thống) |
| `["--allow-clipboard"]` | + đọc lịch sử clipboard — **nội dung nhạy cảm, bật riêng khi cần** |

Mặc định hiện tại của bạn là `--allow-write`.

Kiểm tra một mức quyền mà không cần đăng ký lại:

```bash
bin/quickshell/mcp/qs_mcp --list-tools                                   # 7 tool
bin/quickshell/mcp/qs_mcp --allow-write --list-tools                     # 14 tool
bin/quickshell/mcp/qs_mcp --allow-write --allow-clipboard --list-tools   # 15 tool
```

---

## 5. Những gì agent KHÔNG làm được

Dù bạn có bật hết flag:

- Stop/start unit ngoài allowlist (`sshd`, `docker`, ...) — bị chặn cứng
- Đọc file tuỳ ý (không có tool `read_file`)
- Chạy lệnh shell tuỳ ý (không có tool `shell`)
- Xoá dữ liệu (không có tool `delete`)
- Ghi file ngoài thư mục screenshot

Đây là khác biệt lớn nhất so với MCP kiểu NuxCode — bên đó `write_file` nhận mọi đường dẫn.

---

## 6. Khi có tính năng mới

Theo `CLAUDE.md` → **MCP Coverage Rule**: thêm tool vào `allTools()` + `execTool()` + `test_mcp.py` + `README.md`, rồi

```bash
cd bin/quickshell/mcp
./compile_mcp.sh
python3 test_mcp.py        # phải xanh hết
./qs_mcp --selftest
```

Không cần restart claude — MCP server được spawn lại mỗi phiên.

---

## 7. Gỡ ra

```bash
claude mcp remove lucretia --scope user
```
