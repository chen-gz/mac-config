const std = @import("std");
const args = @import("args");
const common = @import("common.zig");
const github = @import("github.zig");
const media = @import("media.zig");
const restore = @import("restore.zig");

const GlobalOptions = struct {
    help: bool = false,

    pub const shorthands = .{
        .h = "help",
    };
};

const Verb = union(enum) {
    all: struct {},
    github: struct {},
    media: struct {},
    @"restore-media": struct {},
    help: struct {},
};

fn printHelp(io: std.Io, allocator: std.mem.Allocator) void {
    common.stdoutPrint(io, allocator,
        \\Usage: backup <command>
        \\
        \\Commands:
        \\  all            Run media stack backup followed by GitHub mirror backup
        \\  github         Mirror all GitHub repos & gists and sync archive to Google Drive
        \\  media          Backup Radarr, Sonarr, Prowlarr, SABnzbd, and Jellyfin to Google Drive
        \\  restore-media  Restore media stack configs & databases from Google Drive archive
        \\  help           Show this help
        \\
    , .{});
}

fn runAll(ctx: *const common.BackupContext) !u8 {
    const alloc = ctx.allocator;
    const io = ctx.io;

    const start_time = try common.nowDisplay(io, alloc);
    defer alloc.free(start_time);

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\          Starting Full System Backup (Media + GitHub)
        \\          Start Time: {s}
        \\==================================================================
        \\
        \\------------------------------------------------------------------
        \\ [Step 1/2] Media Stack Backup (Radarr, Sonarr, Jellyfin, etc.)
        \\------------------------------------------------------------------
        \\
    , .{start_time});

    const media_code = media.run(ctx) catch 1;
    if (media_code == 0) {
        common.stdoutPrint(io, alloc, "Media Stack Backup finished successfully.\n", .{});
    } else {
        common.stdoutPrint(io, alloc, "Media Stack Backup finished with warnings or errors.\n", .{});
    }

    common.stdoutPrint(io, alloc,
        \\
        \\------------------------------------------------------------------
        \\ [Step 2/2] GitHub Full Mirror Backup (Repos & Gists)
        \\------------------------------------------------------------------
        \\
    , .{});

    const github_code = github.run(ctx) catch 1;
    if (github_code == 0) {
        common.stdoutPrint(io, alloc, "GitHub Mirror Backup finished successfully.\n", .{});
    } else {
        common.stdoutPrint(io, alloc, "GitHub Mirror Backup finished with warnings or errors.\n", .{});
    }

    const end_time = try common.nowDisplay(io, alloc);
    defer alloc.free(end_time);

    const media_status = if (media_code == 0) "SUCCESS" else "WARNING/FAILED";
    const github_status = if (github_code == 0) "SUCCESS" else "WARNING/FAILED";

    common.stdoutPrint(io, alloc,
        \\
        \\==================================================================
        \\          Full Backup Pipeline Completed
        \\          Finished Time : {s}
        \\          Media Backup  : {s}
        \\          GitHub Backup : {s}
        \\==================================================================
        \\
    , .{ end_time, media_status, github_status });

    return if (media_code != 0 or github_code != 0) 1 else 0;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const environ_map = init.environ_map;
    const io = init.io;

    const result = args.parseWithVerbForCurrentProcess(GlobalOptions, Verb, init, .print) catch return 1;
    defer result.deinit();

    if (result.options.help) {
        printHelp(io, arena);
        return 0;
    }

    const verb = result.verb orelse {
        printHelp(io, arena);
        return 0;
    };

    if (verb == .help) {
        printHelp(io, arena);
        return 0;
    }

    const home_dir = environ_map.get("HOME") orelse {
        common.stderrPrint(io, arena, "Error: HOME environment variable is not set.\n", .{});
        return 1;
    };

    try common.ensurePath(arena, environ_map, home_dir);
    const repo_root = try common.resolveRepoRoot(io, arena, home_dir);

    const ctx = common.BackupContext{
        .allocator = arena,
        .io = io,
        .environ_map = environ_map,
        .home_dir = home_dir,
        .repo_root = repo_root,
    };

    return switch (verb) {
        .all => runAll(&ctx),
        .github => github.run(&ctx),
        .media => media.run(&ctx),
        .@"restore-media" => restore.run(&ctx),
        .help => 0,
    };
}

test {
    _ = common;
}
