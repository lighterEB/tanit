const std = @import("std");
const provider_mod = @import("core/provider.zig");
const Config = provider_mod.Config;
pub const Protocol = provider_mod.Protocol;
pub const Reasoning = provider_mod.Reasoning;
pub const effort_names = @typeInfo(Reasoning).@"enum".field_names;
pub const ReasoningMode = provider_mod.ReasoningMode;
const Network = @import("core/network.zig").Settings;
const Allocator = std.mem.Allocator;
const storage = @import("config/storage.zig");
const Record = storage.Record;
pub const ModelSpec = storage.ModelSpec;
pub const ThinkMap = storage.ThinkMap;
const context = @import("core/context.zig");

pub fn cloneModelSpec(a: Allocator, spec: ModelSpec) !ModelSpec {
    var copy = spec;
    copy.id = try a.dupe(u8, spec.id);
    errdefer a.free(copy.id);
    copy.think_map = .{ .mode = spec.think_map.mode };
    errdefer freeMapping(a, copy.think_map);
    inline for (effort_names) |name| {
        @field(copy.think_map, name) = try a.dupe(u8, @field(spec.think_map, name));
    }
    return copy;
}

fn freeMapping(a: Allocator, map: ThinkMap) void {
    inline for (effort_names) |name| a.free(@field(map, name));
}

pub fn freeModelSpec(a: Allocator, spec: ModelSpec) void {
    a.free(spec.id);
    freeMapping(a, spec.think_map);
}

fn validateModelSpec(spec: ModelSpec) !void {
    if (spec.id.len == 0 or spec.id.len > 512 or std.mem.findAny(u8, spec.id, "\r\n\x00") != null) return error.InvalidConfig;
    if (spec.context_k == 0 or spec.context_k > ModelSpec.max_context_k) return error.InvalidConfig;
    if (spec.max_out_k) |out_k| if (out_k == 0 or out_k > ModelSpec.max_output_k) return error.InvalidConfig;
    inline for (effort_names) |name| {
        const val = @field(spec.think_map, name);
        if (val.len > 64 or std.mem.findAny(u8, val, "\r\n\x00") != null) return error.InvalidConfig;
    }
}

pub const Profile = struct {
    endpoint: []u8,
    model: []u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    model_specs: []ModelSpec = &.{},
    key: []u8,
    bearer: bool,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = context.default_kib,
    // Borrowed from the owning catalog; all workers join before replacement.
    network: Network = .{},

    pub fn init(a: Allocator, endpoint: []const u8, model: []const u8, key: []const u8) !Profile {
        const url = try a.dupe(u8, endpoint);
        errdefer a.free(url);
        const name = try a.dupe(u8, model);
        errdefer a.free(name);
        const secret = try a.dupe(u8, key);
        errdefer {
            std.crypto.secureZero(u8, secret);
            a.free(secret);
        }
        var p: Profile = .{ .endpoint = url, .model = name, .key = secret, .bearer = key.len != 0 };
        errdefer {
            for (p.model_specs) |spec| freeModelSpec(a, spec);
            a.free(p.model_specs);
        }
        if (model.len != 0) {
            const list = try a.alloc(ModelSpec, 1);
            errdefer a.free(list);
            list[0] = try cloneModelSpec(a, .{ .id = model });
            p.model_specs = list;
        }
        return p;
    }

    pub fn deinit(p: Profile, a: Allocator) void {
        std.crypto.secureZero(u8, p.key);
        a.free(p.key);
        for (p.model_specs) |spec| freeModelSpec(a, spec);
        a.free(p.model_specs);
        for (p.models) |id| a.free(id);
        a.free(p.models);
        a.free(p.model);
        a.free(p.name);
        a.free(p.endpoint);
    }

    pub fn findModel(p: Profile, id: []const u8) ?ModelSpec {
        for (p.model_specs) |spec| if (std.mem.eql(u8, spec.id, id)) return spec;
        return null;
    }

    pub fn provider(p: Profile) Config {
        return .{
            .protocol = p.protocol,
            .endpoint = p.endpoint,
            .key = if (p.bearer) p.key else "",
            .requires_key = p.bearer,
            .tool_model = if (p.tools) p.model else "",
            .context_kib = p.context_kib,
            .include_usage = p.include_usage,
            .network = p.network,
        };
    }

    pub fn providerForModel(p: Profile, model_id: []const u8, reasoning: ?Reasoning, fast: bool) Config {
        var cfg = p.provider();
        if (p.findModel(model_id)) |spec| {
            cfg.tool_model = if (spec.tools) spec.id else "";
            cfg.web_model = spec.id;
            cfg.web_search = true;
            cfg.native_web = spec.web_search;
            cfg.vision = spec.vision;
            cfg.input_price = spec.input_price;
            cfg.output_price = spec.output_price;
            cfg.temperature = spec.temperature;
            cfg.context_tokens = spec.context_k * 1000;
            cfg.max_output_tokens = if (spec.max_out_k) |k| k * @as(u32, if (spec.decimal_output) 1000 else 1024) else null;
            cfg.reasoning = if (spec.thinking) reasoning else null;
            cfg.reasoning_mode = spec.think_map.mode;
            cfg.reasoning_value = if (spec.thinking) spec.think_map.valueFor(reasoning) else "";
            cfg.fast = p.protocol.metadata().priority and spec.fast and fast;
            cfg.context_kib = p.context_kib;
        } else {
            cfg.tool_model = if (p.tools and std.mem.eql(u8, model_id, p.model)) p.model else "";
            cfg.web_model = model_id;
            cfg.web_search = true;
            cfg.reasoning = reasoning;
            cfg.fast = false;
        }
        return cfg;
    }

    pub fn isReady(p: Profile) bool {
        if (p.endpoint.len == 0) return false;
        if (p.model_specs.len == 0 and p.model.len == 0) return false;
        if (p.bearer and p.key.len == 0) return false;
        _ = p.provider().validate() catch return false;
        return true;
    }

    pub fn checkSaved(p: Profile) !void {
        var cfg = p.provider();
        cfg.requires_key = false;
        _ = try cfg.validate();
        if (p.model_specs.len == 0 and p.model.len == 0) return error.MissingModel;
        if (p.name.len > 128 or std.mem.findAny(u8, p.name, "\r\n\x00") != null) return error.InvalidConfig;
        if (!context.isValidKib(p.context_kib)) return error.InvalidConfig;
        if (p.endpoint.len > 4096 or p.model.len > 512) return error.InvalidConfig;
        if (p.model.len != 0 and std.mem.findAny(u8, p.model, "\r\n") != null) return error.InvalidConfig;
        for (p.model_specs) |spec| try validateModelSpec(spec);
    }

    pub fn check(p: Profile) !void {
        _ = try p.provider().validate();
        if (p.model.len == 0 and p.model_specs.len == 0) return error.MissingModel;
        if (p.name.len > 128 or std.mem.findAny(u8, p.name, "\r\n\x00") != null) return error.InvalidConfig;
        if (!context.isValidKib(p.context_kib)) return error.InvalidConfig;
        if (p.endpoint.len > 4096 or p.model.len > 512) return error.InvalidConfig;
        if (p.model.len != 0 and std.mem.findAny(u8, p.model, "\r\n") != null) return error.InvalidConfig;
        for (p.model_specs) |spec| try validateModelSpec(spec);
    }

    pub fn setModelSpecs(p: *Profile, a: Allocator, specs: []const ModelSpec) !void {
        if (specs.len > 256) return error.TooManyModels;
        for (specs, 0..) |spec, i| {
            try validateModelSpec(spec);
            for (specs[0..i]) |prev| if (std.mem.eql(u8, prev.id, spec.id)) return error.InvalidConfig;
        }
        const next_specs = try a.alloc(ModelSpec, specs.len);
        var specs_built: usize = 0;
        errdefer {
            for (next_specs[0..specs_built]) |s| freeModelSpec(a, s);
            a.free(next_specs);
        }
        for (specs, next_specs) |src, *dst| {
            dst.* = try cloneModelSpec(a, src);
            specs_built += 1;
        }
        const next_ids = try a.alloc([]const u8, specs.len);
        var ids_built: usize = 0;
        errdefer {
            for (next_ids[0..ids_built]) |id| a.free(id);
            a.free(next_ids);
        }
        for (specs, next_ids) |src, *dst| {
            dst.* = try a.dupe(u8, src.id);
            ids_built += 1;
        }
        const next_model = try a.dupe(u8, if (specs.len > 0) specs[0].id else "");
        for (p.model_specs) |old| freeModelSpec(a, old);
        a.free(p.model_specs);
        for (p.models) |id| a.free(id);
        a.free(p.models);
        a.free(p.model);
        p.model_specs = next_specs;
        p.models = next_ids;
        p.model = next_model;
        p.tools = if (specs.len > 0) specs[0].tools else false;
    }

    pub fn addModel(p: *Profile, a: Allocator, id: []const u8) !void {
        try p.addModelSpec(a, .{ .id = id });
    }

    pub fn addModelSpec(p: *Profile, a: Allocator, spec: ModelSpec) !void {
        try validateModelSpec(spec);
        for (p.models) |item| if (std.mem.eql(u8, item, spec.id)) return;
        if (p.models.len >= 256) return error.TooManyModels;
        const list = try a.alloc([]const u8, p.models.len + 1);
        errdefer a.free(list);
        @memcpy(list[0..p.models.len], p.models);
        list[p.models.len] = try a.dupe(u8, spec.id);
        errdefer a.free(list[p.models.len]);
        // Only append to model_specs if not already present (e.g. from Profile.init).
        if (p.findModel(spec.id) == null) {
            const spec_list = try a.alloc(ModelSpec, p.model_specs.len + 1);
            errdefer a.free(spec_list);
            @memcpy(spec_list[0..p.model_specs.len], p.model_specs);
            spec_list[p.model_specs.len] = try cloneModelSpec(a, spec);
            a.free(p.model_specs);
            p.model_specs = spec_list;
        }
        a.free(p.models);
        p.models = list;
    }

    fn fromRecord(a: Allocator, r: Record, key: []const u8) !Profile {
        var p = try init(a, r.endpoint, r.model, key);
        errdefer p.deinit(a);
        // Rebuild model_specs explicitly from record fields.
        for (p.model_specs) |old| freeModelSpec(a, old);
        a.free(p.model_specs);
        p.model_specs = &.{};
        p.context_kib = r.context_kib;
        p.protocol = r.protocol;
        p.name = try a.dupe(u8, r.name);
        p.include_usage = r.include_usage;
        p.bearer = r.bearer;
        p.tools = r.tools;
        if (r.model_specs.len > 0) {
            for (r.model_specs) |spec| try p.addModelSpec(a, spec);
            if (p.model.len != 0 and p.findModel(p.model) == null) try p.addModelSpec(a, .{ .id = p.model, .tools = r.tools });
            for (r.models) |id| if (p.findModel(id) == null) try p.addModelSpec(a, .{ .id = id });
        } else if (p.endpoint.len != 0) {
            if (p.model.len != 0) try p.addModelSpec(a, .{ .id = p.model, .tools = r.tools });
            for (r.models) |id| try p.addModelSpec(a, .{ .id = id, .tools = r.tools and std.mem.eql(u8, id, p.model) });
        }
        if (p.endpoint.len != 0) {
            if (p.model.len == 0 and p.model_specs.len > 0) {
                const first_id = try a.dupe(u8, p.model_specs[0].id);
                a.free(p.model);
                p.model = first_id;
            }
            try p.checkSaved();
        }
        return p;
    }

    fn record(p: Profile) Record {
        return .{
            .protocol = p.protocol,
            .name = p.name,
            .endpoint = p.endpoint,
            .model = p.model,
            .models = p.models,
            .model_specs = p.model_specs,
            .bearer = p.bearer,
            .tools = p.tools,
            .context_kib = p.context_kib,
            .include_usage = p.include_usage,
        };
    }
};

pub const Catalog = struct {
    active: Profile,
    others: std.ArrayList(Profile) = .empty,
    temporary: bool = false,
    saved_active: bool = false,
    legacy: ?[]u8 = null,
    strings: std.heap.ArenaAllocator.State = .init,

    pub fn deinit(self: *Catalog, a: Allocator) void {
        self.active.deinit(a);
        for (self.others.items) |p| p.deinit(a);
        self.others.deinit(a);
        if (self.legacy) |data| a.free(data);
        const arena = self.strings.promote(a);
        self.active.network.wipeSnapshot();
        arena.deinit();
    }

    pub fn slotCount(self: Catalog) usize {
        return 1 + self.others.items.len;
    }

    pub fn get(self: Catalog, i: usize) Profile {
        return if (i == 0) self.active else self.others.items[i - 1];
    }

    pub fn findByEndpoint(self: Catalog, protocol: Protocol, endpoint: []const u8) ?usize {
        var fallback: ?usize = null;
        for (0..self.slotCount()) |i| {
            const p = self.get(i);
            if (p.endpoint.len == 0 or p.protocol != protocol or !std.mem.eql(u8, p.endpoint, endpoint)) continue;
            if (p.isReady()) return i;
            if (fallback == null) fallback = i;
        }
        return fallback;
    }

    pub fn resolveConnection(self: Catalog, origin: [32]u8) ?usize {
        if (self.findByOrigin(origin)) |exact| return exact;
        var match: ?usize = null;
        for (0..self.slotCount()) |i| {
            const profile = self.get(i);
            if (!profile.protocol.matchesService(profile.endpoint, origin)) continue;
            if (match != null) return null;
            match = i;
        }
        return match;
    }

    pub fn findByOrigin(self: Catalog, origin: [32]u8) ?usize {
        var fallback: ?usize = null;
        for (0..self.slotCount()) |i| {
            const p = self.get(i);
            if (p.endpoint.len == 0) continue;
            if (!std.mem.eql(u8, &origin, &p.protocol.destination(p.endpoint))) continue;
            if (p.isReady()) return i;
            if (fallback == null) fallback = i;
        }
        return fallback;
    }

    pub fn firstReady(self: Catalog) ?usize {
        for (0..self.slotCount()) |i| {
            if (self.get(i).isReady()) return i;
        }
        return null;
    }

    fn setNetwork(self: *Catalog, a: Allocator, value: Network) !void {
        var arena = self.strings.promote(a);
        defer self.strings = arena.state;
        const net = try value.snapshot(arena.allocator());
        self.active.network = net;
        for (self.others.items) |*p| p.network = net;
    }

    // Always return an independent candidate. Saving a new provider keeps
    // existing slots stable; the first saved provider fills an empty active slot.
    pub fn candidate(
        self: Catalog,
        a: Allocator,
        edited: ?usize,
        replacement: ?Profile,
        activate: bool,
        route: Network,
    ) !Catalog {
        var next: Catalog = .{
            .active = try Profile.fromRecord(a, self.active.record(), self.active.key),
            .temporary = self.temporary,
            .saved_active = self.saved_active,
        };
        errdefer next.deinit(a);
        if (self.legacy) |data| next.legacy = try a.dupe(u8, data);
        try next.others.ensureTotalCapacity(a, self.others.items.len + 1);
        for (self.others.items) |p| next.others.appendAssumeCapacity(try Profile.fromRecord(a, p.record(), p.key));
        if (replacement) |p| {
            const copy = try Profile.fromRecord(a, p.record(), p.key);
            if (edited) |idx| {
                const dest = if (idx == 0) &next.active else &next.others.items[idx - 1];
                dest.deinit(a);
                dest.* = copy;
            } else if (!next.temporary and next.active.endpoint.len == 0) {
                next.active.deinit(a);
                next.active = copy;
            } else {
                next.others.appendAssumeCapacity(copy);
            }
        }
        if (activate) {
            const idx = edited orelse return error.InvalidConfig;
            if (idx == 0) return error.InvalidConfig;
            try next.get(idx).check();
            const selected = next.others.orderedRemove(idx - 1);
            if (next.temporary or next.active.endpoint.len == 0) {
                next.active.deinit(a);
            } else next.others.appendAssumeCapacity(next.active);
            next.active = selected;
            next.temporary = false;
            next.saved_active = false;
        }
        try next.setNetwork(a, route);
        return next;
    }

    pub fn hasEndpoint(self: Catalog, protocol: Protocol, endpoint: []const u8) bool {
        for (0..self.slotCount()) |i| {
            if (i == 0 and self.temporary) continue;
            const p = self.get(i);
            if (p.endpoint.len != 0 and p.protocol == protocol and std.mem.eql(u8, p.endpoint, endpoint)) return true;
        }
        return false;
    }

    pub fn remove(self: Catalog, a: Allocator, index: usize, route: Network) !Catalog {
        if (index == 0 and self.temporary) return error.InvalidConfig;
        if (index >= self.slotCount()) return error.InvalidConfig;
        var next: Catalog = .{
            .active = try Profile.fromRecord(a, self.active.record(), self.active.key),
            .temporary = self.temporary,
            .saved_active = self.saved_active,
        };
        errdefer next.deinit(a);
        if (self.legacy) |data| next.legacy = try a.dupe(u8, data);
        try next.others.ensureTotalCapacity(a, self.others.items.len);
        for (self.others.items) |p| next.others.appendAssumeCapacity(try Profile.fromRecord(a, p.record(), p.key));
        if (index == 0) {
            next.active.deinit(a);
            if (next.others.items.len > 0) {
                next.active = next.others.orderedRemove(0);
            } else {
                next.active = try Profile.init(a, "", "", "");
            }
        } else {
            const removed = next.others.orderedRemove(index - 1);
            removed.deinit(a);
            if (next.temporary and next.saved_active and index == 1) {
                next.saved_active = next.others.items.len > 0;
            }
        }
        try next.setNetwork(a, route);
        return next;
    }

    pub fn save(self: Catalog, a: Allocator, io: std.Io, path: []const u8) !void {
        if (path.len == 0) return error.NoConfigDirectory;
        const skip: usize = @intFromBool(self.temporary and self.saved_active);
        const records = try a.alloc(Record, self.others.items.len - skip);
        defer a.free(records);
        for (records, self.others.items[skip..]) |*r, p| r.* = p.record();
        const active: Record = if (!self.temporary)
            self.active.record()
        else if (self.saved_active)
            self.others.items[0].record()
        else
            .{ .endpoint = "", .model = "" };
        const file = storage.File.init(active, records, self.active.network);

        var ids: std.ArrayList([64]u8) = .empty;
        defer ids.deinit(a);
        var entries: std.ArrayList(storage.CredentialEntry) = .empty;
        defer entries.deinit(a);
        for (0..self.slotCount()) |i| {
            if (i == 0 and self.temporary) continue;
            const p = self.get(i);
            if (p.endpoint.len == 0 or !p.bearer or p.key.len == 0) continue;
            const id = storage.credentialId(p.endpoint, p.protocol);
            var dup = false;
            for (ids.items, entries.items) |existing, entry| {
                if (std.mem.eql(u8, &existing, &id)) {
                    if (!std.mem.eql(u8, entry.key, p.key)) return error.CredentialConflict;
                    dup = true;
                    break;
                }
            }
            if (dup) continue;
            try ids.append(a, id);
            try entries.append(a, .{ .id = "", .key = p.key });
        }
        for (entries.items, ids.items) |*entry, *id| entry.id = id[0..];
        // Refuse to replace an unreadable credential store, including after startup.
        var previous = try storage.loadCredentials(a, io, path);
        defer storage.freeCredentials(a, &previous);
        try file.save(a, io, path, self.legacy);
        try storage.saveCredentials(a, io, path, entries.items);
    }
};

pub fn location(a: Allocator, env: *const std.process.Environ.Map) ![]u8 {
    const win = @import("builtin").os.tag == .windows;
    const base = env.get(if (win) "APPDATA" else "HOME") orelse return a.dupe(u8, "");
    if (!std.fs.path.isAbsolute(base)) return a.dupe(u8, "");
    return std.fs.path.join(a, &.{ base, if (win) "Tanit" else "Library/Application Support/Tanit", "settings.json" });
}

pub fn load(a: Allocator, io: std.Io, path: []const u8, env: *const std.process.Environ.Map) !Catalog {
    const url = env.get("TANIT_ENDPOINT");
    const name = env.get("TANIT_MODEL");
    const key = if (url != null) env.get("TANIT_API_KEY") orelse "" else "";
    var catalog: Catalog = .{
        .active = try Profile.init(a, url orelse "", name orelse "", key),
        .temporary = url != null,
    };
    errdefer catalog.deinit(a);
    if (url != null) {
        if (env.get("TANIT_PROTOCOL")) |wire| {
            catalog.active.protocol = std.meta.stringToEnum(Protocol, wire) orelse return error.InvalidConfig;
        }
    }
    if (path.len == 0) return catalog;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(storage.limit)) catch |err| switch (err) {
        error.FileNotFound => return catalog,
        else => return err,
    };
    defer a.free(bytes);
    const parsed = try std.json.parseFromSlice(storage.File, a, bytes, .{});
    defer parsed.deinit();
    const file = parsed.value;
    if (file.version != 1 and file.version != 2) return error.InvalidConfig;
    if (file.version == 1) catalog.legacy = try a.dupe(u8, bytes);
    try catalog.others.ensureTotalCapacity(a, file.others.len + 1);
    if (file.endpoint.len != 0) {
        const saved = try Profile.fromRecord(a, file.record(), "");
        if (url != null) {
            catalog.saved_active = true;
            catalog.others.appendAssumeCapacity(saved);
        } else {
            catalog.active.deinit(a);
            catalog.active = saved;
        }
    } else if (file.version == 1 or file.model.len != 0) return error.InvalidConfig;
    for (file.others) |r| {
        if (r.endpoint.len == 0) return error.InvalidConfig;
        catalog.others.appendAssumeCapacity(try Profile.fromRecord(a, r, ""));
    }
    const n = file.network;
    try catalog.setNetwork(a, .{
        .mode = n.mode,
        .host = n.host,
        .port = n.port,
        .bypass = n.bypass,
        .username = n.username,
    });
    {
        var creds = try storage.loadCredentials(a, io, path);
        defer storage.freeCredentials(a, &creds);
        for (0..catalog.slotCount()) |i| {
            if (i == 0 and catalog.temporary) continue;
            const p = if (i == 0) &catalog.active else &catalog.others.items[i - 1];
            if (p.endpoint.len == 0 or !p.bearer or p.key.len != 0) continue;
            const id = storage.credentialId(p.endpoint, p.protocol);
            const secret = creds.get(&id) orelse continue;
            const copy = try a.dupe(u8, secret);
            std.crypto.secureZero(u8, p.key);
            a.free(p.key);
            p.key = copy;
        }
    }
    return catalog;
}

test "profile model specs round-trip, handle missing keys and map capabilities" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const path = try std.fs.path.join(a, &.{ root, "settings.json" });
    defer a.free(path);

    var p = try Profile.init(a, "https://api.example.com/v1/chat/completions", "m-full", "");
    defer p.deinit(a);
    p.bearer = true;
    try p.setModelSpecs(a, &.{
        .{
            .id = "m-full",
            .tools = true,
            .web_search = true,
            .fast = true,
            .thinking = true,
            .context_k = 200,
            .max_out_k = 32,
            .think_map = .{ .mode = .effort, .low = "low", .medium = "medium", .high = "high", .xhigh = "ultra" },
        },
        .{ .id = "m-lite", .context_k = 64 },
    });
    try p.checkSaved();
    try std.testing.expect(!p.isReady());
    const cfg_full = p.providerForModel("m-full", .xhigh, true);
    try std.testing.expectEqualStrings("m-full", cfg_full.tool_model);
    try std.testing.expectEqual(@as(?u32, 32 * 1024), cfg_full.max_output_tokens);
    try std.testing.expectEqualStrings("ultra", cfg_full.reasoning_value);
    try std.testing.expect(cfg_full.fast);
    const cfg_lite = p.providerForModel("m-lite", .high, true);
    try std.testing.expectEqualStrings("", cfg_lite.tool_model);
    try std.testing.expect(cfg_lite.reasoning == null);
    try std.testing.expect(!cfg_lite.fast);

    var empty: Catalog = .{ .active = try Profile.init(a, "", "", "") };
    defer empty.deinit(a);
    var saved = try empty.candidate(a, null, p, false, .{});
    defer saved.deinit(a);
    try saved.save(a, io, path);

    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    var reloaded = try load(a, io, path, &env);
    defer reloaded.deinit(a);
    const r = reloaded.get(0);
    try std.testing.expect(!r.isReady());
    const spec = r.findModel("m-full").?;
    try std.testing.expect(spec.tools and spec.web_search and spec.fast and spec.thinking);
    try std.testing.expectEqual(@as(u32, 200), spec.context_k);
    try std.testing.expectEqual(@as(?u32, 32), spec.max_out_k);
    try std.testing.expectEqualStrings("ultra", spec.think_map.xhigh);
    try std.testing.expect(r.findModel("m-lite") != null);

    // Providing a session key makes the profile ready.
    a.free(reloaded.active.key);
    reloaded.active.key = try a.dupe(u8, "sk-test");
    try std.testing.expect(reloaded.active.isReady());
    try std.testing.expectEqual(@as(?usize, 0), reloaded.firstReady());

    // Legacy v1 file without model_specs loads cleanly.
    const v1 = "{\"endpoint\":\"https://legacy.example.com/v1/chat/completions\",\"model\":\"legacy-m\",\"tools\":true}";
    try tmp.dir.writeFile(io, .{ .sub_path = "settings.json", .data = v1 });
    var legacy_cat = try load(a, io, path, &env);
    defer legacy_cat.deinit(a);
    try std.testing.expect(legacy_cat.active.isReady());
    try std.testing.expect(legacy_cat.active.findModel("legacy-m").?.tools);

    // Removing a provider promotes the next slot and empties cleanly.
    var p1 = try Profile.init(a, "https://one.example.com/v1/chat/completions", "m1", "k1");
    defer p1.deinit(a);
    var p2 = try Profile.init(a, "https://two.example.com/v1/chat/completions", "m2", "k2");
    defer p2.deinit(a);
    var cat0: Catalog = .{ .active = try Profile.init(a, "", "", "") };
    defer cat0.deinit(a);
    var cat1 = try cat0.candidate(a, null, p1, false, .{});
    defer cat1.deinit(a);
    var cat2 = try cat1.candidate(a, null, p2, false, .{});
    defer cat2.deinit(a);
    try std.testing.expectEqual(@as(usize, 2), cat2.slotCount());
    try std.testing.expect(cat2.hasEndpoint(.chat, "https://one.example.com/v1/chat/completions"));
    var cat_rem1 = try cat2.remove(a, 0, .{});
    defer cat_rem1.deinit(a);
    try std.testing.expectEqual(@as(usize, 1), cat_rem1.slotCount());
    try std.testing.expectEqualStrings("https://two.example.com/v1/chat/completions", cat_rem1.active.endpoint);
    try std.testing.expect(!cat_rem1.hasEndpoint(.chat, "https://one.example.com/v1/chat/completions"));
    var cat_rem0 = try cat_rem1.remove(a, 0, .{});
    defer cat_rem0.deinit(a);
    try std.testing.expectEqual(@as(usize, 0), cat_rem0.active.endpoint.len);
}

test "credentials file persists keys separately with 0600 mode and cleans up on remove" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const settings_path = try std.fs.path.join(a, &.{ root, "settings.json" });
    defer a.free(settings_path);
    const key = "fixture-key";
    const p = try Profile.init(a, "https://api.example.com/v1/chat/completions", "m-sec", key);
    defer p.deinit(a);

    var empty: Catalog = .{ .active = try Profile.init(a, "", "", "") };
    defer empty.deinit(a);
    var saved = try empty.candidate(a, null, p, false, .{});
    defer saved.deinit(a);
    try saved.save(a, io, settings_path);

    const settings_bytes = try tmp.dir.readFileAlloc(io, "settings.json", a, .limited(storage.limit));
    defer a.free(settings_bytes);
    try std.testing.expect(std.mem.find(u8, settings_bytes, key) == null);

    const cred_bytes = try tmp.dir.readFileAlloc(io, "credentials.json", a, .limited(storage.credentials_limit));
    defer a.free(cred_bytes);
    try std.testing.expect(std.mem.find(u8, cred_bytes, key) != null);
    try std.testing.expect(std.mem.find(u8, cred_bytes, "api.example.com") == null);

    if (@import("builtin").os.tag != .windows) {
        const st = try tmp.dir.statFile(io, "credentials.json", .{});
        try std.testing.expectEqual(@as(u32, 0o600), st.permissions.toMode() & 0o777);
    }

    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    var reloaded = try load(a, io, settings_path, &env);
    defer reloaded.deinit(a);
    try std.testing.expect(reloaded.active.isReady());
    try std.testing.expectEqualStrings(key, reloaded.active.key);

    // Removing the last keyed provider deletes credentials.json automatically.
    var cleared = try reloaded.remove(a, 0, .{});
    defer cleared.deinit(a);
    try cleared.save(a, io, settings_path);
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "credentials.json", .{}));

    // Switching a provider to no-auth also removes credentials.json.
    const p_noauth = try Profile.init(a, p.endpoint, p.model, "");
    defer p_noauth.deinit(a);
    try saved.save(a, io, settings_path);
    _ = try tmp.dir.statFile(io, "credentials.json", .{});
    var updated = try saved.candidate(a, 0, p_noauth, false, .{});
    defer updated.deinit(a);
    try updated.save(a, io, settings_path);
    try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "credentials.json", .{}));
}
