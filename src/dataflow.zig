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
        // Strip line comments: comment words are not code identifiers.
        var code = raw_line;
        if (std.mem.indexOf(u8, code, "//")) |cpos| {
            code = code[0..cpos];
        }
        const line = std.mem.trim(u8, code, " \t\r");
        if (line.len == 0) continue;

        // Variable definition: `var <name> = ...` / `const <name> = ...`.
        const maybe_def = defName(line);
        if (maybe_def) |name| {
            _ = data_flow.addVar(name, line_idx + 1);
        }

        // Identifier uses: any alphabetic word other than keywords.
        // Words on the def line itself are not uses (a definition is not a
        // use), and numeric literals are not identifiers.
        var word_start: usize = 0;
        var in_word = false;
        for (line, 0..) |c, i| {
            const is_ident = std.ascii.isAlphanumeric(c) or c == '_';
            if (is_ident and !in_word) {
                word_start = i;
                in_word = true;
            } else if (!is_ident and in_word) {
                const word = line[word_start..i];
                if (isIdentifierWord(word) and !isKeyword(word) and !isDefName(maybe_def, word)) {
                    data_flow.addUse(word, line_idx + 1);
                }
                in_word = false;
            }
        }
        if (in_word) {
            const word = line[word_start..];
            if (isIdentifierWord(word) and !isKeyword(word) and !isDefName(maybe_def, word)) {
                data_flow.addUse(word, line_idx + 1);
            }
        }
    }

    std.debug.print("[dataflow] analyzed {d} lines for variable flow\n", .{stored});

    // Def-use summary + unused-variable detection (no annotations needed).
    var unused: usize = 0;
    for (data_flow.vars[0..data_flow.var_count]) |v| {
        // Skip fields/types/keywords that aren't really locals: a var with
        // def_line==0 was only ever "used", never declared by var/const.
        if (v.def_line == 0) continue;
        if (v.use_count == 0) {
            std.debug.print("[dataflow] warning: variable '{s}' defined at line {d} is never used\n", .{ v.name, v.def_line });
            unused += 1;
        } else {
            std.debug.print("[dataflow]   var {s}: def={d} uses={d}\n", .{ v.name, v.def_line, v.use_count });
        }
    }
    if (unused > 0) {
        std.debug.print("[dataflow] {d} unused variable(s)\n", .{unused});
    }
}

/// True if `word` starts with a letter or underscore (not a digit).
fn isIdentifierWord(word: []const u8) bool {
    return word.len > 0 and (std.ascii.isAlphabetic(word[0]) or word[0] == '_');
}

fn isDefName(maybe_def: ?[]const u8, word: []const u8) bool {
    const def = maybe_def orelse return false;
    return std.mem.eql(u8, def, word);
}

/// Extract the variable name from a `var`/`const` declaration line, or null.
/// Only matches local declarations of the form `var <ident> = ...` /
/// `const <ident> = ...` — not `pub const`, function decls, or imports.
fn defName(line: []const u8) ?[]const u8 {
    const kw_len: usize = if (std.mem.startsWith(u8, line, "var "))
        4
    else if (std.mem.startsWith(u8, line, "const "))
        6
    else
        return null;

    var rest = line[kw_len..];
    var end: usize = 0;
    while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) : (end += 1) {}
    if (end == 0) return null;
    const name = rest[0..end];

    // Must start with a letter or underscore (not a digit).
    if (!std.ascii.isAlphabetic(name[0]) and name[0] != '_') return null;

    // Skip type annotations `: T = ...`.
    rest = std.mem.trim(u8, rest[end..], " \t");
    if (rest.len > 0 and rest[0] == ':') {
        rest = std.mem.trim(u8, rest[1..], " \t");
        const eq = std.mem.indexOfScalar(u8, rest, '=') orelse return null;
        rest = std.mem.trim(u8, rest[eq..], " \t");
    }
    // Require an initializer: `= ...`.
    if (rest.len == 0 or rest[0] != '=') return null;
    // Exclude `@import(...)` and function/lambda initializers — those
    // introduce names we don't want to track as simple locals.
    const rhs = std.mem.trim(u8, rest[1..], " \t");
    if (std.mem.startsWith(u8, rhs, "@import")) return null;
    if (std.mem.startsWith(u8, rhs, "fn ")) return null;

    return name;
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
