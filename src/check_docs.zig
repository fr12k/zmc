const std = @import("std");

pub fn hasDocComment(line: []const u8) bool {
    if (line.len == 0) return false;
    const trimmed = std.mem.trimStart(u8, line, " \t");
    if (trimmed.len >= 3) {
        if (trimmed[0] == '/' and trimmed[1] == '/' and trimmed[2] == '/') return true;
        if (trimmed[0] == '/' and trimmed[1] == '*' and trimmed[2] == '*') return true;
    }
    return false;
}

fn isPublicDeclaration(line: []const u8) bool {
    if (line.len == 0) return false;
    const t = std.mem.trimStart(u8, line, " \t");
    if (t.len < 4) return false;
    if (t[0] != 'p' or t[1] != 'u' or t[2] != 'b' or t[3] != ' ') return false;
    if (t.len >= 6) {
        if (t[4] == 'f' and t[5] == 'n') return true;
        if (t[4] == 'c') {
            if (t.len >= 9 and t[5] == 'o' and t[6] == 'n' and t[7] == 's' and t[8] == 't') return true;
        }
    }
    return true;
}

fn parseLines(source: []const u8) [1024][]const u8 {
    var lines: [1024][]const u8 = undefined;
    var line_count: usize = 0;
    var start: usize = 0;

    for (source, 0..) |c, idx| {
        if (c == '\n') {
            const end = idx;
            if (end > start) {
                if (line_count < lines.len) {
                    lines[line_count] = source[start..end];
                }
                line_count += 1;
            }
            start = idx + 1;
        }
    }
    if (start < source.len) {
        if (line_count < lines.len) {
            lines[line_count] = source[start..source.len];
        }
        line_count += 1;
    }
    return lines;
}

pub fn checkFile(source: []const u8, path: []const u8) !void {
    const lines = parseLines(source);
    const line_count: usize = lines.len;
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
                const prev_trimmed = std.mem.trimStart(u8, prev_line, " \t");
                if (prev_trimmed.len > 0 and prev_trimmed[0] == 'p' and prev_trimmed[1] == 'u' and prev_trimmed[2] == 'b') {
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
