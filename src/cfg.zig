const std = @import("std");

/// Control Flow Graph - represents basic blocks and edges between them.
pub const CFG = struct {
    nodes: [1024]Node = undefined,
    edges: [1024]Edge = undefined,
    node_count: usize = 0,
    edge_count: usize = 0,

    /// A node in the CFG representing a basic block (range of lines).
    pub const Node = struct {
        start_line: usize,
        end_line: usize,
    };

    /// A directed edge between two CFG nodes.
    pub const Edge = struct {
        from: usize,
        to: usize,
    };

    pub fn init() CFG {
        return CFG{
            .nodes = undefined,
            .edges = undefined,
            .node_count = 0,
            .edge_count = 0,
        };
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
        if (idx < self.node_count) {
            return self.nodes[idx];
        }
        return null;
    }
};

/// Data Flow analysis - tracks variable definitions and uses across CFG blocks.
pub const DataFlow = struct {
    vars: [1024]VarInfo = undefined,
    var_count: usize = 0,

    /// Information about a single variable: definition line and use lines.
    pub const VarInfo = struct {
        name: []const u8,
        def_line: usize,
        use_lines: [1024]usize,
        use_count: usize = 0,
    };

    pub fn init() DataFlow {
        return DataFlow{
            .vars = undefined,
            .var_count = 0,
        };
    }

    /// Add a new variable definition. Returns false if the variable already exists.
    pub fn addVar(self: *DataFlow, name: []const u8, def_line: usize) bool {
        // Check if variable already tracked
        for (self.vars[0..self.var_count]) |v| {
            if (std.mem.eql(u8, v.name, name)) {
                return false;
            }
        }
        if (self.var_count < self.vars.len) {
            self.vars[self.var_count] = VarInfo{
                .name = name,
                .def_line = def_line,
                .use_lines = undefined,
                .use_count = 0,
            };
            self.var_count += 1;
            return true;
        }
        return false;
    }

    /// Record a use of a variable at a given line.
    pub fn addUse(self: *DataFlow, name: []const u8, use_line: usize) void {
        for (self.vars[0..self.var_count]) |*v| {
            if (std.mem.eql(u8, v.name, name)) {
                if (v.use_count < v.use_lines.len) {
                    v.use_lines[v.use_count] = use_line;
                    v.use_count += 1;
                }
                return;
            }
        }
        // Variable not yet tracked; add it with def_line = 0 (unknown def).
        if (self.var_count < self.vars.len) {
            self.vars[self.var_count] = VarInfo{
                .name = name,
                .def_line = 0,
                .use_lines = undefined,
                .use_count = 0,
            };
            self.var_count += 1;
        }
    }

    /// Find a variable by name. Returns its index or null.
    pub fn findVar(self: *DataFlow, name: []const u8) ?usize {
        for (self.vars[0..self.var_count], 0..) |v, i| {
            if (std.mem.eql(u8, v.name, name)) {
                return i;
            }
        }
        return null;
    }
};
