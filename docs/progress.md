# Development and Verification Log

## Baseline

- The application opens a native window with a text field. Model requests and tool execution are not connected.
- The repository includes the [MIT license](../LICENSE), [architecture plan](architecture.md), and [development guide](development.md).
- All eight [icon assets](../assets/icons/README.md) match the SHA-256 hashes of the original asset package.
- Repository documentation uses English. The product interface remains in Simplified Chinese.

## Native verification

### macOS (Apple Silicon)

- Baseline checks passed with Zig `0.17.1` and NanoUI `0.16.3`: formatting, build, test command, and visual inspection of a 2× NanoUI snapshot.
- Not verified: Chinese IME candidate selection, manual window resizing and shutdown, Dock icon, and a direct network build with an empty dependency cache. The baseline used a local import downloaded with `curl`.

### Windows

- Not verified on Windows: native build and launch, taskbar and title bar icons, shell execution, and cross-thread UI wake-up.

## M1 plan

1. Build the chat interface with platform icons, a scrollable message list, and multiline input.
2. Connect a custom streaming model endpoint. Verify cancellation, error handling, and UI wake-up on both platforms.
3. Connect the four basic tools to the agent loop and verify JSONL session persistence and recovery.
