const std = @import("std");

const cfg = @import("cfg.zig");

const CFG = cfg.CFG;
const DataFlow = cfg.DataFlow;

/// Analyzes data flow for a given source content.
///
/// Tracks variable definitions and uses across the source,
/// providing a foundation for data flow analysis and
/// detecting use-after-move / double-consumption issues.
pub fn analyzeDataFlow(content: []const u8, allocator: std.mem.Allocator) void {
    const max_lines = 65536;
    const lines = allocator.alloc([]const u8, max_lines) catch {
        std.debug.print("[dataflow] error: out of memory\n", .{});
        return;
    };
    defer allocator.free(lines);

    var line_count: usize = 0;
    var it = std.mem.splitScalar(u8, content, '\n');
    while (it.next()) |line| {
        if (line_count < lines.len) {
            lines[line_count] = line;
        }
        line_count += 1;
    }
    if (line_count > lines.len) {
        std.debug.print("[dataflow] warning: file exceeds {d} lines, analyzing first {d} only\n", .{ max_lines, max_lines });
    }
    const stored = @min(line_count, lines.len);

    // CFG/DataFlow are large fixed-size structures — keep them off the stack.
    const flow_cfg = allocator.create(CFG) catch {
        std.debug.print("[dataflow] error: out of memory\n", .{});
        return;
    };
    defer allocator.destroy(flow_cfg);
    flow_cfg.* = CFG.init();
    if (stored > 0) {
        flow_cfg.addNode(0, stored - 1);
    }

    const data_flow = allocator.create(DataFlow) catch {
        std.debug.print("[dataflow] error: out of memory\n", .{});
        return;
    };
    defer allocator.destroy(data_flow);
    data_flow.* = DataFlow.init();

    for (lines[0..stored], 0..) |raw_line, line_idx| {
        const line = std.mem.trim(u8, raw_line, " \t\r");

        // Variable definition: `var <name> = ...` / `const <name> = ...`.
        if (std.mem.indexOfAny(u8, line, "=:;") != null) {
            if (defName(line)) |name| {
                _ = data_flow.addVar(name, line_idx + 1);
            }
        }

        // Identifier uses: any word other than keywords / the def name itself.
        var word_start: usize = 0;
        var in_word = false;
        for (line, 0..) |c, i| {
            const is_ident = std.ascii.isAlphanumeric(c) or c == '_';
            if (is_ident and !in_word) {
                word_start = i;
                in_word = true;
            } else if (!is_ident and in_word) {
                const word = line[word_start..i];
                if (!isKeyword(word)) {
                    data_flow.addUse(word, line_idx + 1);
                }
                in_word = false;
            }
        }
        if (in_word) {
            const word = line[word_start..];
            if (!isKeyword(word)) {
                data_flow.addUse(word, line_idx + 1);
            }
        }
    }

    std.debug.print("[dataflow] analyzed {d} lines for variable flow\n", .{stored});
    for (data_flow.vars[0..data_flow.var_count]) |v| {
        std.debug.print("[dataflow]   var {s}: def={d} uses={d}\n", .{ v.name, v.def_line, v.use_count });
    }
}

/// Extract the variable name from a `var`/`const` declaration line, or null.
fn defName(line: []const u8) ?[]const u8 {
    const kw_len: usize = if (std.mem.startsWith(u8, line, "var "))
        4
    else if (std.mem.startsWith(u8, line, "const "))
        6
    else
        return null;

    const rest = line[kw_len..];
    var end: usize = 0;
    while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) : (end += 1) {}
    if (end == 0) return null;
    return rest[0..end];
}

fn isKeyword(word: []const u8) bool {
    const keywords = [_][]const u8{
        "var",    "const", "pub",   "fn",     "if",    "else",
        "while",  "for",   "return", "struct", "enum",  "comptime",
        "defer",  "try",   "catch",  "void",   "usize", "bool",
    };
    for (keywords) |kw| {
        if (std.mem.eql(u8, word, kw)) return true;
    }
    return false;
}

pub fn main() void {
    const sample = "var x = 1;\nvar y = x + 2;\n";
    analyzeDataFlow(sample, std.heap.page_allocator);
}
