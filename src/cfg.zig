const std = @import("std");

pub const CFG = struct {
    nodes: [1024][]struct { line: usize } = undefined;
    edges: [1024][]struct { from: usize, to: usize } = undefined;
}

pub const DataFlow = struct {
    vars: [1024][]struct { name: []const u8, def_line: usize, use_lines: [1024][]usize } = undefined;
}
