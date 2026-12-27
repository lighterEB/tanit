# Development Guide

See the [README](../README.md#build-and-run) for prerequisites and build commands. Follow the [development guidelines](../AGENTS.md) when contributing.

## Local toolchain

Use the Zig version in [`.zigversion`](../.zigversion). If you installed Zig under `.local/`, put it first on your shell's search path:

```sh
export PATH="$PWD/.local:$PATH"
zig version
```

## Dependency downloads

[`build.zig.zon`](../build.zig.zon) pins NanoUI `0.16.3` by version and package hash. If Zig reports `TlsInitializationFailed`, you can use the system `curl` to download the same release and import it into Zig's cache:

```sh
mkdir -p .local
curl -fL https://codeload.github.com/justrach/nanoui/tar.gz/refs/tags/v0.16.3 -o .local/nui.tar.gz
tar xf .local/nui.tar.gz -C .local
zig fetch .local/nanoui-0.16.3
```

Compare the resulting hash with the manifest before running `zig build`. If they differ, stop and investigate the download. Do not replace the pinned hash or edit cached sources in `zig-pkg/`. Check APIs against the pinned source before using them.

## UI checks

Run the [format, build, and test commands](../README.md#development-commands), then capture a scripted text input check:

```sh
zig build run -- --nanoui-snapshot=zig-out/input.png '--nanoui-script=click:输入文本;type:你好 Tanit'
```

Inspect `zig-out/input.png` for focus, layout, and rendering of both Chinese and Latin text. The script targets the actual Simplified Chinese placeholder. It does not exercise an input method's candidate list.

On each target platform, manually check Chinese text composition and candidate selection, window resizing, and shutdown. Verify the app icon in the macOS Dock or Windows taskbar and title bar when testing icon integration. Record native results separately in the [verification log](progress.md).

See the [icon guide](../assets/icons/README.md) for source assets and generation commands.
