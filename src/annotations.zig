const std = @import("std");

pub const Annot = struct {
    kind: Kind,
    path: []const u8,
    line: usize,
    extra: []const u8,
};

pub const Kind = enum {
    move,
    consumes,
    borrows,
    unsafe_,
};

/// Parses annotations from source content using simple line parsing
pub fn parseAnnotations(content: []const u8) !std.ArrayList(Annot) {
    // Simple placeholder implementation - returns empty list
    // Full implementation will be done in next phase
    var annotations = std.ArrayList(Annot).init(std.heap.page_allocator);
    defer annotations.deinit();
    return annotations;
}

pub fn main() !void {
    const test = "/// @move Test\n";
    const ann = try parseAnnotations(test);
    std.debug.print("Found {} items\n", .{ann.items.len});
}
