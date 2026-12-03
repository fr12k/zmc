const std = @import("std");

/// Represents a variable's current state (consumed/moved)
pub const VarState = struct {
    name: []const u8,
    line: usize,
    consumed: bool = false,
};

/// Check if source has missing documentation on public declarations
pub fn checkFile(source: []const u8, path: []const u8) !void {
    // Simple placeholder - in full implementation parse lines and detect missing docs
    // For now return without errors since we can't easily do file parsing here
    std.debug.print("[borrowck] checkFile called for {s} at line {d}\n", .{path, 1});
}

pub fn main() !void {
    try checkFile(test_source, "test_source");
}
