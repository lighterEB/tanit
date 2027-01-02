const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const headless = b.option(bool, "headless", "Configure only the CLI and core tests") orelse false;
    const desktop: ?*std.Build.Module = if (headless) null else blk: {
        const nanoui = b.dependency("nanoui", .{ .target = target, .optimize = optimize });
        const root = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        });
        const options = b.addOptions();
        options.addOption(bool, "ui_playback", b.option(bool, "ui-playback", "Include layout and navigation playback in desktop tests") orelse true);
        root.addOptions("desktop_test_options", options);
        root.addImport("nanoui", nanoui.module("nanoui"));
        root.addAnonymousImport("tanit-logo", .{ .root_source_file = b.path("assets/icons/light/Tanit-1024.png") });
        root.addAnonymousImport("tanit-dark", .{ .root_source_file = b.path("assets/icons/dark/Tanit-1024.png") });
        root.addAnonymousImport("window-icon", .{ .root_source_file = b.path(if (target.result.os.tag == .windows) "assets/icons/light/Tanit.ico" else "assets/icons/light/Tanit.icns") });
        const windows = target.result.os.tag == .windows;
        if (windows) root.addWin32ResourceFile(.{
            .file = b.path("assets/packaging/tanit.rc"),
            .include_paths = &.{b.path("assets/icons/light")},
        });
        const exe = b.addExecutable(.{
            .name = "tanit-desktop",
            .root_module = root,
            .win32_manifest = if (windows) b.path("assets/packaging/tanit.manifest") else null,
        });
        if (windows) exe.subsystem = .windows;
        if (windows or target.result.os.tag == .macos) package(b, exe, nanoui, windows);
        b.installArtifact(exe);
        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step("run", "Run the Tanit desktop app").dependOn(&run.step);
        break :blk root;
    };
    const core = b.createModule(.{
        .root_source_file = b.path("src/core/chat.zig"),
        .target = target,
        .optimize = optimize,
    });
    const quickjs = b.dependency("quickjs", .{});
    const engine = b.addLibrary(.{
        .name = "quickjs",
        .root_module = b.createModule(.{ .target = target, .optimize = .ReleaseSmall, .link_libc = true }),
    });
    engine.root_module.addCSourceFiles(.{
        .root = quickjs.path("."),
        .files = &.{ "quickjs.c", "dtoa.c", "libregexp.c", "libunicode.c" },
        .flags = &.{ "-std=gnu11", "-D_GNU_SOURCE" },
    });
    engine.root_module.addIncludePath(quickjs.path("."));
    engine.root_module.addCSourceFile(.{ .file = b.path("src/core/js_worker.c") });
    const runtime = b.createModule(.{
        .root_source_file = b.path("src/runtime.zig"),
        .target = target,
        .optimize = optimize,
    });
    const cli_module = b.createModule(.{ .root_source_file = b.path("src/cli.zig"), .target = target, .optimize = optimize });
    const cli = b.addExecutable(.{ .name = "tanit", .root_module = cli_module });
    const install_cli = b.addInstallArtifact(cli, .{});
    b.step("cli", "Build the headless Tanit CLI").dependOn(&install_cli.step);
    b.getInstallStep().dependOn(&install_cli.step);
    const run_cli = b.addRunArtifact(cli);
    run_cli.addPassthruArgs();
    b.step("run-cli", "Run the headless Tanit CLI").dependOn(&run_cli.step);
    const test_step = b.step("test", "Run core, runtime, CLI and desktop tests");
    const compile_tests = b.step("compile-tests", "Compile test binaries without running them");
    const core_test = b.step("test-core", "Run the agent core, runtime and CLI tests without the desktop");
    const runtime_test = b.step("test-runtime", "Run the host-agnostic runtime tests");
    for ([_]?*std.Build.Module{ core, runtime, desktop, cli_module }) |entry| {
        const module = entry orelse continue;
        module.linkLibrary(engine);
        switch (target.result.os.tag) {
            .macos => {
                if (!target.query.isNativeCpu()) {
                    if (std.zig.system.darwin.getSdk(b.allocator, b.graph.io, &target.result)) |sdk| {
                        module.addFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
                        module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
                    }
                }
                module.linkFramework("CFNetwork", .{});
                module.linkFramework("CoreFoundation", .{});
            },
            .windows => {
                module.linkSystemLibrary("winhttp", .{});
            },
            else => {},
        }
        const tests = b.addTest(.{ .root_module = module });
        compile_tests.dependOn(&tests.step);
        const run_tests = b.addRunArtifact(tests);
        test_step.dependOn(&run_tests.step);
        if (module == core or module == runtime or module == cli_module) core_test.dependOn(&run_tests.step);
        if (module == runtime) runtime_test.dependOn(&run_tests.step);
    }
}

fn package(b: *std.Build, exe: *std.Build.Step.Compile, nanoui: *std.Build.Dependency, windows: bool) void {
    const step = b.step("package", "Assemble a local desktop package without publishing");
    const files = b.addWriteFiles();
    const licenses = if (windows) "Licenses/" else "Contents/Resources/Licenses/";
    _ = files.addCopyFile(exe.getEmittedBin(), if (windows) "Tanit.exe" else "Contents/MacOS/Tanit");
    if (windows) {
        if (nanoui.builder.lazyDependency("http_zig", .{ .target = exe.root_module.resolved_target.?, .optimize = exe.root_module.optimize.? })) |http| {
            _ = files.addCopyFile(http.path("LICENSE"), "Licenses/http-zig.txt");
        }
    } else {
        const version = std.SemanticVersion.parse(@import("build.zig.zon").version) catch @panic("Invalid package version");
        const numbers = b.fmt("{d}.{d}.{d}", .{ version.major, version.minor, version.patch });
        _ = files.add("Contents/Info.plist", b.fmt(@embedFile("assets/packaging/Info.plist.in"), .{ .version = numbers }));
        _ = files.addCopyFile(b.path("assets/icons/light/Tanit.icns"), "Contents/Resources/Tanit.icns");
    }
    _ = files.addCopyFile(b.dependency("quickjs", .{}).path("LICENSE"), b.fmt("{s}QuickJS-NG.txt", .{licenses}));
    _ = files.addCopyFile(b.path("LICENSE"), b.fmt("{s}Tanit.txt", .{licenses}));
    _ = files.addCopyFile(b.path("src/ui/brands/README.md"), b.fmt("{s}Brands.md", .{licenses}));
    inline for (.{ "LICENSE", "THIRD_PARTY_NOTICES.md" }) |name| {
        _ = files.addCopyFile(nanoui.path(name), b.fmt("{s}NanoUI/{s}", .{ licenses, name }));
    }
    _ = files.addCopyDirectory(nanoui.path("third_party/licenses"), b.fmt("{s}NanoUI/third_party/licenses", .{licenses}), .{});
    var source = files.getDirectory();
    if (!windows and b.graph.host.result.os.tag == .macos) {
        const sign = b.addSystemCommand(&.{
            "/bin/sh",       "-ec",
            \\/usr/bin/ditto "$1" "$2"
            \\/bin/chmod +x "$2/Contents/MacOS/Tanit"
            \\/usr/bin/codesign --force --sign - "$2"
            \\/usr/bin/codesign --verify --strict "$2"
            ,
            "tanit-package",
        });
        sign.stdio = .inherit;
        sign.addDirectoryArg(source);
        source = sign.addOutputDirectoryArg("Tanit.app");
    }
    step.dependOn(&b.addInstallDirectory(.{
        .source_dir = source,
        .install_dir = .prefix,
        .install_subdir = if (windows) "Tanit" else "Tanit.app",
    }).step);
}
