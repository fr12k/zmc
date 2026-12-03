const std = @import("std");

pub fn hasDocComment(line: []const u8) bool {
    var i: usize = 0;
    while (i < line.len) {
        if (line[i] == '/' and i + 1 < line.len and line[i + 1] == '/') return true;
        if (i + 2 < line.len and line[i + 1] == '*' and line[i + 2] == '*') return true;
        i += 1;
    }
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

fn parseLines(source: []const u8, lines: *[1024][]const u8) usize {
    var line_count: usize = 0;
    var start: usize = 0;

    var idx: usize = 0;
    while (idx <= source.len) {
        if (idx == source.len or source[idx] == '\n') {
            if (line_count < lines.len) {
                lines[line_count] = source[start..idx];
            }
            line_count += 1;
            start = idx + 1;
            if (idx == source.len) break;
        }
        idx += 1;
    }
    return line_count;
}

pub fn checkFile(source: []const u8, path: []const u8) !void {
    var lines: [1024][]const u8 = undefined;
    const line_count = parseLines(source, &lines);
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
                if (t.len > 0 and t[0] == 'p' and t[1] == 'u' and t[2] == 'b') {
                    break;
                }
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
    try checkFile(test_source, "test_source");

    const good_source = "/// Test annotation\npub const Good = 5;";
    try checkFile(good_source, "good_source");
}
