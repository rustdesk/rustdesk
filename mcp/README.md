# rustdesk-mcp

A standalone stdio MCP server that speaks the RustDesk protocol as a controlling
peer. It exposes RustDesk's remote-desktop primitives (screenshot, mouse,
keyboard, clipboard) as MCP tools so an external skill can drive a remote
machine.

`mcp/` is its own Cargo workspace. It does not modify the RustDesk client and
does not participate in the root workspace.

## Build and test

The toolchain must come from rustup; the Homebrew `cargo`/`rustc` on this
machine are broken.

```bash
export PATH="$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/bin:$PATH"
cd mcp
cargo build --release
cargo test
```

The binary is `mcp/target/release/rustdesk-mcp`. It speaks MCP over stdio, so
all logs go to stderr.

## Tools

| Tool | What it does |
|---|---|
| `desktop_connect` | Connect to a remote ID with a password, optionally through a custom rendezvous server or forced relay |
| `desktop_state` | Report connection state, displays, permissions and the last clipboard flag |
| `desktop_disconnect` | Close the current session |
| `desktop_screenshot` | Capture a display as PNG (returned as image content, optionally written to a file) |
| `mouse_move` | Move the pointer to a point |
| `mouse_click` | Move, press and release a button |
| `mouse_double_click` | Move and double-click |
| `mouse_drag` | Move, press, move to the destination and release |
| `mouse_scroll` | Move the pointer and turn the wheel |
| `key_press` | Press and release a key combination such as `ctrl+c` or `ctrl+alt+del` |
| `key_down` | Hold a key down |
| `key_up` | Release a key |
| `type_text` | Type a text string through `KeyEvent.seq` |
| `clipboard_set` | Put text on the remote clipboard |
| `clipboard_get` | Read the latest text the peer pushed to the clipboard |

Coordinates are normalized `0.0-1.0` relative to the target display by default.
Pass `normalized: false` to use pixels relative to that display's top-left.
`display` is the index reported by `desktop_state`; the default is the peer's
current display.

## opencode configuration

```json
{
  "mcp": {
    "servers": {
      "rustdesk": {
        "type": "local",
        "command": ["/Volumes/Project_data/Projects/rustdesk/mcp/target/release/rustdesk-mcp"]
      }
    }
  }
}
```

Set `enabled: false` on the entry when the server should not load by default.
Point `command` at the `rustdesk-mcp` binary from your own checkout; the path
above is this machine's.

## Environment

| Variable | Meaning |
|---|---|
| `RUSTDESK_MCP_ID` | ID this controller presents during login. Set it when the controlled peer uses an ID whitelist. Defaults to `rustdesk-mcp`. |

## Known limits (P1)

- One session at a time.
- No 2FA: `2FA Required` / `Wrong 2FA Code` are reported as errors.
- No "no password + remote approval": `No Password Access` is reported as an
  error with instructions to approve on the remote side and reconnect.
- The peer's current display is not switched. `display` only selects the display
  used for coordinate translation and capture; no `Misc::SwitchDisplay` is sent.
- Linux peers treat a non-modifier `key_down` as a single click.
- For CJK or other multi-byte text prefer `clipboard_set` followed by
  `key_press("ctrl+v")`; `type_text` uses `KeyEvent.seq`, which some peers may
  drop characters from.
- Screenshots require a peer of at least 1.4.0.
- Capturing a display other than the peer's current one adds a `CaptureDisplays`
  subscription that P1 never removes; the session keeps receiving that display's
  video frames for its lifetime.
- A connected session continuously receives the peer's video stream (it is
  parsed and dropped); this is inherent to how RustDesk serves screenshots.
- The controlled peer must have `enable-keyboard` / `enable-clipboard` turned on.
- There is no CI job for `mcp/` yet; run `cd mcp && cargo test` manually.

## Roadmap

P2 adds terminal, port forwarding and remote-agent primitives (widget tree,
widget-level actions, set-of-mark screenshots) — still primitives only. Business
workflows and GUI exploration belong to external skills, not to this server.
