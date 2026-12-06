const std = @import("std");

/// Represents a variable's state in the borrow checker
pub const VarState = struct {
    name: []const u8,
    line: usize,
    consumed: bool = false,
    moved_to: []const u8 = "",
    is_move: bool = false,
    /// True when the value is released on SOME control-flow paths only
    /// (e.g. inside an `if` branch without a matching `else`). Mirrors the
    /// "maybe-uninitialized" dataflow result in Rust's NLL borrow checker.
    conditional: bool = false,
    /// True when the value's type has no consuming method (no
    /// deinit/destroy/close/free in the same file), so the "leak" check
    /// cannot apply — the value is plain data, not an owned resource.
    no_consumer: bool = false,
};

/// Tracks variable states across lines (basic blocks)
pub const StateTracker = struct {
    states: [1024]VarState = undefined,
    len: usize = 0,

    pub fn init() !StateTracker {
        const tracker = StateTracker{};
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

    /// Mutable access to a variable's state (for branch join updates).
    pub fn getPtr(self: *StateTracker, name: []const u8) ?*VarState {
        for (self.states[0..self.len]) |*s| {
            if (std.mem.eql(u8, s.name, name)) {
                return s;
            }
        }
        return null;
    }

    /// Remove a variable from tracking (used when rolling back a
    /// conditionally-added variable at the end of an `if`/`else` branch).
    pub fn remove(self: *StateTracker, name: []const u8) void {
        var i: usize = 0;
        while (i < self.len) : (i += 1) {
            if (std.mem.eql(u8, self.states[i].name, name)) {
                self.states[i] = self.states[self.len - 1];
                self.len -= 1;
                return;
            }
        }
    }

    pub fn set(self: *StateTracker, name: []const u8, consumed: bool, moved_to: []const u8) void {
        for (self.states[0..self.len]) |*s| {
            if (std.mem.eql(u8, s.name, name)) {
                s.consumed = consumed;
                s.moved_to = moved_to;
                break;
            }
        }
    }

    /// Redeclaration / capture binding (`const x = ...`, `var x = ...`,
    /// `|x|`) shadows any previous binding of the same name: reset it to a
    /// fresh, unconsumed state. Fixes switch-prong `|v|` collisions and
    /// loop-local `const` redeclarations flagged as double-consume.
    pub fn reset(self: *StateTracker, name: []const u8, line: usize) void {
        for (self.states[0..self.len]) |*s| {
            if (std.mem.eql(u8, s.name, name)) {
                s.consumed = false;
                s.moved_to = "";
                s.line = line;
                s.conditional = false;
                s.no_consumer = false;
                break;
            }
        }
    }

    /// Reassign a variable: clears consumed state and any move target,
    /// giving it a fresh definition at `line`.
    pub fn reassign(self: *StateTracker, name: []const u8, line: usize) void {
        for (self.states[0..self.len]) |*s| {
            if (std.mem.eql(u8, s.name, name)) {
                s.consumed = false;
                s.moved_to = "";
                s.line = line;
                break;
            }
        }
    }
};

/// Check that a @move variable is consumed before scope exit.
///
/// Branch-aware results:
///  * `is_move && !consumed`  -> hard leak error (never released on any path)
///  * `is_move && conditional` -> warning: released only on some paths
///    (mirrors Rust's maybe-uninitialized reaching the end of a CFG merge)
pub fn checkResourceLeaks(tracker: *StateTracker) void {
    for (tracker.states[0..tracker.len]) |s| {
        if (s.is_move and !s.consumed and !s.no_consumer) {
            std.debug.print("[borrowck] error: unconsumed @move value '{s}' leaks at end of scope (line {d})\n", .{ s.name, s.line });
        } else if (s.is_move and s.consumed and s.conditional) {
            std.debug.print("[borrowck] warning: '{s}' is released only on some control-flow paths (may leak on others)\n", .{s.name});
        }
    }
}
