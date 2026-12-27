# Tanit

Tanit is a native desktop workbench for coding with an AI agent on Windows and macOS. It’s designed to keep the conversation, project files, and proposed changes in one window so you can move from describing a task to reviewing the resulting diff without switching apps.

The interface uses Simplified Chinese.

## Build and run

Install [Zig](https://ziglang.org/download/) `0.17.1`, the version specified in [`.zigversion`](.zigversion), and add it to your `PATH`. On macOS, also install Xcode or the Command Line Tools.

From the repository root, run:

```sh
zig version
zig build run
```

The first build downloads NanoUI. If the download fails with `TlsInitializationFailed`, follow the [dependency setup instructions](docs/development.md#dependency-downloads).

## Development commands

| Command | Purpose |
| --- | --- |
| `zig build` | Build the application in `zig-out/bin/`. |
| `zig build run` | Build and launch Tanit. |
| `zig build test` | Run the test suite. |
| `zig fmt --check build.zig build.zig.zon src` | Check formatting without modifying files. |

See the [development guide](docs/development.md) for local setup and UI checks, the [architecture guide](docs/architecture.md) for the design of the agent and desktop app, and the [icon guide](assets/icons/README.md) for platform assets.

## License

[MIT](LICENSE)
