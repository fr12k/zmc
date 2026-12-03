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

pub fn parseAnnotations(content: []const u8) !std.ArrayList(Annot) {
    var annotations = std.ArrayList(Annot).init(std.heap.page_allocator);
    defer annotations.deinit();
    
    // Simple test: return empty list
    return annotations;
}

pub fn main() !void {
    const test = "/// @move Test\n";
    const ann = try parseAnnotations(test);
    std.debug.print("Found {} items\n", .{ann.items.len});
}
