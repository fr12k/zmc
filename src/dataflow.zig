const std = @import("std");

/// Control Flow Graph - represents basic blocks and edges between them.
pub const CFG = struct {
    nodes: [1024]Node = undefined,
    edges: [1024]Edge = undefined,
    node_count: usize = 0,
    edge_count: usize = 0,

    pub const Node = struct {
        start_line: usize,
        end_line: usize,
    };

    pub const Edge = struct {
        from: usize,
        to: usize,
    };

    pub fn init() CFG {
        return CFG{ .nodes = undefined, .edges = undefined, .node_count = 0, .edge_count = 0 };
    }

    pub fn addNode(self: *CFG, start: usize, end: usize) void {
        if (self.node_count < self.nodes.len) {
            self.nodes[self.node_count] = Node{ .start_line = start, .end_line = end };
            self.node_count += 1;
        }
    }

    pub fn addEdge(self: *CFG, from: usize, to: usize) void {
        if (self.edge_count < self.edges.len) {
            self.edges[self.edge_count] = Edge{ .from = from, .to = to };
            self.edge_count += 1;
        }
    }

    pub fn getNode(self: *CFG, idx: usize) ?Node {
        if (idx < self.node_count) return self.nodes[idx];
        return null;
    }
};

/// Data Flow analysis - tracks variable definitions and uses across CFG blocks.
pub const DataFlow = struct {
    vars: [1024]VarInfo = undefined,
    var_count: usize = 0,

    pub const VarInfo = struct {
        name: []const u8,
        def_line: usize,
        use_lines: [1024]usize,
        use_count: usize = 0,
    };

    pub fn init() DataFlow {
        return DataFlow{ .vars = undefined, .var_count = 0 };
    }

    pub fn addVar(self: *DataFlow, name: []const u8, def_line: usize) bool {
        for (self.vars[0..self.var_count]) |v| {
            if (std.mem.eql(u8, v.name, name)) return false;
        }
        if (self.var_count < self.vars.len) {
            self.vars[self.var_count] = VarInfo{ .name = name, .def_line = def_line, .use_lines = undefined, .use_count = 0 };
            self.var_count += 1;
            return true;
        }
        return false;
    }

    pub fn addUse(self: *DataFlow, name: []const u8, use_line: usize) void {
        for (self.vars[0..self.var_count]) |v| {
            if (std.mem.eql(u8, v.name, name)) {
                if (v.use_count < v.use_lines.len) {
                    v.use_lines[v.use_count] = use_line;
                    v.use_count += 1;
                }
                return;
            }
        }
        if (self.var_count < self.vars.len) {
            self.vars[self.var_count] = VarInfo{ .name = name, .def_line = 0, .use_lines = undefined, .use_count = 0 };
            self.var_count += 1;
        }
    }

    pub fn findVar(self: *DataFlow, name: []const u8) ?usize {
        var i: usize = 0;
        while (i < self.var_count) {
            if (std.mem.eql(u8, self.vars[i].name, name)) return i;
            i += 1;
        }
        return null;
    }
};

/// Analyzes data flow for a given source content.
///
/// Tracks variable definitions and uses across the source,
/// providing a foundation for data flow analysis and
/// detecting use-after-move / double-consumption issues.
pub fn analyzeDataFlow(content: []const u8) void {
    var lines: [1024][]const u8 = undefined;
    var line_count: usize = 0;
    var start: usize = 0;

    var idx: usize = 0;
    while (true) {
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

    var flow_cfg = CFG.init();
    if (line_count > 0) {
        flow_cfg.addNode(0, line_count - 1);
    }

    var data_flow = DataFlow.init();

    for (lines[0..line_count]) |line| {
        if (std.mem.indexOf(u8, line, "var ") != null) {
            const name_start: usize = 3;
            var name_end: usize = name_start;
            while (name_end < line.len and line[name_end] != ' ' and line[name_end] != '\n') {
                name_end += 1;
            }

            if (name_end > name_start) {
                const name: []const u8 = line[name_start..name_end];
                _ = data_flow.addVar(name, 0);
            }
        }
    }

    std.debug.print("[dataflow] analyzed {d} lines for variable flow\n", .{line_count});
}

pub fn main() !void {
    const sample = "var x = 1;\nvar y = 2;\n";
    analyzeDataFlow(sample);
}
