// tinymd-mcp: the console without a window, driven by an agent over stdio
// one json-rpc message per line, stdout carries nothing else
const std = @import("std");
const core = @import("md");
const console = @import("console.zig");
const look = @import("look.zig");
const picture = @import("picture.zig");
const Value = std.json.Value;
const Stringify = std.json.Stringify;
const Writer = std.Io.Writer;

const server = .{ .name = "tinymd-mcp", .version = "0.0.1" };
// the first one has no handshake, the others open with `initialize`
const versions = [_][]const u8{ "2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
const capabilities = .{ .tools = struct {}{} };
const max_text = 12_000;

pub const Error = error{ Fail, OutOfMemory, WriteFailed };

pub const Reply = struct {
    arena: std.mem.Allocator, // freed after the reply
    text: Writer.Allocating,
    png: []const u8 = "",
    failed: bool = false,

    pub fn print(r: *Reply, comptime fmt: []const u8, args: anytype) Error!void {
        try r.text.writer.print(fmt, args);
    }

    // forgets what was written, the message becomes the whole reply
    pub fn fail(r: *Reply, comptime fmt: []const u8, args: anytype) Error {
        r.text.clearRetainingCapacity();
        r.png = "";
        r.failed = true;
        r.print(fmt, args) catch |e| return e;
        return error.Fail;
    }
};

// an address or a value: a json integer, or text for debug.expr.eval
pub const Expr = union(enum) {
    int: u32,
    text: []const u8,

    pub fn jsonParseFromValue(_: std.mem.Allocator, v: Value, _: std.json.ParseOptions) !Expr {
        return switch (v) {
            .integer => |i| .{ .int = std.math.cast(u32, i) orelse return error.UnexpectedToken },
            .string => |s| .{ .text = s },
            else => error.UnexpectedToken,
        };
    }

    pub fn get(e: Expr, r: *Reply, what: []const u8) Error!u32 {
        return switch (e) {
            .int => |i| i,
            .text => |t| core.debug.expr.eval(t) orelse return r.fail("{s}: can't evaluate \"{s}\" (syntax, unknown name or unreadable memory)", .{ what, t }),
        };
    }
};

const Tool = struct {
    name: []const u8,
    desc: []const u8,
    schema: []const u8,
    call: *const fn (Value, *Reply) Error!void,

    pub fn jsonStringify(t: Tool, j: anytype) !void {
        try j.write(.{ .name = t.name, .description = t.desc, .inputSchema = Schema{ .text = t.schema } });
    }
};

const Schema = struct {
    text: []const u8,

    // the literals span lines, a message can't
    pub fn jsonStringify(s: Schema, j: anytype) !void {
        try j.beginWriteRaw();
        var lines = std.mem.tokenizeScalar(u8, s.text, '\n');
        while (lines.next()) |line| try j.writer.writeAll(line);
        j.endWriteRaw();
    }
};

const Base64 = struct {
    bytes: []const u8,

    pub fn jsonStringify(b: Base64, j: anytype) !void {
        try j.beginWriteRaw();
        try j.writer.writeByte('"');
        try std.base64.standard.Encoder.encodeWriter(j.writer, b.bytes);
        try j.writer.writeByte('"');
        j.endWriteRaw();
    }
};

// `handler` is a fn (Args, *Reply) Error!void, its Args say how to parse the arguments
fn tool(comptime name: []const u8, comptime desc: []const u8, comptime schema: []const u8, comptime handler: anytype) Tool {
    return .{ .name = name, .desc = desc, .schema = schema, .call = struct {
        fn call(v: Value, r: *Reply) Error!void {
            const Args = @typeInfo(@TypeOf(handler)).@"fn".param_types[0].?;
            const args = std.json.parseFromValueLeaky(Args, r.arena, v, .{}) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return r.fail("bad arguments ({s}), expected: {s}", .{ @errorName(e), schema }),
            };
            return handler(args, r);
        }
    }.call };
}

const watch_schema =
    \\{"type":"object","properties":{
    \\"mode":{"enum":["r","w","rw"]},
    \\"addr":{"type":["string","integer"]},
    \\"end":{"type":["string","integer"]},
    \\"space":{"enum":["m68k","z80","vram","cram","vsram","vdp_reg"]}
    \\},"required":["mode","addr"],"additionalProperties":false}
;

const tools = [_]Tool{
    tool("load",
        \\Load a ROM (.bin .md .gen .smd) and power the console on. Forgets every state. symbols: an ELF, an nm / asm68k / vasm listing or SGDK's symbol.txt; its names then work in every expression and show in disassembly, traces and profiles. pad6 plugs 6-button pads (default 3-button).
    ,
        \\{"type":"object","properties":{
        \\"rom":{"type":"string"},
        \\"region":{"enum":["auto","jp","us","eu"]},
        \\"pad6":{"type":"boolean"},
        \\"symbols":{"type":"string"}
        \\},"required":["rom"],"additionalProperties":false}
    , console.load),
    tool("state",
        \\Save or restore the whole console. name = slot in memory (fast, 16 at most), path = file, the same format as the tinymd player's .state0 to .state9 files. action: save, load, list, drop (a slot), reset (power cycle; ROM patches stay). ROM bytes patched with write are not part of a state.
    ,
        \\{"type":"object","properties":{
        \\"action":{"enum":["save","load","list","drop","reset"]},
        \\"name":{"type":"string","minLength":1,"maxLength":32},
        \\"path":{"type":"string"}
        \\},"required":["action"],"additionalProperties":false}
    , console.state),
    tool("run",
        \\Run until a condition stops the console, or for at most frames frames (1 to 20000) when none does. No condition: runs exactly frames. pc: stop before that instruction runs. watch: stop after an access to addr..end (mode r, w or rw; space defaults to the 68000 bus, also z80, vram, cram, vsram, vdp_reg). when: stop when the expression is not 0; alone it is tested before every instruction of cpu, with pc or watch it is their extra condition. step: into, over or out of one instruction, or to the next vint or hint handler, or the next line. log: watches that never stop, each hit becomes a log line with its pc and value. alert: stop at the first bus mistake (unmapped access, write to ROM, bad DMA...). cpu (m68k default, z80) is the one pc, when and step talk about. The reply gives the stop reason, the frames and mclk it took, the position with a state hash, the registers and the new log lines (KLog text included).
    ,
        \\{"type":"object","properties":{
        \\"frames":{"type":"integer","minimum":1,"maximum":20000},
        \\"cpu":{"enum":["m68k","z80"]},
        \\"pc":{"type":["string","integer"]},
        \\"watch":
    ++ watch_schema ++
        \\,
        \\"when":{"type":"string","maxLength":63},
        \\"step":{"enum":["into","over","out","vint","hint","line"]},
        \\"log":{"type":"array","maxItems":8,"items":
    ++ watch_schema ++
        \\},
        \\"alert":{"type":"boolean"},
        \\"pad":{"type":"string"},
        \\"pad2":{"type":"string"}
        \\},"required":["frames"],"additionalProperties":false}
    , console.run),
    tool("inspect",
        \\Read the console, nothing changes. what: cpu (registers of both CPUs, position) | mem (space, addr, len up to 512 bytes, or any size to out as raw bytes) | disasm (cpu, addr default pc, len instructions up to 64) | stack (calls open on cpu, innermost first) | vdp (registers decoded, status, CRAM, VSRAM) | sprites (the sprite list as the VDP walks it) | log (bus mistakes and KLog text, len newest) | eval (text: an expression) | find (text: hex bytes, in ROM and RAM, from addr) | symbols (text: part of a name, or addr: the name there). space: m68k (default), z80, vram, cram, vsram, vdp_reg.
    ,
        \\{"type":"object","properties":{
        \\"what":{"enum":["cpu","mem","disasm","stack","vdp","sprites","log","eval","find","symbols"]},
        \\"cpu":{"enum":["m68k","z80"]},
        \\"space":{"enum":["m68k","z80","vram","cram","vsram","vdp_reg"]},
        \\"addr":{"type":["string","integer"]},
        \\"len":{"type":"integer","minimum":1},
        \\"text":{"type":"string"},
        \\"out":{"type":"string"}
        \\},"required":["what"],"additionalProperties":false}
    , look.inspect),
    tool("write",
        \\Patch memory (addr + hex, e.g. hex "4E71 4E71") or one 68000 register (reg among d0-d7 a0-a7 sp pc sr + value). space: m68k (default: ROM, cartridge RAM, work RAM, Z80 RAM at $A00000), z80, vram, cram, vsram. ROM patches last until the next load and are not undone by state load; the reply gives the old bytes of short patches.
    ,
        \\{"type":"object","properties":{
        \\"space":{"enum":["m68k","z80","vram","cram","vsram"]},
        \\"addr":{"type":["string","integer"]},
        \\"hex":{"type":"string"},
        \\"reg":{"type":"string"},
        \\"value":{"type":["string","integer"]}
        \\},"additionalProperties":false}
    , look.write),
    tool("screenshot",
        \\The picture as a PNG, plus a hash of its pixels to compare pictures without looking. Inside a frame (after a stop) the lines above line are already the new frame. hide: letters among a (plane A), b (plane B), w (window), s (sprites) to see the next frame without those layers; the console does not move. borders adds the overscan, scale 1 to 4 (default 2), out also writes the file.
    ,
        \\{"type":"object","properties":{
        \\"borders":{"type":"boolean"},
        \\"hide":{"type":"string"},
        \\"scale":{"type":"integer","minimum":1,"maximum":4},
        \\"out":{"type":"string"}
        \\},"additionalProperties":false}
    , picture.screenshot),
    tool("profile",
        \\Measure where the 68000's time goes over frames whole frames from here; the console advances by them. Functions are what a jsr or bsr enters, in ROM or RAM: own = cycles in their own code, total = with what they call (interrupts excluded), per frame. ranges count the cycles spent with pc between lo and hi whoever jumped there: use them for code no call enters (copied to RAM, jumped into), and split a range in up to 32 equal parts to find its hot spot. state load, then profile again: equal numbers mean an equal run.
    ,
        \\{"type":"object","properties":{
        \\"frames":{"type":"integer","minimum":1,"maximum":3600},
        \\"pad":{"type":"string"},
        \\"pad2":{"type":"string"},
        \\"top":{"type":"integer","minimum":1,"maximum":50},
        \\"sort":{"enum":["own","total","calls"]},
        \\"ranges":{"type":"array","items":{"type":"object","properties":{
        \\"lo":{"type":["string","integer"]},
        \\"hi":{"type":["string","integer"]},
        \\"split":{"type":"integer","minimum":1,"maximum":32}
        \\},"required":["lo","hi"],"additionalProperties":false}}
        \\},"required":["frames"],"additionalProperties":false}
    , console.profile),
    tool("trace",
        \\The last instructions a CPU ran before now (4096 kept), oldest first, loops folded, each with the registers it changed. count rows in the reply (40 by default, 200 at most); out gets all of them, unfolded, with every register on each line. cpu: m68k (default) or z80. The history restarts at load and state load.
    ,
        \\{"type":"object","properties":{
        \\"cpu":{"enum":["m68k","z80"]},
        \\"count":{"type":"integer","minimum":1,"maximum":200},
        \\"out":{"type":"string"}
        \\},"additionalProperties":false}
    , look.trace),
};

const instructions =
    \\Headless Sega Mega Drive emulator (tinymd core) to debug and measure games. Deterministic: the same state and the same arguments always give the same mclk and hash, so compare runs by those.
    \\Addresses and values are expressions in a string: $ or 0x hex, % binary, decimal, symbol names, registers (d0-d7 a0-a7 sp pc sr, z.hl z.a for the Z80), [addr].b .w .l reads memory, C operators. Example: "[player_x].w > $40 && d0.b == 3".
    \\Time: mclk is the master clock. 7 mclk = 1 68000 cycle, 15 mclk = 1 Z80 cycle, 3420 mclk = 1 line, an NTSC frame = 896040 mclk.
    \\Pad scripts: steps "<frames><buttons>" separated by spaces, buttons from UDLRABCSXYZM (S start, M mode). "30 2S 10 5RB" = nothing for 30 frames, Start for 2, nothing for 10, Right+B for 5. Nothing is held after the script or without one.
    \\Replies are short text. `out` (a file path) receives the full dump instead, read it with your own tools.
    \\Loop that works: load, run to the scene, state save, then run / profile / trace from that state as many times as needed. state load gives back the exact same machine.
;

var in_buf: [1 << 20]u8 = undefined;
var out_buf: [64 << 10]u8 = undefined;

pub fn main() !void {
    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();
    console.io = io;
    var in = std.Io.File.stdin().readerStreaming(io, &in_buf);
    var out = std.Io.File.stdout().writerStreaming(io, &out_buf);
    var arena: std.heap.ArenaAllocator = .init(console.gpa);
    while (in.interface.takeDelimiter('\n') catch |e| switch (e) {
        error.StreamTooLong => {
            std.debug.print("tinymd-mcp: request over 1 MiB\n", .{});
            std.process.exit(1);
        },
        else => return e,
    }) |line| {
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        try answer(&out.interface, arena.allocator(), line);
        try out.interface.flush();
        _ = arena.reset(.retain_capacity);
    }
}

const Method = enum { initialize, @"server/discover", ping, @"tools/list", @"tools/call" };

fn answer(w: *Writer, arena: std.mem.Allocator, line: []const u8) !void {
    const req = std.json.parseFromSliceLeaky(Value, arena, line, .{}) catch .null;
    if (req != .object) return fault(w, .null, -32700, "Parse error", null);
    const id = member(req, "id") orelse return; // a notification
    const params = member(req, "params");
    if (string(member(member(params, "_meta"), "io.modelcontextprotocol/protocolVersion"))) |v| {
        if (!known(&versions, v)) return fault(w, id, -32022, "Unsupported protocol version", .{ .requested = v });
    }
    const method = std.meta.stringToEnum(Method, string(member(req, "method")) orelse "") orelse
        return fault(w, id, -32601, "Method not found", null);
    switch (method) {
        .initialize => {
            const v = string(member(params, "protocolVersion")) orelse "";
            try result(w, id, .{
                .protocolVersion = if (known(versions[1..], v)) v else versions[1],
                .capabilities = capabilities,
                .serverInfo = server,
                .instructions = instructions,
            });
        },
        .@"server/discover" => try result(w, id, .{
            .supportedVersions = versions,
            .capabilities = capabilities,
            .instructions = instructions,
            .ttlMs = 3600000,
            .cacheScope = "public",
        }),
        .ping => try result(w, id, struct {}{}),
        .@"tools/list" => try result(w, id, .{ .tools = tools, .ttlMs = 3600000, .cacheScope = "public" }),
        .@"tools/call" => {
            const name = string(member(params, "name")) orelse "";
            const t = for (&tools) |*t| {
                if (std.mem.eql(u8, t.name, name)) break t;
            } else return fault(w, id, -32602, try std.fmt.allocPrint(arena, "Unknown tool: {s}", .{name}), null);
            var r: Reply = .{ .arena = arena, .text = .init(arena) };
            t.call(member(params, "arguments") orelse .{ .object = .empty }, &r) catch |e| switch (e) {
                error.Fail => {},
                else => @as(Error!void, r.fail("out of memory", .{})) catch {},
            };
            try cut(&r);
            // names in a rom are often not utf-8
            const text = .{ .type = "text", .text = try std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(r.text.written())}) };
            if (r.png.len == 0) return result(w, id, .{ .content = .{text}, .isError = r.failed });
            const image = .{ .type = "image", .data = Base64{ .bytes = r.png }, .mimeType = "image/png" };
            try result(w, id, .{ .content = .{ image, text }, .isError = r.failed });
        },
    }
}

fn cut(r: *Reply) Error!void {
    const text = r.text.written();
    if (text.len <= max_text) return;
    r.text.shrinkRetainingCapacity(std.mem.findScalarLast(u8, text[0..max_text], '\n') orelse max_text);
    try r.print("\n[cut at {d} bytes: narrow the request or pass out=<file>]", .{max_text});
}

fn member(v: ?Value, name: []const u8) ?Value {
    const o = v orelse return null;
    return if (o == .object) o.object.get(name) else null;
}

fn string(v: ?Value) ?[]const u8 {
    const s = v orelse return null;
    return if (s == .string) s.string else null;
}

fn known(list: []const []const u8, version: []const u8) bool {
    return for (list) |v| {
        if (std.mem.eql(u8, v, version)) break true;
    } else false;
}

// the fields of `body`, then the ones every result has
fn result(w: *Writer, id: Value, body: anytype) !void {
    var j: Stringify = .{ .writer = w };
    try j.beginObject();
    try j.objectField("jsonrpc");
    try j.write("2.0");
    try j.objectField("id");
    try j.write(id);
    try j.objectField("result");
    try j.beginObject();
    inline for (comptime std.meta.fieldNames(@TypeOf(body))) |name| {
        try j.objectField(name);
        try j.write(@field(body, name));
    }
    try j.objectField("resultType");
    try j.write("complete");
    try j.objectField("_meta");
    try j.write(.{ .@"io.modelcontextprotocol/serverInfo" = server });
    try j.endObject();
    try j.endObject();
    try w.writeByte('\n');
}

const Unsupported = struct { supported: []const []const u8 = &versions, requested: []const u8 };

fn fault(w: *Writer, id: Value, code: i32, message: []const u8, data: ?Unsupported) !void {
    try Stringify.value(.{
        .jsonrpc = "2.0",
        .id = id,
        .@"error" = .{ .code = code, .message = message, .data = data },
    }, .{ .emit_null_optional_fields = false }, w);
    try w.writeByte('\n');
}

test {
    _ = console;
    _ = look;
    _ = picture;
}

test "a long reply is cut at a line with a notice" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r: Reply = .{ .arena = arena.allocator(), .text = .init(arena.allocator()) };
    for (0..max_text / 10 - 1) |_| try r.print("123456789\n", .{});
    const kept = r.text.written().len - 1;
    try cut(&r);
    try std.testing.expectEqual(kept + 1, r.text.written().len);
    try r.print("a line across the limit\n", .{});
    try cut(&r);
    const notice = "\n[cut at 12000 bytes: narrow the request or pass out=<file>]";
    try std.testing.expectEqual(kept + notice.len, r.text.written().len);
    try std.testing.expect(std.mem.endsWith(u8, r.text.written(), "123456789" ++ notice));
}
