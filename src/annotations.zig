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

pub fn parseAnnotations(content: []const u8) AnnotList {
    var result = AnnotList.init();
    defer result.deinit(std.heap.page_allocator);

    // Parse source into lines
    var lines: [1024][]const u8 = undefined;
    var line_count: usize = 0;
    var start: usize = 0;

    for (content, 0..) |c, idx| {
        if (c == '\n') {
            const end = idx;
            if (end > start) {
                if (line_count < 1024) {
                    lines[line_count] = content[start..end];
                }
                line_count += 1;
            }
            start = idx + 1;
        }
    }
    if (start < content.len) {
        if (line_count < 1024) {
            lines[line_count] = content[start..content.len];
        }
        line_count += 1;
    }

    var line_idx: usize = 0;
    while (line_idx < 1024) {
        if (line_idx >= line_count) break;
        const line = lines[line_idx];
        if (std.mem.startsWith(line, "///")) {
            const after = line[3..];
            const at_pos = std.mem.indexOf(after, '@');
            if (at_pos != -1) {
                const rest = after[at_pos + 1..];
                const paren_pos = std.mem.indexOf(rest, '(');
                if (paren_pos != -1) {
                    const after_open = rest[paren_pos + 1..];
                    const close_pos = std.mem.indexOf(after_open, ')');
                    if (close_pos != -1) {
                        const params = after_open[0..close_pos];
                        var first_token: []const u8 = params;
                        var space_pos: usize = std.mem.indexOf(first_token, ' ');
                        if (space_pos != -1) {
                            first_token = first_token[0..space_pos];
                        }

                        // Determine kind
                        var kind: Kind = .move;
                        if (std.mem.eql(u8, first_token, "consumes")) {
                            kind = .consumes;
                        }
                        else if (std.mem.eql(u8, first_token, "borrows")) {
                            kind = .borrows;
                        }
                        else if (std.mem.eql(u8, first_token, "unsafe")) {
                            kind = .unsafe_;
                        }

                        // Extract path and extras
                        var param_path: []const u8 = "";
                        var extra: []const u8 = "";
                        if (space_pos != -1) {
                            param_path = params[space_pos + 1..];
                            if (space_pos + 1 < params.len) {
                                extra = params[space_pos + 2..];
                            }
                        } else {
                            param_path = params[1..];
                        }

                        try result.append(.{ .kind = kind, .path = param_path, .line = line_idx + 1, .extra = extra });
                    }
                }
            }
        }
        line_idx += 1;
    }

    return annotations;
}

pub fn main() !void {
    const sample = "/// @move Test\n/// @consumes(self)\n/// @borrows buf\npub const Test = struct {};\n";
    var ann = try parseAnnotations(sample);
    defer annotations.deinit(std.heap.page_allocator);
    std.debug.print("Found {} items:\n", .{ann.items.len});
    var i: usize = 0;
    while (i < ann.len) : (i += 1) {
        const a = ann.items[i];
        std.debug.print("  kind={} path={} line={d} extra={}\n", .{ @typeName(@TypeOf(a.kind)), a.path, a.line, a.extra });
    }
}
