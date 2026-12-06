const std = @import("std");
const Io = std.Io;
const common = @import("common.zig");

const UserResponse = struct {
    login: []const u8,
    total_private_repos: ?u64 = null,
    owned_private_repos: ?u64 = null,
};

const RepoItem = struct {
    name: []const u8,
    full_name: []const u8,
    private: bool,
};

const GistItem = struct {
    id: []const u8,
    description: ?[]const u8 = null,
};

const BackupReport = struct {
    timestamp: []const u8,
    user: []const u8,
    status: []const u8,
    private_repo_access: bool,
    repos: struct {
        total: usize,
        public: usize,
        private: usize,
        failed: usize,
    },
    gists: struct {
        total: usize,
        failed: usize,
    },
};

fn findGithubToken(ctx: *const common.BackupContext) ?[]u8 {
    if (ctx.environ_map.get("GITHUB_TOKEN")) |env_tok| {
        const trimmed = std.mem.trim(u8, env_tok, &.{ ' ', '\t', '\r', '\n' });
        if (trimmed.len > 0) {
            return ctx.allocator.dupe(u8, trimmed) catch null;
        }
    }

    const candidates = [_][]const u8{
        std.fs.path.join(ctx.allocator, &.{ ctx.repo_root, "keys", "github-token.gpg" }) catch return null,
        std.fs.path.join(ctx.allocator, &.{ ctx.repo_root, "keys", "github-token.asc" }) catch return null,
        std.fs.path.join(ctx.allocator, &.{ ctx.home_dir, ".config", "nix-darwin", "keys", "github-token.gpg" }) catch return null,
        std.fs.path.join(ctx.allocator, &.{ ctx.home_dir, ".config", "nix-darwin", "keys", "github-token.asc" }) catch return null,
    };
    defer for (candidates) |p| ctx.allocator.free(p);

    for (candidates) |key_path| {
        if (!common.pathExists(ctx.io, key_path)) continue;
        const out = common.runCommandCapture(
            ctx.io,
            ctx.allocator,
            &.{ "gpg", "--quiet", "--batch", "-d", key_path },
            ctx.environ_map,
        ) orelse continue;
        defer ctx.allocator.free(out);
        const trimmed = std.mem.trim(u8, out, &.{ ' ', '\t', '\r', '\n' });
        if (trimmed.len > 0) {
            return ctx.allocator.dupe(u8, trimmed) catch null;
        }
    }
    return null;
}

const MirrorResult = enum {
    cloned,
    updated,
    failed_clone,
    failed_update,
};

fn mirrorGitRepo(
    ctx: *const common.BackupContext,
    git_auth_header: []const u8,
    clone_url: []const u8,
    target_dir: []const u8,
) MirrorResult {
    const exists = common.isDirectory(ctx.io, target_dir);
    if (!exists) {
        const code = common.runCommand(
            ctx.io,
            &.{ "git", "-c", git_auth_header, "clone", "--mirror", clone_url, target_dir },
            ctx.environ_map,
            .quiet,
        ) catch return .failed_clone;
        return if (code == 0) .cloned else .failed_clone;
    }

    const code = common.runCommand(
        ctx.io,
        &.{ "git", "-C", target_dir, "-c", git_auth_header, "remote", "update", "--prune" },
        ctx.environ_map,
        .quiet,
    ) catch return .failed_update;
    return if (code == 0) .updated else .failed_update;
}

fn formatBasicAuthHeader(allocator: std.mem.Allocator, token: []const u8) ![]u8 {
    const raw = try std.fmt.allocPrint(allocator, "x-access-token:{s}", .{token});
    defer allocator.free(raw);
    const enc_len = std.base64.standard.Encoder.calcSize(raw.len);
    const b64 = try allocator.alloc(u8, enc_len);
    defer allocator.free(b64);
    _ = std.base64.standard.Encoder.encode(b64, raw);
    return std.fmt.allocPrint(allocator, "http.extraHeader=Authorization: Basic {s}", .{b64});
}

fn padTruncate(allocator: std.mem.Allocator, text: []const u8, width: usize) ![]u8 {
    const buf = try allocator.alloc(u8, width);
    @memset(buf, ' ');
    const copy_len = @min(text.len, width);
    @memcpy(buf[0..copy_len], text[0..copy_len]);
    return buf;
}

pub fn run(ctx: *const common.BackupContext) !u8 {
    const alloc = ctx.allocator;
    const io = ctx.io;

    const start_time = try common.nowDisplay(io, alloc);
    defer alloc.free(start_time);

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\          GitHub Automated Mirror Backup Starting
        \\          Time: {s}
        \\==================================================================
        \\
    , .{start_time});

    const local_cache_dir = if (ctx.environ_map.get("GITHUB_BACKUP_CACHE")) |v|
        try alloc.dupe(u8, v)
    else
        try std.fs.path.join(alloc, &.{ ctx.home_dir, ".local", "share", "github-backup" });
    defer alloc.free(local_cache_dir);

    const gdrive_dest = if (ctx.environ_map.get("GDRIVE_DEST")) |v|
        try alloc.dupe(u8, v)
    else blk: {
        const drive_root = common.requireGoogleDrive(io, alloc, ctx.home_dir) catch return 1;
        defer alloc.free(drive_root);
        break :blk try std.fs.path.join(alloc, &.{ drive_root, "GitHub-Backups" });
    };
    defer alloc.free(gdrive_dest);

    const repos_dir = try std.fs.path.join(alloc, &.{ local_cache_dir, "repos" });
    defer alloc.free(repos_dir);
    const gists_dir = try std.fs.path.join(alloc, &.{ local_cache_dir, "gists" });
    defer alloc.free(gists_dir);

    try common.ensureDirPath(io, repos_dir);
    try common.ensureDirPath(io, gists_dir);
    try common.ensureDirPath(io, gdrive_dest);

    const token = findGithubToken(ctx) orelse {
        common.stderrPrint(io, alloc, "Error: Could not decrypt or locate GitHub API token.\n", .{});
        return 1;
    };
    defer alloc.free(token);

    const git_auth_header = try formatBasicAuthHeader(alloc, token);
    defer alloc.free(git_auth_header);
    const api_auth_val = try std.fmt.allocPrint(alloc, "token {s}", .{token});
    defer alloc.free(api_auth_val);

    const api_headers = [_]std.http.Header{
        .{ .name = "Authorization", .value = api_auth_val },
        .{ .name = "User-Agent", .value = "nix-darwin-backup" },
        .{ .name = "Accept", .value = "application/vnd.github+json" },
    };

    var client: std.http.Client = .{ .allocator = alloc, .io = io };
    defer client.deinit();

    // Verify authenticated user & inspect private repository token permissions
    const user_res = common.httpRequest(&client, alloc, .GET, "https://api.github.com/user", &api_headers, null) catch |err| {
        common.stderrPrint(io, alloc, "Error: Failed to connect to GitHub API ({s}).\n", .{@errorName(err)});
        return 1;
    };
    defer alloc.free(user_res.body);

    if (user_res.status != .ok) {
        common.stderrPrint(io, alloc, "Error: GitHub API authentication failed (HTTP {d}).\n", .{@backingInt(user_res.status)});
        return 1;
    }

    const parsed_user = std.json.parseFromSlice(UserResponse, alloc, user_res.body, .{ .ignore_unknown_fields = true }) catch {
        common.stderrPrint(io, alloc, "Error: Failed to parse GitHub /user JSON response.\n", .{});
        return 1;
    };
    defer parsed_user.deinit();

    const gh_user = parsed_user.value.login;
    const user_reports_private = parsed_user.value.owned_private_repos != null;

    common.stdoutPrint(io, alloc, "===> Authenticated as: {s}\n", .{gh_user});
    common.stdoutPrint(io, alloc, "     Local Cache  : {s}\n", .{local_cache_dir});
    common.stdoutPrint(io, alloc, "     Google Drive : {s}\n\n", .{gdrive_dest});

    // 1. Mirror repositories
    common.stdoutPrint(io, alloc, "===> [1/3] Mirroring Repositories for {s}...\n", .{gh_user});
    var total_repos: usize = 0;
    var public_repos: usize = 0;
    var private_repos: usize = 0;
    var failed_repos_count: usize = 0;
    var failed_repos: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (failed_repos.items) |r| alloc.free(r);
        failed_repos.deinit(alloc);
    }

    var page: usize = 1;
    while (true) : (page += 1) {
        const url = try std.fmt.allocPrint(
            alloc,
            "https://api.github.com/user/repos?visibility=all&affiliation=owner&per_page=100&page={d}",
            .{page},
        );
        defer alloc.free(url);

        const res = common.httpRequest(&client, alloc, .GET, url, &api_headers, null) catch break;
        defer alloc.free(res.body);
        if (res.status != .ok) {
            common.stderrPrint(io, alloc, "Warning: GitHub /user/repos page {d} returned HTTP {d}.\n", .{ page, @backingInt(res.status) });
            break;
        }

        const parsed = std.json.parseFromSlice([]RepoItem, alloc, res.body, .{ .ignore_unknown_fields = true }) catch break;
        defer parsed.deinit();

        if (parsed.value.len == 0) break;

        for (parsed.value) |repo| {
            total_repos += 1;
            if (repo.private) {
                private_repos += 1;
            } else {
                public_repos += 1;
            }

            const padded_name = try padTruncate(alloc, repo.name, 30);
            defer alloc.free(padded_name);
            const priv_str = if (repo.private) "true " else "false";
            common.stdoutPrint(io, alloc, "  -> [{d:0>2}] {s} (private: {s})... ", .{ total_repos, padded_name, priv_str });

            const clone_url = try std.fmt.allocPrint(alloc, "https://github.com/{s}.git", .{repo.full_name});
            defer alloc.free(clone_url);
            const repo_dir_name = try std.fmt.allocPrint(alloc, "{s}.git", .{repo.name});
            defer alloc.free(repo_dir_name);
            const target_dir = try std.fs.path.join(alloc, &.{ repos_dir, repo_dir_name });
            defer alloc.free(target_dir);

            switch (mirrorGitRepo(ctx, git_auth_header, clone_url, target_dir)) {
                .cloned => common.stdoutPrint(io, alloc, "[CLONED]\n", .{}),
                .updated => common.stdoutPrint(io, alloc, "[UPDATED]\n", .{}),
                .failed_clone => {
                    common.stdoutPrint(io, alloc, "[FAILED CLONE]\n", .{});
                    failed_repos_count += 1;
                    try failed_repos.append(alloc, try alloc.dupe(u8, repo.full_name));
                },
                .failed_update => {
                    common.stdoutPrint(io, alloc, "[FAILED UPDATE]\n", .{});
                    failed_repos_count += 1;
                    try failed_repos.append(alloc, try alloc.dupe(u8, repo.full_name));
                },
            }
        }
    }

    common.stdoutPrint(io, alloc, "\n===> [2/3] Mirroring Gists for {s}...\n", .{gh_user});
    var total_gists: usize = 0;
    var failed_gists_count: usize = 0;
    var failed_gists: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (failed_gists.items) |g| alloc.free(g);
        failed_gists.deinit(alloc);
    }

    page = 1;
    while (true) : (page += 1) {
        const url = try std.fmt.allocPrint(alloc, "https://api.github.com/gists?per_page=100&page={d}", .{page});
        defer alloc.free(url);

        const res = common.httpRequest(&client, alloc, .GET, url, &api_headers, null) catch break;
        defer alloc.free(res.body);
        if (res.status != .ok) {
            common.stderrPrint(io, alloc, "Warning: GitHub /gists page {d} returned HTTP {d}.\n", .{ page, @backingInt(res.status) });
            break;
        }

        const parsed = std.json.parseFromSlice([]GistItem, alloc, res.body, .{ .ignore_unknown_fields = true }) catch break;
        defer parsed.deinit();

        if (parsed.value.len == 0) break;

        for (parsed.value) |gist| {
            total_gists += 1;
            const raw_desc = gist.description orelse "(no description)";
            const padded_desc = try padTruncate(alloc, raw_desc, 35);
            defer alloc.free(padded_desc);
            common.stdoutPrint(io, alloc, "  -> [{d:0>2}] Gist {s} ({s})... ", .{ total_gists, gist.id, padded_desc });

            const clone_url = try std.fmt.allocPrint(alloc, "https://gist.github.com/{s}.git", .{gist.id});
            defer alloc.free(clone_url);
            const gist_dir_name = try std.fmt.allocPrint(alloc, "{s}.git", .{gist.id});
            defer alloc.free(gist_dir_name);
            const target_dir = try std.fs.path.join(alloc, &.{ gists_dir, gist_dir_name });
            defer alloc.free(target_dir);

            switch (mirrorGitRepo(ctx, git_auth_header, clone_url, target_dir)) {
                .cloned => common.stdoutPrint(io, alloc, "[CLONED]\n", .{}),
                .updated => common.stdoutPrint(io, alloc, "[UPDATED]\n", .{}),
                .failed_clone => {
                    common.stdoutPrint(io, alloc, "[FAILED CLONE]\n", .{});
                    failed_gists_count += 1;
                    try failed_gists.append(alloc, try alloc.dupe(u8, gist.id));
                },
                .failed_update => {
                    common.stdoutPrint(io, alloc, "[FAILED UPDATE]\n", .{});
                    failed_gists_count += 1;
                    try failed_gists.append(alloc, try alloc.dupe(u8, gist.id));
                },
            }
        }
    }

    const has_private_access = user_reports_private or private_repos > 0;
    if (!has_private_access) {
        common.stderrPrint(io, alloc,
            \\Warning: No private repositories were returned and owned_private_repos is null.
            \\         If you have private repositories, ensure keys/github-token.gpg has 'All repositories' + 'Contents: Read-only' (or classic 'repo' scope).
            \\
        , .{});
    }

    // 3. Write report metadata
    const end_time = try common.nowDisplay(io, alloc);
    defer alloc.free(end_time);
    const status_str = if (failed_repos_count > 0 or failed_gists_count > 0) "completed_with_errors" else "success";

    const report = BackupReport{
        .timestamp = end_time,
        .user = gh_user,
        .status = status_str,
        .private_repo_access = has_private_access,
        .repos = .{
            .total = total_repos,
            .public = public_repos,
            .private = private_repos,
            .failed = failed_repos_count,
        },
        .gists = .{
            .total = total_gists,
            .failed = failed_gists_count,
        },
    };

    const report_json = try std.json.Stringify.valueAlloc(alloc, report, .{ .whitespace = .indent_2 });
    defer alloc.free(report_json);

    const local_report_path = try std.fs.path.join(alloc, &.{ local_cache_dir, "latest_backup.json" });
    defer alloc.free(local_report_path);
    {
        const f = try Io.Dir.createFileAbsolute(io, local_report_path, .{});
        defer f.close(io);
        try f.writeStreamingAll(io, report_json);
        try f.writeStreamingAll(io, "\n");
    }

    // 4. Package compressed archive & sync to Google Drive
    common.stdoutPrint(io, alloc, "\n===> [3/3] Compressing and Syncing Archive to Google Drive...\n", .{});
    const stamp = try common.nowStamp(io, alloc);
    defer alloc.free(stamp);
    const archive_name = try std.fmt.allocPrint(alloc, "github-backup-{s}.tar.gz", .{stamp});
    defer alloc.free(archive_name);
    const temp_archive = try std.fmt.allocPrint(alloc, "/tmp/{s}", .{archive_name});
    defer alloc.free(temp_archive);

    common.stdoutPrint(io, alloc, "     Creating compressed archive: {s}...\n", .{archive_name});
    const tar_code = try common.runCommand(
        io,
        &.{ "tar", "-czf", temp_archive, "-C", local_cache_dir, "repos", "gists", "latest_backup.json" },
        ctx.environ_map,
        .inherit,
    );
    if (tar_code != 0) {
        common.stderrPrint(io, alloc, "Error: tar archive creation failed with exit code {d}.\n", .{tar_code});
        return 1;
    }

    common.stdoutPrint(io, alloc, "     Moving archive to Google Drive: {s}...\n", .{gdrive_dest});
    const dest_archive = try std.fs.path.join(alloc, &.{ gdrive_dest, archive_name });
    defer alloc.free(dest_archive);
    try common.moveFile(io, temp_archive, dest_archive);

    const latest_archive = try std.fs.path.join(alloc, &.{ gdrive_dest, "github-backup-latest.tar.gz" });
    defer alloc.free(latest_archive);
    try Io.Dir.copyFileAbsolute(dest_archive, latest_archive, io, .{ .replace = true });

    const gdrive_report = try std.fs.path.join(alloc, &.{ gdrive_dest, "latest_backup.json" });
    defer alloc.free(gdrive_report);
    try Io.Dir.copyFileAbsolute(local_report_path, gdrive_report, io, .{ .replace = true });

    common.pruneOldArchives(io, alloc, gdrive_dest, "github-backup-", "github-backup-latest.tar.gz", 30);

    const st = try Io.Dir.cwd().statFile(io, dest_archive, .{});
    const size_str = try common.formatHumanSize(alloc, st.size);
    defer alloc.free(size_str);
    common.stdoutPrint(io, alloc, "     Archive size: {s}\n", .{size_str});

    common.stdoutPrint(io, alloc,
        \\==================================================================
        \\          GitHub Mirror Backup Complete
        \\          Finished: {s}
        \\          Repositories Synced : {d} (Public: {d}, Private: {d}, Failed: {d})
        \\          Gists Synced        : {d} (Failed: {d})
        \\          Status              : {s}
        \\          Archive Saved To    : {s}
        \\          Latest Symlink/Copy : {s}
        \\==================================================================
        \\
    , .{
        end_time,
        total_repos,
        public_repos,
        private_repos,
        failed_repos_count,
        total_gists,
        failed_gists_count,
        status_str,
        dest_archive,
        latest_archive,
    });

    if (!std.mem.eql(u8, status_str, "success")) {
        if (failed_repos.items.len > 0) {
            common.stderrPrint(io, alloc, "Failed Repositories:\n", .{});
            for (failed_repos.items) |r| {
                common.stderrPrint(io, alloc, "  - {s}\n", .{r});
            }
        }
        if (failed_gists.items.len > 0) {
            common.stderrPrint(io, alloc, "Failed Gists:\n", .{});
            for (failed_gists.items) |g| {
                common.stderrPrint(io, alloc, "  - {s}\n", .{g});
            }
        }
        return 2;
    }

    return 0;
}
