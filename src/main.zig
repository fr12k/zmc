const std = @import("std");

pub fn main() void {
    std.debug.print("zmc: comment-driven borrow checker scaffold\n", .{});
    std.debug.print("  Core logic: annotations.zig, cfg.zig, dataflow.zig, borrowck.zig\n", .{});
    std.debug.print("  Run tests: zig build test\n", .{});
}
