//! Wire names are distinct from the capabilities users enable.
const std = @import("std");

pub const Kind = enum { read, search, edit, create, command, clock, web, js };
pub const Enabled = std.EnumSet(Kind);

// Declaration order is the provider schema order.
pub const Variant = enum {
    read_files,
    read_file,
    list_dir,
    search_project,
    edit_file,
    edit_file_many,
    create_file,
    run_command,
    run_program,
    run_js,
    start_process,
    manage_process,
    mcp_call,
    get_current_time,
    web_search,
    web_fetch,

    pub fn lookup(name: []const u8) ?Variant {
        return std.meta.stringToEnum(Variant, name);
    }

    pub fn kind(self: Variant) Kind {
        return switch (self) {
            .web_search, .web_fetch => .web,
            .run_js => .js,
            .get_current_time => .clock,
            .read_file, .read_files, .list_dir => .read,
            .search_project => .search,
            .edit_file, .edit_file_many => .edit,
            .create_file => .create,
            .run_command, .run_program, .start_process, .manage_process, .mcp_call => .command,
        };
    }
};
