//! Session-owned jobs. The project and environment belong to the session;
//! spawn consumes them synchronously. Workers only reference stable Job storage.
const std = @import("std");
const command = @import("../command.zig");
const os = @import("builtin").target.os.tag;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Manager = @This();

pub const Action = enum { status, output, wait, stop };
pub const max_seconds = 3600;
pub const max_running = 4;
pub const max_jobs = 64;

allocator: Allocator,
io: Io,
root: []const u8,
env: command.Environment,
mutex: Io.Mutex = .init,
jobs: [max_jobs]*Job = undefined,
count: usize = 0,

pub fn init(a: Allocator, io: Io, root: []const u8, env: command.Environment) Manager {
    return .{ .allocator = a, .io = io, .root = root, .env = env };
}

/// Called after the session has joined all callers of access/start.
pub fn deinit(m: *Manager) void {
    for (m.jobs[0..m.count]) |job| job.request(.stop);
    for (m.jobs[0..m.count]) |job| {
        job.worker.await(m.io);
        m.allocator.free(job.script);
        m.allocator.destroy(job);
    }
}

fn running(m: *Manager) usize {
    var n: usize = 0;
    for (m.jobs[0..m.count]) |job| {
        if (job.done.isSet()) job.worker.await(m.io) else n += 1;
    }
    return n;
}

pub fn active(m: *Manager) bool {
    m.mutex.lockUncancelable(m.io);
    defer m.mutex.unlock(m.io);
    return m.running() != 0;
}

pub fn start(m: *Manager, task: usize, script: []const u8, seconds: u16) !usize {
    if (seconds == 0 or seconds > max_seconds) return error.InvalidJobTimeout;
    if (script.len == 0 or script.len > 16384 or std.mem.findScalar(u8, script, 0) != null or
        !std.unicode.utf8ValidateSlice(script)) return error.InvalidCommand;
    try m.mutex.lock(m.io);
    defer m.mutex.unlock(m.io);
    if (m.count == max_jobs) return error.JobHistoryFull;
    if (m.running() >= max_running) return error.TooManyJobs;
    const job = try m.allocator.create(Job);
    errdefer m.allocator.destroy(job);
    const owned = try m.allocator.dupe(u8, script);
    errdefer m.allocator.free(owned);
    var arena = std.heap.ArenaAllocator.init(m.allocator);
    defer arena.deinit();
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(seconds) } };
    job.* = .{
        .io = m.io,
        .task = task,
        .script = owned,
        .deadline = timeout.toDeadline(m.io),
        .process = try command.spawn(m.io, arena.allocator(), m.env, m.root, owned),
    };
    job.worker = m.io.concurrent(Job.supervise, .{job}) catch |err| {
        const stopped = job.process.group.stop();
        job.process.child.kill(m.io);
        if (!job.process.group.close() or !stopped) return error.JobCleanupFailed;
        return err;
    };
    m.jobs[m.count] = job;
    m.count += 1;
    return m.count;
}

fn lookup(m: *Manager, task: ?usize, id: usize) !*Job {
    try m.mutex.lock(m.io);
    defer m.mutex.unlock(m.io);
    if (id == 0 or id > m.count) return error.JobNotFound;
    const job = m.jobs[id - 1];
    if (task != null and task.? != job.task) return error.JobNotFound;
    return job;
}

pub fn isRunning(m: *Manager, task: usize, id: usize) !bool {
    const job = try m.lookup(task, id);
    return !job.done.isSet();
}

pub fn access(m: *Manager, task: ?usize, id: usize, action: Action, a: Allocator) ![]const u8 {
    const job = try m.lookup(task, id);
    switch (action) {
        .wait => try job.done.wait(m.io),
        .stop => {
            job.request(.stop);
            job.done.waitUncancelable(m.io);
        },
        .output, .status => {},
    }
    const finished = job.done.isSet();
    if (finished) {
        m.mutex.lockUncancelable(m.io);
        defer m.mutex.unlock(m.io);
        job.worker.await(m.io);
        if (task == null) job.notified = true;
    }
    var buf: [128]u8 = undefined;
    const state = if (finished) try job.status(&buf) else "运行中";
    if (action != .output) return a.print("后台进程 {d}：{s}", .{ id, state });
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const pipes = try m.readPipes(job, arena.allocator());
    return a.print("后台进程 {d}：{s}\n标准输出：\n{s}\n标准错误：\n{s}", .{
        id, state, pipes[0], pipes[1],
    });
}

/// Unformatted streams for local display only. Model access still goes through access().
pub fn localOutput(m: *Manager, id: usize, arena: Allocator) ![2][]const u8 {
    return m.readPipes(try m.lookup(null, id), arena);
}

fn readPipes(m: *Manager, job: *Job, arena: Allocator) ![2][]const u8 {
    job.transcript.mutex.lockUncancelable(m.io);
    defer job.transcript.mutex.unlock(m.io);
    return .{ try job.transcript.pipes[0].finish(arena), try job.transcript.pipes[1].finish(arena) };
}

pub const State = union(enum) { running, uncertain, stopped, timeout, failure, unknown, exited: u8, signal: std.posix.SIG, abnormal };

pub const Summary = struct {
    id: usize,
    running: bool,
    state: State,
    script: []const u8,
};

/// Non-blocking snapshot for UI hosts. Returned strings are duped into `a`.
pub fn snapshot(m: *Manager, a: Allocator) ![]Summary {
    try m.mutex.lock(m.io);
    defer m.mutex.unlock(m.io);
    const items = try a.alloc(Summary, m.count);
    for (m.jobs[0..m.count], 0..) |job, i| {
        const finished = job.done.isSet();
        items[i] = .{
            .id = i + 1,
            .running = !finished,
            .state = if (finished) job.finishedState() else .running,
            .script = try a.dupe(u8, job.script),
        };
        if (finished) job.worker.await(m.io);
    }
    return items;
}

/// Request asynchronous cancellation without blocking the caller.
pub fn requestStop(m: *Manager, id: usize) !void {
    try m.mutex.lock(m.io);
    defer m.mutex.unlock(m.io);
    if (id == 0 or id > m.count) return error.JobNotFound;
    m.jobs[id - 1].request(.stop);
}

/// Local UI only. Completion notices never include commands or pipe content.
pub fn list(m: *Manager, notices_only: bool, a: Allocator) ![]const u8 {
    try m.mutex.lock(m.io);
    defer m.mutex.unlock(m.io);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    for (m.jobs[0..m.count], 1..) |job, id| {
        const finished = job.done.isSet();
        if (notices_only and (!finished or job.notified)) continue;
        var buf: [128]u8 = undefined;
        const state = if (finished) try job.status(&buf) else "运行中";
        try text.print(a, "后台进程 {d}：{s}", .{ id, state });
        if (!notices_only) try text.print(a, "  {s}", .{job.script});
        try text.append(a, '\n');
        if (finished) {
            job.worker.await(m.io);
            job.notified = true;
        }
    }
    return text.toOwnedSlice(a);
}

const Job = struct {
    const Reason = enum(u8) { running, exit, stop, timeout, failure };
    io: Io,
    task: usize,
    script: []const u8,
    deadline: Io.Timeout,
    process: command.Process,
    transcript: command.Transcript = .{},
    worker: Io.Future(void) = undefined,
    reason: std.atomic.Value(Reason) = .init(.running),
    wake: Io.Event = .unset,
    drained: Io.Event = .unset,
    done: Io.Event = .unset,
    term: ?std.process.Child.Term = null,
    notified: bool = false,
    cleanup_uncertain: bool = false,

    fn request(job: *Job, reason: Reason) void {
        if (job.reason.cmpxchgStrong(.running, reason, .acq_rel, .acquire) == null) job.wake.set(job.io);
    }

    fn finishedState(job: *Job) State {
        if (job.cleanup_uncertain) return .uncertain;
        return switch (job.reason.load(.acquire)) {
            .running => unreachable,
            .stop => .stopped,
            .timeout => .timeout,
            .failure => .failure,
            .exit => switch (job.term orelse return .unknown) {
                .exited => |code| .{ .exited = code },
                .signal => |sig| .{ .signal = sig },
                else => .abnormal,
            },
        };
    }

    fn status(job: *Job, buf: []u8) ![]const u8 {
        return switch (job.finishedState()) {
            .running => unreachable,
            .uncertain => "无法确认所有子进程已停止，请检查",
            .stopped => "已停止",
            .timeout => "运行超时，已停止",
            .failure => "进程监控失败",
            .unknown => "无法获取退出状态",
            .exited => |code| try std.fmt.bufPrint(buf, "已退出（退出码 {d}）", .{code}),
            .signal => |sig| try std.fmt.bufPrint(buf, "已终止（信号 {t}）", .{sig}),
            .abnormal => "异常结束",
        };
    }

    fn read(job: *Job) void {
        defer job.drained.set(job.io);
        command.drain(job.io, &job.process.child, &job.transcript) catch job.request(.failure);
    }

    // Observe exit without reaping. An unreaped leader keeps its group ID
    // reserved, even when descendants have redirected or inherited the pipes.
    extern "c" fn waitid(c_uint, c_uint, *std.c.siginfo_t, c_int) c_int;
    fn watch(job: *Job) void {
        const id = job.process.child.id.?;
        if (os == .windows) {
            const w = std.os.windows;
            const result = w.ntdll.NtWaitForSingleObject(id, .FALSE, null);
            return job.request(if (result == w.NTSTATUS.WAIT_0) .exit else .failure);
        }
        var info: std.c.siginfo_t = undefined;
        const linux = std.os.linux;
        while (true) {
            const result = switch (os) {
                .macos => std.posix.errno(waitid(1, @intCast(id), &info, 0x04 | 0x20)), // P_PID, WEXITED | WNOWAIT
                .linux => linux.errno(linux.waitid(.PID, id, &info, linux.W.EXITED | linux.W.NOWAIT, null)),
                else => return job.request(.failure),
            };
            switch (result) {
                .INTR => continue,
                .SUCCESS => return job.request(.exit),
                else => return job.request(.failure),
            }
        }
    }

    fn supervise(job: *Job) void {
        const io = job.io;
        defer job.done.set(io);
        defer {
            if (!job.process.group.close()) job.cleanup_uncertain = true;
        }
        defer job.process.child.kill(io);
        var reader = io.concurrent(read, .{job}) catch {
            job.request(.failure);
            job.cleanup_uncertain = !job.process.group.stop();
            return;
        };
        var watcher = io.concurrent(watch, .{job}) catch {
            job.request(.failure);
            job.cleanup_uncertain = !job.process.group.stop();
            reader.cancel(io);
            return;
        };
        job.wake.waitTimeout(io, job.deadline) catch |err| job.request(if (err == error.Timeout) .timeout else .failure);
        job.cleanup_uncertain = !job.process.group.stop();
        watcher.await(io);
        // A detached writer may keep the descriptor alive after group exit.
        if (job.drained.waitTimeout(io, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(500) } })) |_| {
            reader.await(io);
        } else |_| {
            job.cleanup_uncertain = true;
            reader.cancel(io);
        }
        job.term = job.process.child.wait(io) catch null;
    }
};

test "background command scopes output, wakes waiters and cleans up inherited pipes on leader exit" {
    if (os != .macos and os != .linux) return error.SkipZigTest;
    const a = std.testing.allocator;
    var jobs = init(a, std.testing.io, "/", .{});
    defer jobs.deinit();
    const id = try jobs.start(4, "printf private; printf warning >&2; sleep 20 & exit 7", 3);
    try std.testing.expectError(error.JobNotFound, jobs.access(5, id, .stop, a));
    const result = try jobs.access(4, id, .wait, a);
    defer a.free(result);
    try std.testing.expect(std.mem.find(u8, result, "退出码 7") != null);
    try std.testing.expect(std.mem.find(u8, result, "private") == null);
    const output = try jobs.access(4, id, .output, a);
    defer a.free(output);
    try std.testing.expect(std.mem.find(u8, output, "private") != null);
    try std.testing.expect(std.mem.find(u8, output, "warning") != null);
    const notice = try jobs.list(true, a);
    defer a.free(notice);
    try std.testing.expectEqualStrings(result, std.mem.trimEnd(u8, notice, "\n"));
    const again = try jobs.list(true, a);
    defer a.free(again);
    try std.testing.expectEqual(0, again.len);
    try std.testing.expect(!jobs.active());
}

test "canceling a waiter leaves the job running until its deadline even with closed pipes" {
    if (os != .macos and os != .linux) return error.SkipZigTest;
    const io = std.testing.io;
    const a = std.testing.allocator;
    var jobs = init(a, io, "/", .{});
    defer jobs.deinit();
    const id = try jobs.start(1, "exec >/dev/null 2>&1; sleep 20", 1);
    var waiter = try io.concurrent(access, .{ &jobs, @as(?usize, 1), id, Action.wait, a });
    try std.testing.expectError(error.Canceled, waiter.cancel(io));
    try std.testing.expect(jobs.active());
    const result = try jobs.access(null, id, .wait, a);
    defer a.free(result);
    try std.testing.expect(std.mem.find(u8, result, "超时") != null);
    try std.testing.expect(!jobs.active());
}

test "windows background command scopes output, snapshots status and stops job group" {
    if (os != .windows) return error.SkipZigTest;
    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const win_env: command.Environment = .{
        .path = "C:\\Windows\\System32;C:\\Windows",
        .system_root = "C:\\Windows",
    };
    var jobs = init(a, io, root, win_env);
    defer jobs.deinit();
    const id = try jobs.start(4, "echo private& echo warning>&2& exit /b 7", 5);
    try std.testing.expectError(error.JobNotFound, jobs.access(5, id, .stop, a));
    const result = try jobs.access(4, id, .wait, a);
    defer a.free(result);
    try std.testing.expect(std.mem.find(u8, result, "退出码 7") != null);
    try std.testing.expect(std.mem.find(u8, result, "private") == null);
    const output = try jobs.access(4, id, .output, a);
    defer a.free(output);
    try std.testing.expect(std.mem.find(u8, output, "private") != null);
    try std.testing.expect(std.mem.find(u8, output, "warning") != null);
    const stop_id = try jobs.start(4, "ping -n 20 127.0.0.1 >nul", 10);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const items = try jobs.snapshot(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), items.len);
    try std.testing.expect(!items[0].running);
    try std.testing.expect(items[1].running);
    try jobs.requestStop(stop_id);
    const stopped = try jobs.access(null, stop_id, .wait, a);
    defer a.free(stopped);
    try std.testing.expect(std.mem.find(u8, stopped, "已停止") != null);
    try std.testing.expect(!jobs.active());
}
