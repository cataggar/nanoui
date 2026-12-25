//! The fonts on disk: the folders scanned for them, each file's faces read,
//! and the index that spares the next launch the scan (`fontindex.zig`).
const std = @import("std");
const builtin = @import("builtin");
const backend = @import("../../backend.zig");
const font = @import("font.zig");
const fontdb = @import("fontdb.zig");
const fontindex = @import("fontindex.zig");
const Db = fontdb.Db;

const android = builtin.abi.isAndroid();

const can_getenv = builtin.link_libc and builtin.os.tag != .freestanding and builtin.os.tag != .wasi and !backend.is_embed;

fn env(name: [*:0]const u8) ?[]const u8 {
    if (comptime !can_getenv or builtin.os.tag == .windows) return null;
    const c_env = struct {
        extern "c" fn getenv(n: [*:0]const u8) ?[*:0]const u8;
    };
    const v = c_env.getenv(name) orelse return null;
    return std.mem.span(v);
}

/// The current user's own fonts on Windows, `%LOCALAPPDATA%\Microsoft\Windows\Fonts`,
/// in `buf`; null where there is no such folder to name.
pub fn userFontDir(buf: []u8) ?[]const u8 {
    if (comptime builtin.os.tag != .windows or backend.is_embed) return null;
    const win_env = struct {
        extern "kernel32" fn ExpandEnvironmentStringsW(src: [*:0]const u16, dst: [*]u16, size: u32) callconv(.winapi) u32;
    };
    // A code unit is at most three bytes of WTF-8: no more than `buf` takes.
    var wide: [341]u16 = undefined;
    const room: u32 = @intCast(@min(wide.len, buf.len / 3));
    const n = win_env.ExpandEnvironmentStringsW(std.unicode.utf8ToUtf16LeStringLiteral("%LOCALAPPDATA%\\Microsoft\\Windows\\Fonts"), &wide, room);
    // The count includes the terminator; a variable not set stays unexpanded.
    if (n < 2 or n > room or wide[0] == '%') return null;
    const dir = buf[0..std.unicode.wtf16LeToWtf8(buf, wide[0 .. n - 1])];
    return if (std.fs.path.isAbsolute(dir)) dir else null;
}

fn cacheScope(db: *const Db) []const u8 {
    return db.fonts_dir orelse "system";
}

pub fn loadCached(db: *Db) bool {
    if (comptime builtin.os.tag == .freestanding) return false;
    const io = db.io orelse return false;
    const path = db.cache_path orelse return false;
    const entries = fontindex.read(db.gpa, io, path, cacheScope(db)) catch |err| {
        db.cache.state = switch (err) {
            error.NotFound => .miss,
            error.Stale => .stale,
            error.OutOfMemory, error.Unreadable => .unreadable,
            else => .damaged,
        };
        return false;
    };
    defer db.gpa.free(entries);
    for (entries) |entry| {
        db.faces.append(db.gpa, .{
            .path = entry.path,
            .index = entry.index,
            .style = entry.style,
            .mtime = entry.mtime,
            .size = entry.size,
        }) catch {
            db.gpa.free(entry.path);
            continue;
        };
    }
    db.cache.state = .hit;
    db.cache.faces = entries.len;
    return true;
}

pub fn saveCached(db: *Db) void {
    if (comptime builtin.os.tag == .freestanding) return;
    const io = db.io orelse return;
    const path = db.cache_path orelse return;
    if (db.cache_broken) {
        db.cache.state = .write_failed;
        return;
    }
    const faces = db.faces.items[db.disk_start..];
    const written = fontindex.write(db.gpa, io, path, cacheScope(db), db.cache_dirs.items, faces) orelse {
        db.cache.state = .write_failed;
        return;
    };
    db.cache.state = .written;
    db.cache.faces = faces.len;
    db.cache.directories = db.cache_dirs.items.len;
    db.cache.bytes = written;
    retireIndexes(db, path);
}

/// Only below the cache directory `enableCache` names, which nanoui owns.
fn retireIndexes(db: *Db, path: []const u8) void {
    if (comptime builtin.os.tag == .freestanding) return;
    const io = db.io orelse return;
    if (db.owned_cache_path == null) return;
    const dir = std.fs.path.dirname(path) orelse return;
    for (fontdb.retired_index_files) |name| {
        const old = std.fs.path.join(db.gpa, &.{ dir, name }) catch return;
        defer db.gpa.free(old);
        std.Io.Dir.cwd().deleteFile(io, old) catch {};
    }
}

pub fn scanFonts(db: *Db) void {
    if (comptime builtin.os.tag == .freestanding) return;
    if (db.io == null) return;
    if (db.fonts_dir) |dir| {
        db.scanDir(dir);
        return;
    }
    var buf: [1024]u8 = undefined;
    switch (builtin.os.tag) {
        .windows => {
            db.scanDir("C:\\Windows\\Fonts");
            // Under Wine, the Linux system's fonts are on drive Z:.
            if (db.faces.items.len < 8) db.scanDir("Z:\\usr\\share\\fonts");
            // Where Windows installs a font unless asked to for all users.
            if (userFontDir(&buf)) |dir| db.scanDir(dir);
        },
        .macos => {
            for ([_][]const u8{ "/System/Library/Fonts", "/Library/Fonts" }) |d| db.scanDir(d);
            if (env("HOME")) |home| db.scanDir(std.fmt.bufPrint(&buf, "{s}/Library/Fonts", .{home}) catch return);
        },
        .wasi => if (builtin.is_test) db.scanDir("src/ui/web_fonts"),
        else => if (android) {
            for ([_][]const u8{ "/system/fonts", "/product/fonts" }) |d| db.scanDir(d);
        } else {
            for ([_][]const u8{ "/usr/share/fonts", "/usr/local/share/fonts" }) |d| db.scanDir(d);
            if (env("HOME")) |home| {
                db.scanDir(std.fmt.bufPrint(&buf, "{s}/.local/share/fonts", .{home}) catch return);
                db.scanDir(std.fmt.bufPrint(&buf, "{s}/.fonts", .{home}) catch return);
            }
        },
    }
    if (builtin.is_test and db.faces.items.len == db.disk_start) db.scanDir("src/ui/web_fonts");
}

/// Records a directory without enumerating it. A missing optional folder
/// is part of the key too; other stat failures suppress only the write.
fn recordDir(db: *Db, path: []const u8) void {
    if (comptime builtin.os.tag == .freestanding) return;
    const io = db.io orelse return;
    if (db.cache_path == null) return;
    var record: fontindex.Directory = .{ .path = db.gpa.dupe(u8, path) catch {
        db.cache_broken = true;
        return;
    } };
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| {
        if (err == error.FileNotFound) {
            record.present = false;
        } else {
            db.gpa.free(record.path);
            db.cache_broken = true;
            return;
        }
        db.cache_dirs.append(db.gpa, record) catch {
            db.gpa.free(record.path);
            db.cache_broken = true;
        };
        return;
    };
    if (stat.kind != .directory) {
        db.gpa.free(record.path);
        db.cache_broken = true;
        return;
    }
    record.mtime = stat.mtime.nanoseconds;
    record.size = stat.size;
    db.cache_dirs.append(db.gpa, record) catch {
        db.gpa.free(record.path);
        db.cache_broken = true;
    };
}

pub fn scanDir(db: *Db, path: []const u8) void {
    if (comptime builtin.os.tag == .freestanding) return;
    const io = db.io orelse return;
    recordDir(db, path);
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| {
        // A folder that isn't there is recorded as absent: the index holds.
        if (err != error.FileNotFound) db.cache_broken = true;
        return;
    };
    defer dir.close(io);
    db.scan_directories += 1;
    var walker = dir.walk(db.gpa) catch {
        db.cache_broken = true;
        return;
    };
    defer walker.deinit();
    while (true) {
        const next = walker.next(io) catch {
            db.cache_broken = true;
            break;
        };
        const e = next orelse break;
        if (e.kind == .directory) {
            var sub: [1024]u8 = undefined;
            const p = std.fmt.bufPrint(&sub, "{s}{c}{s}", .{ path, std.fs.path.sep, e.path }) catch continue;
            recordDir(db, p);
            continue;
        }
        if (e.kind != .file and e.kind != .sym_link) continue;
        const ext = std.fs.path.extension(e.basename);
        if (!std.ascii.eqlIgnoreCase(ext, ".ttf") and !std.ascii.eqlIgnoreCase(ext, ".ttc")) continue;
        var full: [1024]u8 = undefined;
        const p = std.fmt.bufPrint(&full, "{s}{c}{s}", .{ path, std.fs.path.sep, e.path }) catch continue;
        db.addFile(p);
    }
}

/// Reads a file's faces' styles, touching only the tables they need.
pub fn addFile(db: *Db, path: []const u8) void {
    if (comptime builtin.os.tag == .freestanding) return;
    const io = db.io orelse return;
    db.scan_files += 1;
    var file = std.Io.Dir.cwd().openFile(io, path, .{}) catch {
        db.cache_broken = true;
        return;
    };
    defer file.close(io);
    const stat = file.stat(io) catch {
        db.cache_broken = true;
        return;
    };
    const len = stat.size;
    if (len < 12 or len > 256 << 20) return;
    // Untouched pages of an anonymous mapping cost nothing: read a 4 KB
    // initial window (sufficient for single-face SFNT directories and most
    // early metadata tables) and expand to 64 KB only for TTC collections
    // or unusually large table directories.
    const page_gpa = backend.page_or_wasm_allocator;
    const data = page_gpa.alloc(u8, @intCast(len)) catch return;
    defer page_gpa.free(data);
    var header_len: usize = @min(len, 4096);
    _ = file.readPositionalAll(io, data[0..header_len], 0) catch return;
    const is_ttc = header_len >= 4 and std.mem.eql(u8, data[0..4], "ttcf");
    const sfnt_tables = if (!is_ttc and header_len >= 6) std.mem.readInt(u16, data[4..6], .big) else 0;
    if ((is_ttc or 12 + @as(usize, sfnt_tables) * 16 > header_len) and len > header_len) {
        const wide = @min(len, 64 * 1024);
        _ = file.readPositionalAll(io, data[header_len..wide], header_len) catch return;
        header_len = wide;
    }
    for (0..font.faces(data)) |i| {
        // A collection can keep a face's table directory far past the
        // first window (Noto CJK puts faces 1-4 about 24 MB in).
        if (is_ttc and 16 + 4 * i <= header_len) {
            const dir: usize = std.mem.readInt(u32, data[12 + 4 * i ..][0..4], .big);
            if (dir + 12 > header_len and dir + 12 <= len) {
                _ = file.readPositionalAll(io, data[dir..][0..12], dir) catch continue;
                const tables: usize = std.mem.readInt(u16, data[dir + 4 ..][0..2], .big);
                const end = @min(len, dir + 12 + 16 * tables);
                _ = file.readPositionalAll(io, data[dir + 12 .. end], dir + 12) catch continue;
            }
        }
        const t = font.Tables.read(data, i) catch continue;
        inline for (.{ "head", "os2", "name" }) |name| {
            const off = @field(t, name);
            const want: usize = if (std.mem.eql(u8, name, "name")) t.name_len else 100;
            const end = @min(len, off + want);
            if (off != 0 and off < len and end > header_len) {
                _ = file.readPositionalAll(io, data[off..end], off) catch {};
            }
        }
        const style = font.Style.read(data, t);
        if (style.family_len == 0) continue;
        const owned = db.gpa.dupe(u8, path) catch return;
        db.faces.append(db.gpa, .{
            .path = owned,
            .index = @intCast(i),
            .style = style,
            .mtime = stat.mtime.nanoseconds,
            .size = stat.size,
        }) catch db.gpa.free(owned);
    }
}
