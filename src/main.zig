const std = @import("std");

const annotations = @import("annotations.zig");
const check_docs = @import("check_docs.zig");
const dataflow = @import("dataflow.zig");
const borrowck = @import("borrowck.zig");

pub fn main(init: std.process.Init.Minimal) !void {
    const raw_argv = init.args.vector;
    if (raw_argv.len < 2) {
        printUsage(std.mem.span(raw_argv[0]));
        return;
    }

    const command = std.mem.span(raw_argv[1]);
    const file_paths = raw_argv[2..];

    if (std.mem.eql(u8, command, "annotations")) {
        try runAnnotations(file_paths);
    } else if (std.mem.eql(u8, command, "check-docs")) {
        try runCheckDocs(file_paths);
    } else if (std.mem.eql(u8, command, "dataflow")) {
        try runDataflow(file_paths);
    } else if (std.mem.eql(u8, command, "borrowck")) {
        try runBorrowck(file_paths);
    } else if (std.mem.eql(u8, command, "all")) {
        try runAll(file_paths);
    } else if (std.mem.eql(u8, command, "help")) {
        printUsage(std.mem.span(raw_argv[0]));
    } else {
        std.debug.print("Unknown command: {s}\n", .{command});
        printUsage(std.mem.span(raw_argv[0]));
    }
}

/// True if the argument contains glob wildcard characters.
fn hasGlobChars(s: []const u8) bool {
    return std.mem.indexOfAny(u8, s, "*?[") != null;
}

/// Warn about unexpanded glob patterns (shell didn't expand them).
fn warnIfGlob(path: []const u8) void {
    if (hasGlobChars(path)) {
        std.debug.print("hint: '{s}' looks like a glob pattern — zmc does not expand globs itself; let your shell do it (e.g. zmc dataflow src/*.zig or use find/xargs)\n", .{path});
    }
}

fn printUsage(program_name: []const u8) void {
    std.debug.print("Usage: {s} <command> <file>...\n", .{program_name});
    std.debug.print("Note: <file> args are literal paths — glob expansion is done by your shell\n      (e.g. `{s} all src/*.zig`, or `find src -name '*.zig' | xargs {s} all`).\n", .{ program_name, program_name });
    std.debug.print("Commands:\n", .{});
    std.debug.print("  annotations <file>... Parse @move, @consumes, @borrows, @unsafe annotations\n", .{});
    std.debug.print("  check-docs <file>...  Check public declarations have documentation comments\n", .{});
    std.debug.print("  dataflow <file>...    Analyze data flow (variable def/use tracking)\n", .{});
    std.debug.print("  borrowck <file>...    Run borrow checker (resource leak detection)\n", .{});
    std.debug.print("  borrowck --conventional <file>...\n", .{});
    std.debug.print("                        Also treat conventional destructor names (deinit/destroy/close/free)\n", .{});
    std.debug.print("                        as consuming, without requiring @move/@consumes tags\n", .{});
    std.debug.print("  all <file>...         Run all analyses\n", .{});
    std.debug.print("  help                  Show this help\n", .{});
}

const MAX_FILE_SIZE = 64 * 1024 * 1024; // 64 MiB

fn readFile(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    var threaded: std.Io.Threaded = .init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| {
        std.debug.print("error: cannot open '{s}': {s}\n", .{ path, @errorName(err) });
        return err;
    };
    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var file_reader = file.readerStreaming(io, &buffer);
    return file_reader.interface.allocRemaining(allocator, .limited(MAX_FILE_SIZE)) catch |err| {
        if (err == error.StreamTooLong) {
            std.debug.print("error: file '{s}' exceeds {d} MiB limit\n", .{ path, MAX_FILE_SIZE / (1024 * 1024) });
        } else {
            std.debug.print("error: cannot read '{s}': {s}\n", .{ path, @errorName(err) });
        }
        return err;
    };
}

fn runAnnotations(file_paths: []const [*:0]const u8) !void {
    std.debug.print("=== Annotations Analysis ===\n", .{});
    for (file_paths) |raw_path| {
        const path = std.mem.span(raw_path);
        std.debug.print("\n--- {s} ---\n", .{path});
        const content = readFile(std.heap.page_allocator, path) catch {
            warnIfGlob(path);
            continue;
        };
        defer std.heap.page_allocator.free(content);
        const ann_list = annotations.parseAnnotations(content);
        std.debug.print("Found {d} annotations:\n", .{ann_list.len});
        for (ann_list.items[0..ann_list.len]) |a| {
            std.debug.print("  line {d}: @{s} {s} {s}\n", .{ a.line, @tagName(a.kind), a.path, a.extra });
        }
    }
}

fn runCheckDocs(file_paths: []const [*:0]const u8) !void {
    std.debug.print("=== Documentation Check ===\n", .{});
    for (file_paths) |raw_path| {
        const path = std.mem.span(raw_path);
        std.debug.print("\n--- {s} ---\n", .{path});
        const content = readFile(std.heap.page_allocator, path) catch {
            warnIfGlob(path);
            continue;
        };
        defer std.heap.page_allocator.free(content);
        try check_docs.checkFile(content, path, std.heap.page_allocator);
    }
}

fn runDataflow(file_paths: []const [*:0]const u8) !void {
    std.debug.print("=== Data Flow Analysis ===\n", .{});
    for (file_paths) |raw_path| {
        const path = std.mem.span(raw_path);
        std.debug.print("\n--- {s} ---\n", .{path});
        const content = readFile(std.heap.page_allocator, path) catch {
            warnIfGlob(path);
            continue;
        };
        defer std.heap.page_allocator.free(content);
        dataflow.analyzeDataFlow(content, std.heap.page_allocator);
    }
}

fn runBorrowck(file_paths: []const [*:0]const u8) !void {
    std.debug.print("=== Borrow Checker ===\n", .{});
    var conventional = false;
    for (file_paths) |raw_path| {
        const path = std.mem.span(raw_path);
        if (std.mem.eql(u8, path, "--conventional")) {
            conventional = true;
            std.debug.print("(conventional mode: treating deinit/destroy/close/free as consuming)\n", .{});
            continue;
        }
        std.debug.print("\n--- {s} ---\n", .{path});
        const content = readFile(std.heap.page_allocator, path) catch {
            warnIfGlob(path);
            continue;
        };
        defer std.heap.page_allocator.free(content);
        runBorrowCheckFile(content, path, conventional);
    }
}

fn runAll(file_paths: []const [*:0]const u8) !void {
    try runAnnotations(file_paths);
    try runCheckDocs(file_paths);
    try runDataflow(file_paths);
    try runBorrowck(file_paths);
}

/// Conventional destructor method names treated as consuming in
/// `--conventional` mode (no @move/@consumes tags required).
const CONVENTIONAL_CONSUMERS = [_][]const u8{ "deinit", "destroy", "close", "free" };

/// Run the borrow checker over a single source file.
///
/// Semantics (comment-driven):
///  * `/// @move` on a struct marks the type as move-only.
///  * `/// @consumes(<method>)` inside that struct marks the method as consuming.
///  * A `var <name> = <MoveType>{...}` instance is leaked if no consuming
///    method (`<name>.<method>(...)`) is called on it before end of scope.
///  * A consuming method may be called at most once per instance.
fn runBorrowCheckFile(content: []const u8, path: []const u8, conventional: bool) void {
    const allocator = std.heap.page_allocator;

    const ann_list = annotations.parseAnnotations(content);

    // Collect the first @move type name (or the type following the annotation).
    var move_type: ?[]const u8 = null;
    for (ann_list.items[0..ann_list.len]) |a| {
        if (a.kind == .move) {
            if (a.path.len > 0) {
                move_type = a.path;
            } else {
                // `/// @move` alone: take the type name from the next
                // `pub const <Name> = struct` line.
                if (declAfterLine(content, a.line)) |name| {
                    move_type = name;
                }
            }
            break;
        }
    }

    // Collect consuming method names: `@consumes(<method>)` annotations,
    // plus conventional destructor names when in --conventional mode.
    var consumers: [64][]const u8 = undefined;
    var consumer_count: usize = 0;
    for (ann_list.items[0..ann_list.len]) |a| {
        if (a.kind == .consumes and consumer_count < consumers.len) {
            const param = if (a.path.len > 0) a.path else a.extra;
            const method = if (std.mem.eql(u8, param, "self"))
                methodAfterLine(content, a.line) orelse param
            else
                param;
            consumers[consumer_count] = method;
            consumer_count += 1;
        }
    }
    if (conventional) {
        for (CONVENTIONAL_CONSUMERS) |name| {
            if (consumer_count < consumers.len and !isConsumer(consumer_count, &consumers, name)) {
                consumers[consumer_count] = name;
                consumer_count += 1;
            }
        }
    }

    // StateTracker is a large fixed-size struct — keep it off the stack.
    const tracker = allocator.create(borrowck.StateTracker) catch {
        std.debug.print("[borrowck] error: out of memory\n", .{});
        return;
    };
    defer allocator.destroy(tracker);
    tracker.* = borrowck.StateTracker.init() catch unreachable;

    if (move_type != null or (conventional and consumer_count > 0)) {
        var it = std.mem.splitScalar(u8, content, '\n');
        var line_no: usize = 0;
        while (it.next()) |raw_line| : (line_no += 1) {
            const line = std.mem.trim(u8, raw_line, " \t\r");

            // Instance definition: `var <name> = <MoveType>{...}`.
            if (move_type) |mtype| {
                if (std.mem.startsWith(u8, line, "var ")) {
                    const rest = line[4..];
                    const name_end = std.mem.indexOfAny(u8, rest, " :=") orelse rest.len;
                    const name = rest[0..name_end];
                    if (name.len > 0 and isTypeInstance(line, mtype)) {
                        tracker.add(name, line_no + 1, true);
                    }
                }
            }

            // Move: `const <name> = <tracked>;` transfers ownership.
            if (std.mem.startsWith(u8, line, "const ")) {
                const rest = line[6..];
                if (std.mem.indexOfScalar(u8, rest, '=')) |eq| {
                    const name = std.mem.trim(u8, rest[0..eq], " \t");
                    // Take the RHS up to the first `;` or `//` comment.
                    var rhs = std.mem.trim(u8, rest[eq + 1 ..], " \t");
                    const stmt_end = std.mem.indexOfAny(u8, rhs, ";/") orelse rhs.len;
                    rhs = std.mem.trim(u8, rhs[0..stmt_end], " \t");
                    if (tracker.get(rhs)) |state| {
                        if (state.consumed) {
                            std.debug.print("[borrowck] error: {s}:{d}: move of already-consumed value '{s}'\n", .{ path, line_no + 1, rhs });
                        }
                        tracker.set(rhs, true, name);
                        tracker.add(name, line_no + 1, true);
                    }
                }
            }

            // Method calls: `<name>.<method>(...)`.
            for (consumers[0..consumer_count]) |consumer| {
                var search: usize = 0;
                while (std.mem.indexOfPos(u8, line, search, consumer)) |mpos| {
                    const call_start = mpos + consumer.len;
                    if (call_start < line.len and line[call_start] == '(' and mpos > 0 and line[mpos - 1] == '.') {
                        // Walk back over the receiver identifier.
                        var rstart = mpos - 1;
                        while (rstart > 0 and (std.ascii.isAlphanumeric(line[rstart - 1]) or line[rstart - 1] == '_')) : (rstart -= 1) {}
                        const receiver = line[rstart .. mpos - 1];
                        if (receiver.len > 0) {
                            if (tracker.get(receiver)) |state| {
                                if (state.consumed) {
                                    std.debug.print("[borrowck] error: {s}:{d}: double-consume of '{s}' via {s}() (already consumed)\n", .{ path, line_no + 1, receiver, consumer });
                                }
                            } else if (conventional) {
                                // Conventional mode: lazily track any value
                                // that receives a destructor call.
                                tracker.add(receiver, line_no + 1, true);
                            }
                            tracker.set(receiver, true, consumer);
                        }
                    }
                    search = call_start;
                }
            }

            // Use-after-move: any other method call on a consumed value.
            if (tracker.len > 0) {
                var pos: usize = 0;
                while (std.mem.indexOfScalarPos(u8, line, pos, '.')) |dot| {
                    // Receiver identifier before the dot.
                    var rstart = dot;
                    while (rstart > 0 and (std.ascii.isAlphanumeric(line[rstart - 1]) or line[rstart - 1] == '_')) : (rstart -= 1) {}
                    const receiver = line[rstart..dot];
                    // Method name after the dot.
                    var mend = dot + 1;
                    while (mend < line.len and (std.ascii.isAlphanumeric(line[mend]) or line[mend] == '_')) : (mend += 1) {}
                    const method = line[dot + 1 .. mend];
                    const is_call = mend < line.len and line[mend] == '(';
                    if (receiver.len > 0 and method.len > 0 and is_call and !isConsumer(consumer_count, &consumers, method)) {
                        if (tracker.get(receiver)) |state| {
                            if (state.consumed) {
                                std.debug.print("[borrowck] error: {s}:{d}: use of moved/consumed value '{s}' in call to {s}()\n", .{ path, line_no + 1, receiver, method });
                            }
                        }
                    }
                    pos = mend;
                }
            }
        }
    }

    borrowck.checkResourceLeaks(tracker);
}

/// Check if `method` is one of the collected consuming methods.
fn isConsumer(count: usize, consumers: *const [64][]const u8, method: []const u8) bool {
    for (consumers[0..count]) |c| {
        if (std.mem.eql(u8, c, method)) return true;
    }
    return false;
}

/// Return true if `line` constructs an instance of `type_name`
/// (i.e. contains `<type_name>{` or `<type_name> {`).
fn isTypeInstance(line: []const u8, type_name: []const u8) bool {
    const pos = std.mem.indexOf(u8, line, type_name) orelse return false;
    const after = line[pos + type_name.len ..];
    var i: usize = 0;
    while (i < after.len and (after[i] == ' ' or after[i] == '.')) : (i += 1) {}
    return i < after.len and after[i] == '{';
}

/// Find `pub const <Name> = ...` on or after the given 1-based line number.
fn declAfterLine(content: []const u8, line_no: usize) ?[]const u8 {
    var it = std.mem.splitScalar(u8, content, '\n');
    var cur: usize = 0;
    while (it.next()) |raw_line| {
        cur += 1;
        if (cur < line_no) continue;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        const prefix = "pub const ";
        if (std.mem.startsWith(u8, line, prefix)) {
            const rest = line[prefix.len..];
            const end = std.mem.indexOfAny(u8, rest, " =") orelse rest.len;
            if (end > 0) return rest[0..end];
        }
        if (cur > line_no + 3) break; // give up after a few lines
    }
    return null;
}

/// Find `pub fn <name>(` on or shortly after the given 1-based line number.
fn methodAfterLine(content: []const u8, line_no: usize) ?[]const u8 {
    var it = std.mem.splitScalar(u8, content, '\n');
    var cur: usize = 0;
    while (it.next()) |raw_line| {
        cur += 1;
        if (cur < line_no) continue;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        const prefix = "pub fn ";
        if (std.mem.startsWith(u8, line, prefix)) {
            const rest = line[prefix.len..];
            const end = std.mem.indexOfScalar(u8, rest, '(') orelse rest.len;
            if (end > 0) return rest[0..end];
        }
        if (cur > line_no + 2) break;
    }
    return null;
}
