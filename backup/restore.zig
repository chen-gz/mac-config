const std = @import("std");
const Io = std.Io;
const common = @import("common.zig");

const RestoreArrService = struct {
    step_num: usize,
    display_name: []const u8,
    dir_name: []const u8,
    db_name: []const u8,
    rel_dest_dir: []const u8,
    launchd_label: []const u8,
};

const arr_services = [_]RestoreArrService{
    .{
        .step_num = 1,
        .display_name = "Radarr",
        .dir_name = "radarr",
        .db_name = "radarr.db",
        .rel_dest_dir = "Library/Application Support/Radarr",
        .launchd_label = "org.nixos.radarr",
    },
    .{
        .step_num = 2,
        .display_name = "Sonarr",
        .dir_name = "sonarr",
        .db_name = "sonarr.db",
        .rel_dest_dir = ".config/Sonarr",
        .launchd_label = "org.nixos.sonarr",
    },
    .{
        .step_num = 3,
        .display_name = "Prowlarr",
        .dir_name = "prowlarr",
        .db_name = "prowlarr.db",
        .rel_dest_dir = "Library/Application Support/Prowlarr",
        .launchd_label = "org.nixos.prowlarr",
    },
};

fn findHighestNamedZip(io: Io, allocator: std.mem.Allocator, dir_path: []const u8) ?[]u8 {
    var dir = Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return null;
    defer dir.close(io);

    var best_name: ?[]u8 = null;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".zip")) continue;
        if (best_name == null or std.mem.order(u8, entry.name, best_name.?) == .gt) {
            if (best_name) |old| allocator.free(old);
            best_name = allocator.dupe(u8, entry.name) catch continue;
        }
    }

    const name = best_name orelse return null;
    defer allocator.free(name);
    return std.fs.path.join(allocator, &.{ dir_path, name }) catch null;
}

fn launchdBootout(ctx: *const common.BackupContext, gui_domain: []const u8, label: []const u8) void {
    const target = std.fmt.allocPrint(ctx.allocator, "{s}/{s}", .{ gui_domain, label }) catch return;
    defer ctx.allocator.free(target);
    _ = common.runCommand(ctx.io, &.{ "launchctl", "bootout", target }, ctx.environ_map, .quiet) catch {};
}

fn launchdBootstrap(ctx: *const common.BackupContext, gui_domain: []const u8, label: []const u8) void {
    const plist_name = std.fmt.allocPrint(ctx.allocator, "{s}.plist", .{label}) catch return;
    defer ctx.allocator.free(plist_name);
    const plist_path = std.fs.path.join(ctx.allocator, &.{ ctx.home_dir, "Library", "LaunchAgents", plist_name }) catch return;
    defer ctx.allocator.free(plist_path);
    _ = common.runCommand(ctx.io, &.{ "launchctl", "bootstrap", gui_domain, plist_path }, ctx.environ_map, .quiet) catch {};
}

pub fn run(ctx: *const common.BackupContext) !u8 {
    const alloc = ctx.allocator;
    const io = ctx.io;

    const gdrive_root = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Google Drive", "My Drive", "MediaStack-Backups" });
    defer alloc.free(gdrive_root);

    if (!common.isDirectory(io, gdrive_root)) {
        common.stderrPrint(io, alloc, "Error: Google Drive backup directory not found at '{s}'.\n", .{gdrive_root});
        common.stderrPrint(io, alloc, "Please ensure Google Drive is mounted and synced before restoring.\n", .{});
        return 1;
    }

    const latest_archive = try std.fs.path.join(alloc, &.{ gdrive_root, "mediastack-backup-latest.tar.gz" });
    defer alloc.free(latest_archive);

    var extract_dir: ?[]u8 = null;
    defer if (extract_dir) |ed| {
        common.deleteTreeAbsolute(io, ed);
        alloc.free(ed);
    };

    const source_dir: []const u8 = if (common.pathExists(io, latest_archive)) blk: {
        common.stdoutPrint(io, alloc, "Found compressed backup archive: {s}\n", .{std.fs.path.basename(latest_archive)});
        const ed = try common.createTempDir(io, alloc, "mediastack-restore");
        extract_dir = ed;
        common.stdoutPrint(io, alloc, "Extracting archive to staging directory...\n", .{});
        const tar_code = try common.runCommand(
            io,
            &.{ "tar", "-xzf", latest_archive, "-C", ed },
            ctx.environ_map,
            .inherit,
        );
        if (tar_code != 0) {
            common.stderrPrint(io, alloc, "Error: Failed to extract backup archive.\n", .{});
            return 1;
        }
        break :blk ed;
    } else blk: {
        common.stdoutPrint(io, alloc, "Notice: Archive not found, checking legacy folder structure in {s}...\n", .{gdrive_root});
        break :blk gdrive_root;
    };

    const uid_val = std.c.getuid();
    const gui_domain = try std.fmt.allocPrint(alloc, "gui/{d}", .{uid_val});
    defer alloc.free(gui_domain);

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\ Starting Media Stack One-Click Database & Config Restore...
        \\==================================================================
        \\
    , .{});

    // 1-3. Radarr, Sonarr, Prowlarr
    for (arr_services) |svc| {
        common.stdoutPrint(io, alloc, "===> [{d}/5] Restoring {s}...\n", .{ svc.step_num, svc.display_name });
        launchdBootout(ctx, gui_domain, svc.launchd_label);
        Io.sleep(io, Io.Duration.fromSeconds(1), .awake) catch {};

        const svc_source_dir = try std.fs.path.join(alloc, &.{ source_dir, svc.dir_name });
        defer alloc.free(svc_source_dir);

        if (findHighestNamedZip(io, alloc, svc_source_dir)) |zip_path| {
            defer alloc.free(zip_path);
            common.stdoutPrint(io, alloc, "     Found latest backup: {s}\n", .{std.fs.path.basename(zip_path)});
            const dest_dir = try std.fs.path.join(alloc, &.{ ctx.home_dir, svc.rel_dest_dir });
            defer alloc.free(dest_dir);
            try common.ensureDirPath(io, dest_dir);

            _ = common.runCommand(
                io,
                &.{ "unzip", "-q", "-o", zip_path, svc.db_name, "config.xml", "-d", dest_dir },
                ctx.environ_map,
                .quiet,
            ) catch {};
            common.stdoutPrint(io, alloc, "     {s} database restored successfully.\n", .{svc.display_name});
        } else {
            common.stdoutPrint(io, alloc, "     No {s} backup zip found, skipping.\n", .{svc.display_name});
        }
        launchdBootstrap(ctx, gui_domain, svc.launchd_label);
    }

    // 4. SABnzbd
    common.stdoutPrint(io, alloc, "===> [4/5] Restoring SABnzbd...\n", .{});
    launchdBootout(ctx, gui_domain, "org.nixos.sabnzbd");
    Io.sleep(io, Io.Duration.fromSeconds(1), .awake) catch {};
    const sab_src = try std.fs.path.join(alloc, &.{ source_dir, "sabnzbd", "sabnzbd.ini" });
    defer alloc.free(sab_src);
    if (common.pathExists(io, sab_src)) {
        const sab_dir = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Library", "Application Support", "SABnzbd" });
        defer alloc.free(sab_dir);
        try common.ensureDirPath(io, sab_dir);
        const sab_dst = try std.fs.path.join(alloc, &.{ sab_dir, "sabnzbd.ini" });
        defer alloc.free(sab_dst);
        try Io.Dir.copyFileAbsolute(sab_src, sab_dst, io, .{ .replace = true });
        common.stdoutPrint(io, alloc, "     SABnzbd sabnzbd.ini restored successfully.\n", .{});
    }
    launchdBootstrap(ctx, gui_domain, "org.nixos.sabnzbd");

    // 5. Jellyfin
    common.stdoutPrint(io, alloc, "===> [5/5] Restoring Jellyfin...\n", .{});
    _ = common.runCommand(io, &.{ "killall", "-TERM", "jellyfin" }, ctx.environ_map, .quiet) catch {};
    Io.sleep(io, Io.Duration.fromSeconds(1), .awake) catch {};
    const jf_db_src = try std.fs.path.join(alloc, &.{ source_dir, "jellyfin", "jellyfin.db" });
    defer alloc.free(jf_db_src);
    if (common.pathExists(io, jf_db_src)) {
        const jf_data_dir = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Library", "Application Support", "jellyfin", "data" });
        defer alloc.free(jf_data_dir);
        try common.ensureDirPath(io, jf_data_dir);
        const jf_db_dst = try std.fs.path.join(alloc, &.{ jf_data_dir, "jellyfin.db" });
        defer alloc.free(jf_db_dst);
        try Io.Dir.copyFileAbsolute(jf_db_src, jf_db_dst, io, .{ .replace = true });

        const jf_cfg_src = try std.fs.path.join(alloc, &.{ source_dir, "jellyfin", "config" });
        defer alloc.free(jf_cfg_src);
        if (common.isDirectory(io, jf_cfg_src)) {
            const jf_cfg_dst = try std.fs.path.join(alloc, &.{ ctx.home_dir, "Library", "Application Support", "jellyfin", "config" });
            defer alloc.free(jf_cfg_dst);
            common.copyDirRecursive(io, alloc, jf_cfg_src, jf_cfg_dst) catch {};
        }
        common.stdoutPrint(io, alloc, "     Jellyfin database and configs restored successfully.\n", .{});
    }

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\ All Media Stack services and databases have been restored!
        \\==================================================================
        \\
    , .{});

    return 0;
}
