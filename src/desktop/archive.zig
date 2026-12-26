// takes the game out of a zip, gzip or 7z file
const std = @import("std");
const lzma = @import("lzma.zig");
const limit = @import("rom.zig").limit;
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;
const Crc32 = std.hash.Crc32;

// null when the file is not an archive
pub fn unpack(gpa: Allocator, file: []const u8) !?[]u8 {
    if (std.mem.startsWith(u8, file, &std.zip.local_file_header_sig)) return try zip(gpa, file);
    if (std.mem.startsWith(u8, file, "\x1f\x8b\x08")) return try gzip(gpa, file);
    if (std.mem.startsWith(u8, file, "7z\xbc\xaf\x27\x1c")) return try sevenZip(gpa, file);
    return null;
}

// a file named like a game wins over any other, then the biggest does, and 0 is never taken
fn rank(name: []const u8, size: usize) usize {
    if (size == 0 or size > limit) return 0;
    for ([_][]const u8{ ".bin", ".md", ".gen", ".smd", ".68k", ".sgd" }) |ext| {
        if (std.ascii.endsWithIgnoreCase(name, ext)) return limit + size;
    }
    return size;
}

pub fn part(data: []const u8, at: usize, len: usize) ![]const u8 {
    if (at > data.len or len > data.len - at) return error.Damaged;
    return data[at..][0..len];
}

fn zip(gpa: Allocator, file: []const u8) ![]u8 {
    var tail: Reader = .fixed(file[std.mem.findLast(u8, file, &std.zip.end_record_sig) orelse return error.Damaged ..]);
    const end = try tail.takeStruct(std.zip.EndRecord, .little);
    var list: Reader = .fixed(try part(file, end.central_directory_offset, end.central_directory_size));
    var best: usize = 0;
    var entry: std.zip.CentralDirectoryFileHeader = undefined;
    for (0..end.record_count_total) |_| {
        const e = try list.takeStruct(std.zip.CentralDirectoryFileHeader, .little);
        const name = try list.take(e.filename_len);
        _ = try list.take(@as(usize, e.extra_len) + e.comment_len);
        const score = rank(name, e.uncompressed_size);
        if (score <= best) continue;
        best = score;
        entry = e;
    }
    if (best == 0) return error.NoGame;
    if (entry.flags.encrypted) return error.Unsupported;

    var local: Reader = .fixed(file);
    _ = try local.take(entry.local_file_header_offset);
    const header = try local.takeStruct(std.zip.LocalFileHeader, .little);
    _ = try local.take(@as(usize, header.filename_len) + header.extra_len);
    const data = try local.take(entry.compressed_size);

    const game = switch (entry.compression_method) {
        .store => try gpa.dupe(u8, data),
        .deflate => try inflate(gpa, .raw, data, entry.uncompressed_size),
        _ => return error.Unsupported,
    };
    errdefer gpa.free(game);
    if (Crc32.hash(game) != entry.crc32) return error.Damaged;
    return game;
}

// the last 8 bytes are the checksum and the size of the content
fn gzip(gpa: Allocator, file: []const u8) ![]u8 {
    if (file.len < 18) return error.Damaged;
    const size = std.mem.readInt(u32, file[file.len - 4 ..][0..4], .little);
    if (size > limit) return error.TooBig;
    const game = try inflate(gpa, .gzip, file, size);
    errdefer gpa.free(game);
    if (Crc32.hash(game) != std.mem.readInt(u32, file[file.len - 8 ..][0..4], .little)) return error.Damaged;
    return game;
}

fn inflate(gpa: Allocator, container: std.compress.flate.Container, data: []const u8, size: usize) ![]u8 {
    // the decoder wants a free byte even when an empty block ends the data
    const out = try gpa.alloc(u8, size + 1);
    errdefer gpa.free(out);
    var in: Reader = .fixed(data);
    var w: std.Io.Writer = .fixed(out);
    var d: std.compress.flate.Decompress = .init(&in, container, &.{});
    if (try d.reader.streamRemaining(&w) != size) return error.Damaged;
    return gpa.realloc(out, size);
}

// the list of files is at the end, often compressed like they are
fn sevenZip(gpa: Allocator, file: []const u8) ![]u8 {
    var start: Reader = .fixed(try part(file, 12, 20));
    const at = try start.takeInt(u64, .little);
    const size = try start.takeInt(u64, .little);
    const body = file[32..];
    var header = try part(body, at, size);
    if (Crc32.hash(header) != try start.takeInt(u32, .little)) return error.Damaged;

    var r: Reader = .fixed(header);
    var unpacked: []u8 = &.{};
    defer gpa.free(unpacked);
    if (try has(&r, 0x17)) {
        var streams: Streams = try .read(&r);
        const folder = try streams.next();
        unpacked = try folder.unpack(gpa, body, folder.size);
        if (folder.sum) |sum| if (Crc32.hash(unpacked) != sum) return error.Damaged;
        header = unpacked;
        r = .fixed(header);
    }
    try expect(&r, 1);
    if (!try has(&r, 4)) return error.NoGame;
    var streams: Streams = try .read(&r);
    try expect(&r, 5);
    const files = try number(&r);
    var names: Reader = .fixed("");
    var empty: []const u8 = ""; // one bit per file
    while (true) {
        const id = try r.takeByte();
        if (id == 0) break;
        const data = try r.take(try number(&r));
        if (id == 0xe) empty = data;
        if (id == 0x11) names = .fixed(data);
    }
    try expect(&names, 0);

    var best: usize = 0;
    var game: struct { folder: Folder, at: usize, size: usize, sum: ?u32 } = undefined;
    var folder: Folder = .{};
    var offset: usize = 0;
    for (0..files) |i| {
        // only the extension matters, names are in UTF-16
        var tail: [4]u8 = @splat(0);
        while (true) {
            const char = try names.takeInt(u16, .little);
            if (char == 0) break;
            tail = tail[1..].* ++ .{std.math.cast(u8, char) orelse 0};
        }
        if (bit(empty, i)) continue;
        while (folder.files == 0) {
            folder = try streams.next();
            offset = 0;
        }
        folder.files -= 1;
        // the last file has what the others leave
        const len = if (folder.files == 0) folder.size -| offset else try number(&streams.file_sizes);
        const sum = folder.sum orelse try streams.file_sums.next();
        const score = rank(&tail, len);
        if (score > best) {
            best = score;
            game = .{ .folder = folder, .at = offset, .size = len, .sum = sum };
        }
        offset +|= len;
    }
    if (best == 0) return error.NoGame;

    // the x86 filter looks 4 bytes further than what it changes
    const all = try game.folder.unpack(gpa, body, @min(game.folder.size, game.at + game.size + 4));
    errdefer gpa.free(all);
    const data = try part(all, game.at, game.size);
    if (game.sum) |sum| if (Crc32.hash(data) != sum) return error.Damaged;
    @memmove(all[0..data.len], data);
    return gpa.realloc(all, game.size);
}

fn has(r: *Reader, id: u8) !bool {
    const yes = try r.peekByte() == id;
    r.toss(@intFromBool(yes));
    return yes;
}

fn expect(r: *Reader, id: u8) !void {
    if (!try has(r, id)) return error.Damaged;
}

// highest bit first, bits past the end are 0
fn bit(bits: []const u8, i: usize) bool {
    return i / 8 < bits.len and bits[i / 8] << @intCast(i % 8) & 0x80 != 0;
}

// the first byte starts with a 1 for every byte that follows, its other bits are the highest ones
fn number(r: *Reader) !usize {
    const first = try r.takeByte();
    const more: u6 = @clz(~first);
    var v: u64 = 0;
    for (try r.take(more), 0..) |b, i| v |= @as(u64, b) << @intCast(8 * i);
    if (more < 7) v |= @as(u64, first & @as(u8, 0x7f) >> @intCast(more)) << 8 * more;
    // far more than a file can hold, and sums of a few numbers can't overflow
    return if (v < 1 << 48) @intCast(v) else error.Damaged;
}

// checksums of a list where some can be missing
const Sums = struct {
    all: bool = false,
    known: []const u8 = "", // one bit per checksum
    values: Reader = .fixed(""),
    i: usize = 0,

    fn read(r: *Reader, n: usize) !Sums {
        var s: Sums = .{ .all = try r.takeByte() != 0 };
        if (!s.all) s.known = try r.take((n + 7) / 8);
        s.values = r.*;
        var skip = s;
        for (0..n) |_| _ = try skip.next();
        r.* = skip.values;
        return s;
    }

    fn next(s: *Sums) !?u32 {
        defer s.i += 1;
        return if (s.all or bit(s.known, s.i)) try s.values.takeInt(u32, .little) else null;
    }
};

// where the compressed data is, as one list per kind of information
const Streams = struct {
    at: usize = 0,
    packs: Reader = .fixed(""), // sizes of the compressed parts
    folders: Reader = .fixed(""),
    sizes: Reader = .fixed(""), // what every coder of every folder gives
    folder_sums: Sums = .{},
    files: ?Reader = null, // number of files in every folder, one when missing
    file_sizes: Reader = .fixed(""), // without the last of a folder
    file_sums: Sums = .{}, // of the files whose folder has none

    fn read(r: *Reader) !Streams {
        var s: Streams = .{};
        try expect(r, 6);
        s.at = try number(r);
        const packs = try number(r);
        try expect(r, 9);
        s.packs = r.*;
        for (0..packs) |_| _ = try number(r);
        if (try has(r, 0xa)) _ = try Sums.read(r, packs);
        try expect(r, 0);

        try expect(r, 7);
        try expect(r, 0xb);
        const folders = try number(r);
        try expect(r, 0);
        s.folders = r.*;
        var sizes: usize = 0;
        for (0..folders) |_| sizes +|= (try Folder.read(r)).outs;
        try expect(r, 0xc);
        s.sizes = r.*;
        for (0..sizes) |_| _ = try number(r);
        if (try has(r, 0xa)) s.folder_sums = try .read(r, folders);
        try expect(r, 0);

        if (try has(r, 8)) {
            if (try has(r, 0xd)) {
                s.files = r.*;
                for (0..folders) |_| _ = try number(r);
            }
            var lists = s;
            var inner: usize = 0;
            var sums: usize = 0;
            for (0..folders) |_| {
                const folder = try lists.next();
                inner +|= folder.files -| 1;
                if (folder.sum == null) sums +|= folder.files;
            }
            if (try has(r, 9)) {
                s.file_sizes = r.*;
                for (0..inner) |_| _ = try number(r);
            }
            if (try has(r, 0xa)) s.file_sums = try .read(r, sums);
            try expect(r, 0);
        }
        try expect(r, 0);
        return s;
    }

    fn next(s: *Streams) !Folder {
        var f: Folder = try .read(&s.folders);
        f.at = s.at;
        for (0..f.packs) |_| {
            f.packed_size = try number(&s.packs);
            s.at +|= f.packed_size;
        }
        for (0..f.outs) |i| {
            const size = try number(&s.sizes);
            if (i == f.last) f.size = size;
        }
        f.sum = try s.folder_sums.next();
        if (s.files) |*files| f.files = try number(files);
        // it only stands for a file that is alone
        if (f.files != 1) f.sum = null;
        return f;
    }
};

const Coder = struct { id: u64 = 0, props: []const u8 = "" };

// files compressed together by a chain of coders
const Folder = struct {
    coders: [4]Coder = undefined, // the first one reads the archive, the last one gives the files
    len: usize = 0, // 0 when the coders aren't a chain
    outs: usize = 0,
    last: usize = 0, // the output that gives the files
    packs: usize = 0,
    at: usize = 0,
    packed_size: usize = 0,
    size: usize = 0,
    sum: ?u32 = null,
    files: usize = 0,

    fn read(r: *Reader) !Folder {
        var f: Folder = .{ .files = 1 };
        var coders: [32]Coder = @splat(.{});
        const n = try number(r);
        if (n > coders.len) return error.Damaged;
        var ins: usize = 0;
        for (coders[0..n]) |*coder| {
            const flags = try r.takeByte();
            for (try r.take(flags & 15)) |b| coder.id = coder.id << 8 | b;
            ins += if (flags & 0x10 != 0) try number(r) else 1;
            f.outs += if (flags & 0x10 != 0) try number(r) else 1;
            if (flags & 0x20 != 0) coder.props = try r.take(try number(r));
        }
        if (f.outs == 0 or ins < f.outs or ins > coders.len) return error.Damaged;

        // every output but one feeds the input of another coder
        var next: [coders.len]u5 = @splat(0);
        var fed: u32 = 0;
        var used: u32 = 0;
        for (1..f.outs) |_| {
            const in = std.math.cast(u5, try number(r)) orelse return error.Damaged;
            const out = std.math.cast(u5, try number(r)) orelse return error.Damaged;
            next[out] = in;
            fed |= @as(u32, 1) << in;
            used |= @as(u32, 1) << out;
        }
        f.last = @ctz(~used);
        if (n <= f.coders.len and n == ins and n == f.outs) {
            f.len = n;
            var i: usize = @ctz(~fed);
            for (f.coders[0..n]) |*coder| {
                coder.* = coders[i];
                i = next[i];
            }
        }
        f.packs = ins - f.outs + 1;
        if (f.packs > 1) for (0..f.packs) |_| {
            _ = try number(r);
        };
        return f;
    }

    // gives the first `size` bytes
    fn unpack(f: *const Folder, gpa: Allocator, body: []const u8, size: usize) ![]u8 {
        if (f.len == 0) return error.Unsupported;
        if (size > 8 * limit) return error.TooBig;
        const in = try part(body, f.at, f.packed_size);
        const out = try gpa.alloc(u8, size);
        errdefer gpa.free(out);
        switch (f.coders[0].id) {
            0 => @memcpy(out, try part(in, 0, size)),
            0x030101 => try lzma.decode(f.coders[0].props, in, out),
            0x21 => try lzma.decode2(in, out),
            else => return error.Unsupported,
        }
        for (f.coders[1..f.len]) |coder| switch (coder.id) {
            3 => try delta(coder.props, out),
            4, 0x03030103 => x86(out),
            else => return error.Unsupported,
        };
        return out;
    }
};

fn delta(props: []const u8, data: []u8) !void {
    if (props.len == 0) return error.Damaged;
    const step = @as(usize, props[0]) + 1;
    for (@min(step, data.len)..data.len) |i| data[i] +%= data[i - step];
}

// makes the call and jump targets of x86 code relative again, adapted from Bra86.c
// of the LZMA SDK by Igor Pavlov (public domain)
fn x86(data: []u8) void {
    var mask: u32 = 0; // which of the last 3 bytes were an opcode left as it was
    var i: usize = 0;
    while (i + 5 <= data.len) : (i += 1) {
        const seen = mask;
        mask >>= 1;
        if (data[i] & 0xfe != 0xe8) continue;
        mask |= 4;
        if (seen == 3 or seen > 4) continue;
        if (seen != 0 and isSign(data[i + 1 + seen / 2])) continue;
        const target = data[i + 1 ..][0..4];
        var v = std.mem.readInt(u32, target, .little) +% (1 << 24);
        if (v >> 25 != 0) continue;
        const after: u32 = @intCast(i + 5);
        v -%= after;
        const shift: u5 = @intCast(seen / 2 * 8);
        if (seen != 0 and isSign(@truncate(v >> shift))) v = (v ^ ((@as(u32, 0x100) << shift) - 1)) -% after;
        std.mem.writeInt(u32, target, (v & 0x1ffffff) -% (1 << 24), .little);
        mask = 0;
        i += 4;
    }
}

fn isSign(b: u8) bool {
    return b == 0 or b == 0xff;
}

const testing = std.testing;
const sample = @import("rom.zig").sample;
const decode = @import("rom.zig").decode;

const archives = struct {
    // zip -9, a text and game.md
    const zipped = decode("UEsDBAoAAgAAADuAml3dtV/OFwAAABcAAAAHAAAAdC9hLnR4dERyb3AgZ2FtZS5tZCBvbiB0aW55bWQKUEsDBBQAAgAIADuAml3X8QV0vAEAAAAI" ++
        "AAAJAAAAdC9nYW1lLm1kXcq5T9NhAMZxihyCpRRasZZSoVSppUJRLAWKCEopVwGtUDk88Vbk8gAVFhG5E5ISCAkJgURDwoCLDiYEhy6Gjc2N6e3i" ++
        "5B/gG4Zf4PtsnzxfEaWKOjih2rfKV1NbV9/gbxTR0lXeasVH4Bg4Fo6D4+GjcAKcCB+D1XASrIGTYa306Kexz+MTk1PTM7MiRTo0v6D8qeh1sB4+" ++
        "DqfBJ2ADfBI2wumwCc6AzfApOFM6Ua3RpurTDEaTWWRJ2x35ym9Bnw1b4dPwGTgHtsFnYTucCzvgc3AenA87pWfnQgtLyytrX9Y3RIH01q+w8p9H" ++
        "fwEuhC/CLrgIdsPFcAlcCnvgMvgSXA5fltYbTJlWm8NZ6PaICulAsFP5K9Ffga/CVbAXroZ9cA1cC9fB9XAD7Icb4SbpxeXVrxvfvv/cDv8WzdKR" ++
        "v/+U/xr663AAvgG3wK1wEL4Jt8HtcAfcCd+Cb8N3pM1Wu9PlqfT5A23irvTwx0nlv4f+PtwFP4Afwo/gx/AT+Cn8DH4Ov4C74Zdwj/Tq+uaPrfDO" ++
        "7p+9iOiV1hktyt+Hvh8egF/Br+E38Ft4EB6C38Hv4Q/wMDxy2P8BUEsBAh4DCgACAAAAO4CaXd21X84XAAAAFwAAAAcAAAAAAAAAAQAAAKSBAAAA" ++
        "AHQvYS50eHRQSwECHgMUAAIACAA7gJpd1/EFdLwBAAAACAAACQAAAAAAAAAAAAAApIE8AAAAdC9nYW1lLm1kUEsFBgAAAAACAAIAbAAAAB8CAAAA" ++
        "AA==");
    // zip -0, a text longer than the file named like a game
    const stored = decode("UEsDBAoAAAAAADuAml37IbM4GwAAABsAAAAJAAAAbm90ZXMudHh0bG9uZ2VyIHRoYW4gdGhlIGdhbWUgaXRzZWxmUEsDBAoAAAAAADuAml3Cl+iw" ++
        "CQAAAAkAAAAFAAAAYi5CSU50aW55IGdhbWVQSwECHgMKAAAAAAA7gJpd+yGzOBsAAAAbAAAACQAAAAAAAAAAAAAApIEAAAAAbm90ZXMudHh0UEsB" ++
        "Ah4DCgAAAAAAO4CaXcKX6LAJAAAACQAAAAUAAAAAAAAAAAAAAKSBQgAAAGIuQklOUEsFBgAAAAACAAIAagAAAG4AAAAAAA==");
    // gzip -9
    const gzipped = decode("H4sICOLWL2sCA2dhbWUubWQAXcq5T9NhAMZxihyCpRRasZZSoVSppUJRLAWKCEopVwGtUDk88Vbk8gAVFhG5E5ISCAkJgURDwoCLDiYEhy6Gjc2N" ++
        "6e3i5B/gG4Zf4PtsnzxfEaWKOjih2rfKV1NbV9/gbxTR0lXeasVH4Bg4Fo6D4+GjcAKcCB+D1XASrIGTYa306Kexz+MTk1PTM7MiRTo0v6D8qeh1" ++
        "sB4+DqfBJ2ADfBI2wumwCc6AzfApOFM6Ua3RpurTDEaTWWRJ2x35ym9Bnw1b4dPwGTgHtsFnYTucCzvgc3AenA87pWfnQgtLyytrX9Y3RIH01q+w" ++
        "8p9HfwEuhC/CLrgIdsPFcAlcCnvgMvgSXA5fltYbTJlWm8NZ6PaICulAsFP5K9Ffga/CVbAXroZ9cA1cC9fB9XAD7Icb4SbpxeXVrxvfvv/cDv8W" ++
        "zdKRv/+U/xr663AAvgG3wK1wEL4Jt8HtcAfcCd+Cb8N3pM1Wu9PlqfT5A23irvTwx0nlv4f+PtwFP4Afwo/gx/AT+Cn8DH4Ov4C74Zdwj/Tq+uaP" ++
        "rfDO7p+9iOiV1hktyt+Hvh8egF/Br+E38Ft4EB6C38Hv4Q/wMDxy2P8B1/EFdAAIAAA=");
    // 7zz 26, a text and game.md in LZMA2
    const lzma2 = decode("N3q8ryccAATJ3PapogEAAAAAAAAhAAAAAAAAAD8wSYzgCBYBQF0AIhyJ5zEbNKNLO90tZQLwAH9Ct4WEABDQxD2OBsDrOUGI87IV8SuR6y/XPSYO" ++
        "tuyIoei31KhupblqsNZ9yvkvjIEIijL+uuBDsHdaFEgjDzdJAhY/HI5CAfRWwHYkx1eiVA0V5Fc+1x99gZWIb3514xRa1ifoyX618ayC+BTJ8GiA" ++
        "w6UJ76TLhlIeWaddTflUHV+orysSSxHFJWD7+O2njRl98Tu7eFKH6XNYqh0BIZWZL/LpyMi7TjTBjlYE2holgBdEoKmyjDfzQDhGmMRqsgKUZ2bd" ++
        "WKg/xSqDOk+VcJObZE8jLUlXtsJNW6ZBKAf7fpCRC02PyMEPp6z9W/6dcjmprHYFZxw9AeEse/cbA8ERKb+o0JABn4I1xp03WN6tXCtFjHwAc4Hl" ++
        "XH5ptk7dOvG4o3qcVVxAZJYQdGfDhwAAAACBMweuD9U5akMXJNP+s3AYgUAefQ3TnxZQkuiTMPrUg/u574QfaXHNWgXNwj6a4AncvvgujQJ64SWv" ++
        "01cHnBUor9I3WlpHyZfsFJ3cqk2YE9JPf6gv1OcAFwaBSAEJWgAHCwEAASMDAQEFXQAQAAAMYgoBiN+Z/wAA");
    // p7zip 17, the same with LZMA and the x86 filter
    const filtered = decode("N3q8ryccAAQZA/PDzAEAAAAAAAAhAAAAAAAAAEW2RMEAIhyJ5zEbNKNLO90tZQLwAH9Ct4WEABDQxD7iEsDrOVyIeenrYVGFTcuyXTPDw++nWmMe" ++
        "RdlYwD/Sd+9/qWNPVC9H1iBwJC4g/pmsyOUwG7T1JrZM2a/mFOuBAwZb/Gg1R9PF5SsahmeoPZ+U5BaUR/6oqW91E8rgmt3Dz9YHdvOj16XbysUV" ++
        "1XZOe+VAu8HGkKf46ZzS8hu+kWZQyu2cGuw2hq/3/dJ8Rne9uLXIqoH7gELwcP3y/rAk2OzphgJ7zdwC22/C7ECSs3bv9TNSXLq895Mrz+HOHV1I" ++
        "cUZT8+IWllxqgirFeJAGCfk8EfdJAylZKesXpUM+o3j/lOHnyFiOrJTi26uzFKHQnjqy1TGWAykrBPiJ27cLPdjbMlqasA1S8q2Y6MUWCuU6YS/6" ++
        "uh4slWgVvw1X4s0QPJEXWj+on6qGEfREHihZQ9/sBs9hUfRUDDLRGMZ4e1tUGLjNafUG7g8wAAAAgTMHrg/VOhoe1yTRz+P+azk5vFj0d8h2hz7n" ++
        "7228vSrtX7k9yuLeyP/5e7X5n0SEkzsNaOEkzpWtgro2rgcbNCt4IRQRoKOKMYT/qklGE+wRcTkn7ANYicYZ0Et5iU/TqgqJFwaBZwEJZQAHCwEA" ++
        "ASMDAQEFXQAQAAAMcgoB+ZI28QAA");
};

test "archives of other programs give the game" {
    for ([_][]const u8{ &archives.zipped, &archives.gzipped, &archives.lzma2, &archives.filtered }) |file| {
        const game = (try unpack(testing.allocator, file)).?;
        defer testing.allocator.free(game);
        try testing.expectEqualSlices(u8, &sample(), game);
    }
    const game = (try unpack(testing.allocator, &archives.stored)).?;
    defer testing.allocator.free(game);
    try testing.expectEqualStrings("tiny game", game);
    try testing.expectEqual(null, try unpack(testing.allocator, &sample()));
}

test "a damaged or cut archive never gives a damaged game" {
    inline for (.{ archives.zipped, archives.gzipped, archives.lzma2, archives.filtered }) |file| {
        for (0..file.len) |i| {
            var bad = file;
            bad[i] ^= @as(u8, 1) << @intCast(i % 8);
            for ([_][]const u8{ &bad, file[0..i] }) |data| {
                const game = unpack(testing.allocator, data) catch continue orelse continue;
                defer testing.allocator.free(game);
                // the damage can be in the name of the game, then the text is taken
                if (game.len > 100) try testing.expectEqualSlices(u8, &sample(), game);
            }
        }
    }
}
