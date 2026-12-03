const std = @import("std");
const cfg = @import("cfg");

/// Analyzes data flow for a given source content.
/// 
/// Tracks variable definitions and uses across the source,
/// providing a foundation for data flow analysis and
/// detecting use-after-move / double-consumption issues.
pub fn analyzeDataFlow(content: []const u8) void {
    // Parse source into lines
    var lines: [1024][]const u8 = undefined;
    var line_count: usize = 0;
    var start: usize = 0;

    var idx: usize = 0;
    while (idx <= content.len) {
        if (idx == content.len or content[idx] == '\n') {
            if (line_count < lines.len) {
                lines[line_count] = content[start..idx];
            }
            line_count += 1;
            start = idx + 1;
            if (idx == content.len) break;
        }
        idx += 1;
    }

    // Build CFG and DataFlow using cfg module
    var flow_cfg = cfg.CFG.init();
    var data_flow = cfg.DataFlow.init();

    // Build basic blocks (simple approach: each function = 1 block for now)
    if (line_count > 0) {
        flow_cfg.addNode(0, line_count - 1);
    }

    // Track variable definitions and uses
    var var_count: usize = 0;
    for (lines[0..line_count]) |line| {
        // Look for variable declarations like `var x = ...`
        if (std.mem.indexOf(line, "var ") != null) {
            // Extract variable name (simple approach)
            var name_start: usize = 3; // skip "var "
            var name_end: usize = name_start;
            while (name_end < line.len and line[name_end] != ' ' and line[name_end] != '\n') {
                name_end += 1;
            }

            if (name_end > name_start) {
                var name: []const u8 = line[name_start..name_end];
                data_flow.addVar(name, line_count);
            }
        }
    }

    std.debug.print("[dataflow] analyzed {d} lines for variable flow\n", .{line_count});
}
