const std = @import("std");

pub const Annot = struct {
    kind: Kind,
    path: []const u8,
    line: usize,
    extra: []const u8,
};

pub const Kind = enum {
    move,
    consumes,
    borrows,
    unsafe_,
};

/// Fixed-size annotation list (max 64 annotations)
pub const MAX_ANNOTS = 64;

/// Maximum number of lines parsed per file. Longer files are truncated
/// and `parseAnnotations` reports the truncation on stderr.
pub const MAX_LINES = 65536;

pub const AnnotList = struct {
    items: [MAX_ANNOTS]Annot,
    len: usize,

    pub fn init() AnnotList {
        return .{ .items = undefined, .len = 0 };
    }

    pub fn append(self: *AnnotList, a: Annot) void {
        if (self.len < MAX_ANNOTS) {
            self.items[self.len] = a;
            self.len += 1;
        }
    }
};

/// Parse `/// @move`, `/// @consumes(...)`, `/// @borrows ...` and
/// `/// @unsafe` doc-comment annotations from source content.
///
/// Supported forms:
///   /// @move TypeName
///   /// @move
///   /// @consumes(self)
///   /// @borrows buf
pub fn parseAnnotations(content: []const u8) AnnotList {
    var result = AnnotList.init();

    var lines: [MAX_LINES][]const u8 = undefined;
    var line_count: usize = 0;

    var it = std.mem.splitScalar(u8, content, '\n');
    while (it.next()) |line| {
        if (line_count < lines.len) {
            lines[line_count] = line;
        }
        line_count += 1;
    }
    if (line_count > lines.len) {
        std.debug.print("[annotations] warning: file exceeds {d} lines, parsing first {d} only\n", .{ MAX_LINES, MAX_LINES });
    }

    var line_idx: usize = 0;
    while (line_idx < @min(line_count, lines.len)) : (line_idx += 1) {
        const line = std.mem.trimStart(u8, lines[line_idx], " \t\r");
        if (!std.mem.startsWith(u8, line, "///")) continue;

        const at_pos = std.mem.indexOfScalar(u8, line[3..], '@') orelse continue;
        const rest = line[3 + at_pos + 1 ..];

        // Keyword runs until whitespace or '('.
        var kw_end: usize = 0;
        while (kw_end < rest.len and !std.ascii.isWhitespace(rest[kw_end]) and rest[kw_end] != '(') : (kw_end += 1) {}
        const keyword = rest[0..kw_end];

        var kind: Kind = undefined;
        if (std.mem.eql(u8, keyword, "move")) {
            kind = .move;
        } else if (std.mem.eql(u8, keyword, "consumes")) {
            kind = .consumes;
        } else if (std.mem.eql(u8, keyword, "borrows")) {
            kind = .borrows;
        } else if (std.mem.eql(u8, keyword, "unsafe")) {
            kind = .unsafe_;
        } else continue;

        // Parameter: parenthesized `(self)` or the remainder of the line.
        var param = std.mem.trim(u8, rest[kw_end..], " \t\r");
        if (param.len >= 2 and param[0] == '(') {
            if (std.mem.indexOfScalar(u8, param, ')')) |close| {
                param = std.mem.trim(u8, param[1..close], " \t\r");
            }
        }

        // Split parameter into path and extra (first whitespace run).
        var path = param;
        var extra: []const u8 = "";
        if (std.mem.indexOfAny(u8, param, " \t")) |space| {
            path = param[0..space];
            extra = std.mem.trimStart(u8, param[space + 1 ..], " \t");
        }

        result.append(.{ .kind = kind, .path = path, .line = line_idx + 1, .extra = extra });
    }

    return result;
}

pub fn main() void {
    const sample = "/// @move Test\n/// @consumes(self)\n/// @borrows buf\npub const Test = struct {};\n";
    const ann = parseAnnotations(sample);
    std.debug.print("Found {d} items:\n", .{ann.len});
    for (ann.items[0..ann.len]) |a| {
        std.debug.print("  kind={s} path={s} line={d} extra={s}\n", .{ @tagName(a.kind), a.path, a.line, a.extra });
    }
}
