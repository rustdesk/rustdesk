# Desktop MCP server

Enable the MCP server in desktop Settings → General. The settings page shows the entry for your MCP client: it runs the RustDesk executable with `--mcp`, for example

```json
{"mcpServers": {"rustdesk": {"command": "/Applications/RustDesk.app/Contents/MacOS/RustDesk", "args": ["--mcp"]}}}
```

The client talks to `rustdesk --mcp` over stdin and stdout, and that process relays each message to the running RustDesk window over local IPC. RustDesk opens no network port for MCP, and there is no token to store or rotate. The server is disabled by default.

The IPC channel has the protection of RustDesk's main IPC channel and accepts the same clients. On Linux and macOS it is a socket in your private RustDesk directory, and `rustdesk --mcp` refuses a socket that another user created. On Windows each session has its own pipe, which `rustdesk --mcp` checks as it checks the main pipe; it refuses a RustDesk that runs with less privilege, so run the MCP client unelevated when RustDesk runs unelevated. Any program you run can start `rustdesk --mcp`, so the approvals below are what keeps an agent from acting on its own.

Start RustDesk and turn the server on before the MCP client starts `rustdesk --mcp`. If RustDesk is not running or the server is off, each request gets an error that says so, and most clients give up on a server whose first request failed until you restart it in the client. Later, `rustdesk --mcp` connects again on the next request after RustDesk restarts; requests left unanswered when RustDesk closed the connection get an error.

Use the command shown in Settings, not the downloadable Windows portable executable, which is a launcher that prints to stdout and exits early. AppImage and Flatpak packages are not supported yet: the command shown points into the package, at a path that changes on every AppImage launch and that a client outside the Flatpak sandbox cannot start.

## Sessions the agent can see

`list_sessions` returns only the sessions an agent opened or was given control of. The user's other sessions, and the list of recent peers, are not shown. All MCP clients you run talk to the same RustDesk, so they share these sessions and the control you give. Control stays with the agents until an agent releases it, you take it back, or you turn the server off; closing the MCP client does not return it. To work on a session the user opened, give the agent its RustDesk ID: `connect` returns that session unchanged, and `request_control` asks the user to hand it over.

## Connection and takeover approval

Every new connection and every takeover of a session already open under human control needs your approval in RustDesk; there is no automatic approval. Taking control back always cancels the agent grant.

An unanswered connection or takeover prompt expires after 60 seconds and reports an approval timeout, distinct from an explicit denial. Tool calls wait for at most about 25 seconds at a time; if approval is still pending, call the same tool again to keep waiting on that request.

## Credentials

The server has no tool or argument that accepts a password or a two-factor code. When a session asks for one, type it in the RustDesk window; the agent sees only the session state. The agent cannot send the OS password saved for a peer, and it does not open peers set to log in to the OS automatically: connect those yourself, then approve a takeover.

## Verified connections

The agent uses only sessions whose peer identity RustDesk verified, so the encryption is end to end. Direct IP or `domain:port` addresses, and servers without a key, report the state `unverified` and are refused. `connect` takes only a plain RustDesk ID, not `id/r` or `id@server`. If a connection turns out not to be verified, including after a reconnect, RustDesk ends agent control of it and grants none until a verified connection replaces it; the window stays open for the user.

## Screenshots and pointer coordinates

Screenshots need agent control, like input: a session under human control returns no screen.

`get_session` and `list_sessions` report `screenshot_supported` and `screenshot_displays` for each ready session. Choose a display index from `screenshot_displays` for `screenshot` or `screenshot_after_ms`. These indices include the monitors shown in other windows of the same connection. To capture another monitor, select it in a remote window. The default display index is `0`. On older peers, the controller relies on the monitor selections reported by the windows. If a monitor is added or capture changes during a request, a screenshot may still time out. Reselect the monitor and retry.

`screenshot` accepts an optional `scale` greater than zero and at most one, for example `{"session_id":"…","scale":0.5}`. The default, `1`, returns the original PNG. Scaling happens on the controller after capture: it reduces returned image bytes and model image-processing work, not the remote capture or transfer time.

The result reports the returned image's `width` and `height`, the original `remote_width` and `remote_height`, and `coordinate_scale_x` / `coordinate_scale_y`. Mouse and scroll coordinates always use **original remote display pixels**, measured from that display's top-left corner. Multiply coordinates observed in the scaled image by these factors to map them back. Use the reported factors rather than simply dividing by `scale`, because integer image dimensions are rounded. Regions/cropping are not supported.

RustDesk maps those original pixels to the selected monitor's input coordinates, including per-monitor scaling on Wayland. Screenshots attached through `screenshot_after_ms` use the original resolution. If an input succeeds and its screenshot is unavailable, the tool reports both outcomes.

## Remote session actions

`remote_action` runs `ctrl_alt_del` or `lock_screen`. It requires current agent control, keyboard permission and a non-view-only session, and shares the input queue and native grant checks with the input tools. Taking control back cancels queued actions.

- `ctrl_alt_del`: Windows requires the peer's reported SAS support (normally an installed/elevated service); on Linux this is the desktop's Ctrl+Alt+Del shortcut, not Windows SAS.
- `lock_screen`: request the existing Windows, macOS or Linux lock action.

An `ok` result means the action was sent, not that it succeeded. Check the resulting screen.

## Text input

Prefer `paste_text` for long text, code and PowerShell prompts when clipboard sharing and application paste are available. It replaces the remote clipboard. Use `type_text` when the application needs per-character input or cannot accept paste. A successful tool response confirms sending, not that the target application has consumed the text: inspect the application before submitting or sending more.

In `ssh.exe` running in the classic Windows console, prefer `type_text`: Ctrl+V can reach the remote terminal as literal `^V`. For applications with a different paste shortcut (including Linux terminals), use `type_text`, or set `paste: false` and invoke the application's paste shortcut or right-click paste separately.

The `modifiers` array on keyboard, mouse and scroll tools accepts `ctrl`, `shift`, `alt` and `command`; `win` and `meta` are aliases for `command` (the Windows/Command key). Aliases are normalized before sending and naming the same modifier more than once does not press it twice.

On Wayland, `type_text` sends text containing non-ASCII characters as one complete batch to avoid clipboard replacement between asynchronous pastes. It ignores `delay_ms` for that batch and normalizes CRLF/CR to LF; line breaks are pasted as text rather than sent as Enter keys. Some terminals execute pasted newlines immediately. To review a command first, input one line without a line break, verify it, then press Enter separately.
