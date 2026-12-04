const std = @import("std");

/// True if the (trimmed) line is a documentation comment:
/// `/// ...` or `/** ... */` — but not a plain `//` comment.
pub fn hasDocComment(line: []const u8) bool {
    const t = trimLeft(line);
    if (std.mem.startsWith(u8, t, "///")) return true;
    if (std.mem.startsWith(u8, t, "/**")) return true;
    return false;
}

fn trimLeft(line: []const u8) []const u8 {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t' or line[i] == '\r')) : (i += 1) {}
    return line[i..];
}

fn isPublicDeclaration(line: []const u8) bool {
    const t = trimLeft(line);
    if (t.len < 4) return false;
    if (t[0] != 'p' or t[1] != 'u' or t[2] != 'b' or t[3] != ' ') return false;
    return true;
}

/// Split `source` into lines using a caller-provided allocator.
/// No fixed line cap — works on files of any size.
fn parseLines(allocator: std.mem.Allocator, source: []const u8) ![][]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(allocator);

    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |line| {
        try list.append(allocator, line);
    }
    return list.toOwnedSlice(allocator);
}

pub fn checkFile(source: []const u8, path: []const u8, allocator: std.mem.Allocator) !void {
    const lines = try parseLines(allocator, source);
    defer allocator.free(lines);
    const line_count = lines.len;
    var line_idx: usize = 0;

    while (line_idx < line_count) {
        const line = lines[line_idx];
        if (isPublicDeclaration(line)) {
            var has_doc = false;
            var check_idx: usize = line_idx;
            while (check_idx > 0) {
                check_idx -= 1;
                const prev_line = lines[check_idx];
                if (hasDocComment(prev_line)) {
                    has_doc = true;
                    break;
                }
                const t = trimLeft(prev_line);
                // Stop at blank lines, plain comments, or another pub decl:
                // only doc comments contiguous with the declaration count.
                if (t.len == 0) break;
                if (std.mem.startsWith(u8, t, "//")) break;
                if (std.mem.startsWith(u8, t, "pub ")) break;
            }
            if (!has_doc) {
                std.debug.print("{s}:{d}: public declaration missing documentation comment\n", .{ path, line_idx + 1 });
            }
        }
        line_idx += 1;
    }
}

pub fn main() !void {
    const test_source = "/// @move Test\npub const NoDoc = 5;";
    try checkFile(test_source, "test_source", std.heap.page_allocator);

    const good_source = "/// Test annotation\npub const Good = 5;";
    try checkFile(good_source, "good_source", std.heap.page_allocator);
}
