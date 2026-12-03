const std = @import("std");

/// Represents a variable's state in the borrow checker
pub const VarState = struct {
    name: []const u8,
    line: usize,
    consumed: bool = false,
    moved_to: []const u8 = "",
    is_move: bool = false,
};

/// Tracks variable states across lines (basic blocks)
pub const StateTracker = struct {
    states: [1024]VarState = undefined,
    len: usize = 0,

    pub fn init() !StateTracker {
        var tracker = StateTracker{};
        return tracker;
    }

    pub fn add(self: *StateTracker, name: []const u8, line: usize, is_move: bool) void {
        if (self.len >= 1024) return;
        self.states[self.len] = .{ .name = name, .line = line, .consumed = false, .moved_to = "", .is_move = is_move };
        self.len += 1;
    }

    pub fn get(self: *StateTracker, name: []const u8) ?VarState {
        for (self.states[0..self.len]) |s| {
            if (std.mem.eql(u8, s.name, name)) {
                return s;
            }
        }
        return null;
    }

    pub fn set(self: *StateTracker, name: []const u8, consumed: bool, moved_to: []const u8) void {
        for (self.states[0..self.len]) |s| {
            if (std.mem.eql(u8, s.name, name)) {
                var updated = s;
                updated.consumed = consumed;
                updated.moved_to = moved_to;
                if (self.indexOf(name)) |idx| {
                    self.states[idx] = updated;
                }
                return;
            }
        }
    }

    fn indexOf(self: *StateTracker, name: []const u8) ?usize {
        for (self.states[0..self.len], 0..) |s, i| {
            if (std.mem.eql(u8, s.name, name)) return i;
        }
        return null;
    }
}
