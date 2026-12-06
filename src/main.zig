const std = @import("std");

const annotations = @import("annotations.zig");
const check_docs = @import("check_docs.zig");
const dataflow = @import("dataflow.zig");
const borrowck = @import("borrowck.zig");
const safety = @import("safety.zig");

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
    } else if (std.mem.eql(u8, command, "safety")) {
        try runSafety(file_paths);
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
    std.debug.print("  borrowck <file>...    Run borrow checker (default: pessimistic)\n", .{});
    std.debug.print("  borrowck --tagged <file>...\n", .{});
    std.debug.print("                        Strictly @move/@consumes tags (silent on untagged code)\n", .{});
    std.debug.print("  borrowck --conventional <file>...\n", .{});
    std.debug.print("                        Also treat deinit/destroy/close/free as consuming (lazy tracking)\n", .{});
    std.debug.print("  borrowck --pessimistic <file>...\n", .{});
    std.debug.print("                        Assume every var is owned: bare-var assignments move ownership,\n", .{});
    std.debug.print("                        but new-value construction (calls, arithmetic, literals) does not\n", .{});
    std.debug.print("  safety <file>...      Crash patterns borrowck misses: use-after-free, double-free\n", .{});
    std.debug.print("                        (high-signal; inspired by Miri/sanitizers/Clippy)\n", .{});
    std.debug.print("  safety --defer-in-loop / --force-unwrap / --all-warnings <file>...\n", .{});
    std.debug.print("                        Also run the opt-in lint checks (noisier; often idiomatic)\n", .{});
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
    var mode: BorrowckMode = .pessimistic;
    std.debug.print("(default mode: pessimistic — every var is owned; bare-var assignments move ownership)\n", .{});
    for (file_paths) |raw_path| {
        const path = std.mem.span(raw_path);
        if (std.mem.eql(u8, path, "--tagged")) {
            mode = .tagged;
            std.debug.print("(tagged mode: strictly @move/@consumes tags)\n", .{});
            continue;
        }
        if (std.mem.eql(u8, path, "--conventional")) {
            mode = .conventional;
            std.debug.print("(conventional mode: treating deinit/destroy/close/free as consuming)\n", .{});
            continue;
        }
        if (std.mem.eql(u8, path, "--pessimistic")) {
            mode = .pessimistic;
            std.debug.print("(pessimistic mode: every var is owned; assignments of a bare tracked var move ownership)\n", .{});
            continue;
        }
        std.debug.print("\n--- {s} ---\n", .{path});
        const content = readFile(std.heap.page_allocator, path) catch {
            warnIfGlob(path);
            continue;
        };
        defer std.heap.page_allocator.free(content);
        runBorrowCheckFile(content, path, mode);
    }
}

fn runSafety(file_paths: []const [*:0]const u8) !void {
    var opts: safety.Options = .{};
    std.debug.print("=== Safety Checks (use-after-free, double-free) ===\n", .{});
    for (file_paths) |raw_path| {
        const path = std.mem.span(raw_path);
        // Opt-in warning checks (lint-level; default off to keep output actionable).
        if (std.mem.eql(u8, path, "--defer-in-loop")) {
            opts.defer_in_loop = true;
            std.debug.print("(+ defer-in-loop warnings)\n", .{});
            continue;
        }
        if (std.mem.eql(u8, path, "--force-unwrap")) {
            opts.force_unwrap = true;
            std.debug.print("(+ force-unwrap warnings)\n", .{});
            continue;
        }
        if (std.mem.eql(u8, path, "--all-warnings")) {
            opts.defer_in_loop = true;
            opts.force_unwrap = true;
            std.debug.print("(+ all warning checks)\n", .{});
            continue;
        }
        std.debug.print("\n--- {s} ---\n", .{path});
        const content = readFile(std.heap.page_allocator, path) catch {
            warnIfGlob(path);
            continue;
        };
        defer std.heap.page_allocator.free(content);
        safety.checkFile(content, path, opts);
    }
}

fn runAll(file_paths: []const [*:0]const u8) !void {
    try runAnnotations(file_paths);
    try runCheckDocs(file_paths);
    try runDataflow(file_paths);
    try runBorrowck(file_paths);
    try runSafety(file_paths);
}

/// Conventional destructor method names treated as consuming in
/// `--conventional` mode (no @move/@consumes tags required).
const CONVENTIONAL_CONSUMERS = [_][]const u8{ "deinit", "destroy", "close", "free" };

/// Standard-library namespaces — method-style calls on these (e.g.
/// `std.debug.print(...)`) are never treated as receiver method calls,
/// so they can't be false-flagged as use-after-move / double-consume.
const STD_NAMESPACES = [_][]const u8{ "std", "mem", "debug", "heap", "fs", "io", "math", "ascii", "fmt", "testing", "process", "posix", "os", "crypto", "zig", "builtin", "meta", "ArrayList", "HashMap", "AutoHashMap", "StringHashMap", "Allocator" };

/// Allocator / Io handle names. These are copyable handles, not owned
/// resources: `alloc.free(buf)` releases `buf`, not `alloc`. Treating the
/// handle as owned is the single largest source of borrowck false
/// positives in real Zig code (every `allocator.free(x)` / `gpa.dupe(...)`
/// would otherwise look like a consume / double-consume of the allocator).
const ALLOCATOR_NAMES = [_][]const u8{ "allocator", "alloc", "gpa", "io_allocator", "arena", "a", "io" };

/// Discard targets that are never ownership values: `_`, `self`, std
/// namespaces, and copyable allocator/Io handles.
fn isIgnoredReceiver(name: []const u8) bool {
    if (name.len == 0) return true;
    if (std.mem.eql(u8, name, "_") or std.mem.eql(u8, name, "self")) return true;
    for (STD_NAMESPACES) |ns| {
        if (std.mem.eql(u8, name, ns)) return true;
    }
    for (ALLOCATOR_NAMES) |ns| {
        if (std.mem.eql(u8, name, ns)) return true;
    }
    return false;
}

/// True if byte offset `pos` in `line` lies inside a string literal.
/// Used to avoid treating quoted text like "x.deinit()" as real code
/// WITHOUT copying the line (slices into `line` must stay stable).
fn insideString(line: []const u8, pos: usize) bool {
    var in_str = false;
    var i: usize = 0;
    while (i < pos) : (i += 1) {
        if (line[i] == '"') {
            if (in_str) {
                in_str = false;
            } else {
                // Count preceding backslashes to handle escaped quotes.
                var bs: usize = 0;
                var j = i;
                while (j > 0 and line[j - 1] == '\\') : (j -= 1) bs += 1;
                if (bs % 2 == 0) in_str = true;
            }
        }
    }
    return in_str;
}

/// True if `line` (already comment- and string-stripped) is a
/// declaration/function-signature line that should not be treated as
/// executable code for ownership purposes.
fn isDeclarationLine(line: []const u8) bool {
    if (line.len == 0) return true;
    if (std.mem.startsWith(u8, line, "pub ")) return true;
    if (std.mem.startsWith(u8, line, "fn ")) return true;
    if (std.mem.startsWith(u8, line, "test ")) return true;
    if (std.mem.startsWith(u8, line, "extern ")) return true;
    if (std.mem.startsWith(u8, line, "const ")) {
        // `const std = @import(...)` etc. are declarations, but a plain
        // `const y = x;` alias IS relevant — handled by the caller order.
        if (std.mem.indexOf(u8, line, "@import") != null) return true;
    }
    // Single closing/opening braces and struct field lines.
    if (std.mem.eql(u8, line, "};") or std.mem.eql(u8, line, "}") or
        std.mem.eql(u8, line, "{")) return true;
    return false;
}

/// If `line` starts with a control-flow keyword that wraps an expression
/// (`if (`, `while (`, `for (`, `return`, `else if (`), return the
/// expression part; otherwise null (meaning: not such a line).
fn controlFlowExpr(line: []const u8) ?[]const u8 {
    const prefixes = [_][]const u8{ "if", "while", "for", "return", "else", "switch", "defer" };
    for (prefixes) |p| {
        if (std.mem.startsWith(u8, line, p)) {
            const rest = std.mem.trimStart(u8, line[p.len..], " \t");
            if (rest.len > 0) return rest;
        }
    }
    return null;
}

/// Borrow checker operating mode.
pub const BorrowckMode = enum {
    /// Strictly tag-driven: only @move types are tracked. Silent on
    /// untagged code (everything-shared assumption).
    tagged,
    /// Tag-driven plus conventional destructor names (deinit/destroy/
    /// close/free) treated as consuming, lazily tracked.
    conventional,
    /// Pessimistic default: every `var` is treated as owned. Assignment
    /// moves only when the RHS is exactly a tracked variable (aliasing);
    /// constructing a new value (call, arithmetic, struct literal, etc.)
    /// is NOT a move — that's the `const y = x + 1` false-positive escape.
    pessimistic,
};

/// Run the borrow checker over a single source file.
///
/// Semantics (comment-driven):
///  * `/// @move` on a struct marks the type as move-only.
///  * `/// @consumes(<method>)` inside that struct marks the method as consuming.
///  * A `var <name> = <MoveType>{...}` instance is leaked if no consuming
///    method (`<name>.<method>(...)`) is called on it before end of scope.
///  * A consuming method may be called at most once per instance.
fn runBorrowCheckFile(content: []const u8, path: []const u8, mode: BorrowckMode) void {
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
    if (mode != .tagged) {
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

    // Names released via `defer x.deinit();` etc. — collected FIRST so the
    // main pass doesn't double-report the deferred release as a consume.
    var deferred: [256][]const u8 = undefined;
    var deferred_count: usize = 0;
    {
        var dit = std.mem.splitScalar(u8, content, '\n');
        // Track whether we're inside a `defer {` / `errdefer {` block so its
        // body lines get scanned for releases too. `defer_block_depth < 0`
        // means "not inside a defer block".
        var defer_block_depth: i32 = -1;
        while (dit.next()) |raw| {
            var code = raw;
            if (std.mem.indexOf(u8, code, "//")) |cpos| code = code[0..cpos];
            const line = std.mem.trim(u8, code, " \t\r");
            const is_defer_line = std.mem.startsWith(u8, line, "defer ") or
                std.mem.startsWith(u8, line, "errdefer ");
            const in_defer = is_defer_line or defer_block_depth >= 0;
            if (!in_defer) continue;
            // Update defer-block nesting from braces on this line. A `defer {`
            // opener starts the block; matching `}` ends it. Single-statement
            // `defer x.deinit();` has no braces and is handled inline below.
            if (std.mem.indexOfScalar(u8, line, '{') != null) {
                if (defer_block_depth < 0) defer_block_depth = 0;
                for (line) |c| {
                    if (c == '{') defer_block_depth += 1;
                    if (c == '}') defer_block_depth -= 1;
                }
                if (defer_block_depth <= 0) defer_block_depth = -1;
            }
            // Scan this line for `name.consumer(` patterns. Covers both the
            // single-statement form and same-line/next-line block releases.
            var scan = line;
            while (std.mem.indexOfScalar(u8, scan, '.')) |dot| {
                var mend = dot + 1;
                while (mend < scan.len and (std.ascii.isAlphanumeric(scan[mend]) or scan[mend] == '_')) : (mend += 1) {}
                const method = scan[dot + 1 .. mend];
                // Walk back over the receiver identifier.
                var rstart = dot;
                while (rstart > 0 and (std.ascii.isAlphanumeric(scan[rstart - 1]) or scan[rstart - 1] == '_')) : (rstart -= 1) {}
                const name = scan[rstart..dot];
                const is_call = mend < scan.len and scan[mend] == '(';
                if (is_call and method.len > 0 and isIdent(name) and !isIgnoredReceiver(name) and
                    (isConsumer(consumer_count, &consumers, method) or
                    std.mem.eql(u8, method, "deinit") or std.mem.eql(u8, method, "destroy") or
                    std.mem.eql(u8, method, "close") or std.mem.eql(u8, method, "free")))
                {
                    if (deferred_count < deferred.len and !isDeferred(deferred_count, &deferred, name)) {
                        deferred[deferred_count] = name;
                        deferred_count += 1;
                    }
                }
                // `alloc.free(name.field)` / `destroy(name.field)` inside a defer
                // releases the OWNING aggregate `name`: freeing a value's fields is
                // how a struct with no `deinit` method gets torn down. Record the
                // base so `entry` isn't flagged as leaking when its fields are freed
                // (e.g. `gpa.free(entry.id)`).
                if (std.mem.eql(u8, method, "free") or std.mem.eql(u8, method, "destroy")) {
                    var ai = mend;
                    while (ai < scan.len and (scan[ai] == '(' or scan[ai] == ' ')) : (ai += 1) {}
                    var ab = ai;
                    while (ab < scan.len and (std.ascii.isAlphanumeric(scan[ab]) or scan[ab] == '_')) : (ab += 1) {}
                    const base = scan[ai..ab];
                    if (base.len > 0 and isIdent(base) and !isIgnoredReceiver(base) and
                        ab < scan.len and scan[ab] == '.')
                    {
                        if (deferred_count < deferred.len and !isDeferred(deferred_count, &deferred, base)) {
                            deferred[deferred_count] = base;
                            deferred_count += 1;
                        }
                    }
                }
                scan = scan[@max(mend, dot + 1)..];
            }
        }
    }

    // --- Pre-pass: `&name` borrows (Fix 3a) --------------------------------
    // A value whose address is taken (`&name`) anywhere in the file escapes
    // by borrow: the caller/callee owns the release decision, so a missing
    // in-scope destructor call is NOT a leak. Collected up front; applied
    // right before the leak check below.
    var borrowed: [256][]const u8 = undefined;
    var borrowed_count: usize = 0;
    {
        var bit = std.mem.splitScalar(u8, content, '\n');
        while (bit.next()) |raw| {
            var code = raw;
            if (std.mem.indexOf(u8, code, "//")) |cpos| code = code[0..cpos];
            var pos: usize = 0;
            while (std.mem.indexOfScalarPos(u8, code, pos, '&')) |apos| {
                pos = apos + 1;
                if (insideString(code, apos)) continue;
                // Skip `&&` (double-ampersand is not an address-of borrow).
                if (apos + 1 < code.len and code[apos + 1] == '&') continue;
                var i = apos + 1;
                while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_')) : (i += 1) {}
                const name = code[apos + 1 .. i];
                if (name.len == 0) continue;
                var known = false;
                for (borrowed[0..borrowed_count]) |b| {
                    if (std.mem.eql(u8, b, name)) {
                        known = true;
                        break;
                    }
                }
                if (!known and borrowed_count < borrowed.len) {
                    borrowed[borrowed_count] = name;
                    borrowed_count += 1;
                }
            }
        }
    }

    // --- Pre-pass: types with no consuming method (Fix 3b) ------------------
    // A `var name = TypeName{...}` whose TypeName has no
    // deinit/destroy/close/free method anywhere in the file cannot leak:
    // there is no consuming operation to forget.
    var ctorless: [256][]const u8 = undefined;
    var ctorless_count: usize = 0;
    {
        var cit = std.mem.splitScalar(u8, content, '\n');
        while (cit.next()) |raw| {
            var code = raw;
            if (std.mem.indexOf(u8, code, "//")) |cpos| code = code[0..cpos];
            const line = std.mem.trim(u8, code, " \t\r");
            if (!std.mem.startsWith(u8, line, "var ")) continue;
            if (!isNamedStructInit(line)) continue;
            const rest = line[4..];
            const name_end = std.mem.indexOfAny(u8, rest, " :=") orelse rest.len;
            const name = rest[0..name_end];
            if (!isIdent(name)) continue;
            // Extract the constructor type path (last component of `A.B.TypeName{`).
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const rhs = std.mem.trim(u8, line[eq + 1 ..], " \t");
            var ti: usize = 0;
            while (ti < rhs.len and (std.ascii.isAlphanumeric(rhs[ti]) or rhs[ti] == '_' or rhs[ti] == '.')) : (ti += 1) {}
            const tpath = rhs[0..ti];
            if (ti >= rhs.len or rhs[ti] != '{' or tpath.len == 0) continue;
            var tname = tpath;
            if (std.mem.lastIndexOfScalar(u8, tname, '.')) |d| tname = tname[d + 1 ..];
            // If the file defines ANY consuming method with a conventional
            // destructor name, the type is consumable somewhere — only flag
            // when no destructor exists at all (cheap file-wide heuristic).
            var has_destructor = false;
            for (CONVENTIONAL_CONSUMERS) |m| {
                var search: usize = 0;
                while (std.mem.indexOfPos(u8, content, search, m)) |mpos| {
                    // Match `fn <m>(` (method definition).
                    var pb = mpos;
                    while (pb > 0 and (content[pb - 1] == ' ' or content[pb - 1] == '\t')) : (pb -= 1) {}
                    if (pb >= 2 and std.mem.eql(u8, content[pb - 2 .. pb], "fn")) {
                        has_destructor = true;
                        break;
                    }
                    search = mpos + m.len;
                }
                if (has_destructor) break;
            }
            if (!has_destructor and ctorless_count < ctorless.len) {
                ctorless[ctorless_count] = name;
                ctorless_count += 1;
            }
        }
    }

    if (move_type != null or mode != .tagged) {
        // Collect the raw lines up front so the main pass can look ahead
        // (without consuming its own iterator) for diverging-statement
        // detection. Also precompute, for each line, whether the NEXT
        // non-empty line starts a diverging statement — a consume directly
        // followed by `return`/`break`/`continue`/`unreachable` (or the
        // block's closing `}`) only happens on the early-exit path.
        var line_list: std.ArrayList([]const u8) = .empty;
        defer line_list.deinit(allocator);
        var lit = std.mem.splitScalar(u8, content, '\n');
        while (lit.next()) |l| line_list.append(allocator, l) catch break;
        const nlines = line_list.items.len;
        const diverge_after = allocator.alloc(bool, nlines) catch {
            std.debug.print("[borrowck] error: out of memory\n", .{});
            return;
        };
        defer allocator.free(diverge_after);
        {
            var next_div = false;
            var i = nlines;
            while (i > 0) {
                i -= 1;
                diverge_after[i] = next_div;
                var code = line_list.items[i];
                if (std.mem.indexOf(u8, code, "//")) |cpos| code = code[0..cpos];
                const tline = std.mem.trim(u8, code, " \t\r");
                if (tline.len == 0) continue;
                next_div = isDivergeLine(tline) or tline[0] == '}';
            }
        }
        var line_no: usize = 0;
        // Branch tracking: implement Rust-NLL-style path sensitivity.
        // Heap-allocate: the snapshot mirrors the full tracker (large struct).
        const branch = allocator.create(BranchSnapshot) catch {
            std.debug.print("[borrowck] error: out of memory\n", .{});
            return;
        };
        defer allocator.destroy(branch);
        branch.* = BranchSnapshot{};
        var if_consumed: [32][]const u8 = undefined;
        var if_consumed_len: usize = 0;
        var in_if = false;
        var if_has_else = false;
        var else_consumed: [32][]const u8 = undefined;
        var else_consumed_len: usize = 0;
        var in_else = false;
        var block_depth: usize = 0;

        for (line_list.items) |raw_line| {
            defer line_no += 1;
            // Strip line comments before analysis. IMPORTANT: we only ever
            // take slices of the stable `content` buffer here (never a
            // scratch copy) so variable-name slices stored in the tracker
            // stay valid for the whole file.
            var code = raw_line;
            if (std.mem.indexOf(u8, code, "//")) |cpos| {
                code = code[0..cpos];
            }
            const line = std.mem.trim(u8, code, " \t\r");
            if (line.len == 0) continue;

            // --- control-flow branch tracking -------------------------------
            if (std.mem.startsWith(u8, line, "if ") or std.mem.startsWith(u8, line, "if(")) {
                branch.save(tracker);
                if_consumed_len = 0;
                in_if = true;
                if_has_else = false;
                block_depth = 1;
                continue; // the `if (...)` condition is a read
            }
            if (in_if and !in_else and (std.mem.startsWith(u8, line, "else") or
                std.mem.startsWith(u8, line, "} else")))
            {
                // Reaching `else` while the if-branch is open: the `}` before
                // `else` closes the if-branch (depth back to 0) but the
                // construct continues, so don't merge yet.
                block_depth = 0;
                if_has_else = true;
                in_else = true;
                else_consumed_len = 0;
                // `} else {` also opens the else block.
                if (std.mem.endsWith(u8, line, "{")) block_depth = 1;
                continue;
            }
            if (line[0] == '{') {
                if (in_if) block_depth += 1;
                continue;
            }
            if (line[0] == '}') {
                if (in_if) {
                    block_depth -|= 1;
                    if (block_depth == 0) {
                        // End of the if/else construct: merge branch states.
                        mergeBranch(
                            tracker,
                            branch,
                            if_consumed[0..if_consumed_len],
                            if_has_else,
                            else_consumed[0..else_consumed_len],
                        );
                        in_if = false;
                        in_else = false;
                    }
                }
                continue;
            }

            // Function/test boundary: each function is an independent scope.
            // Reset the tracker so a consume in one function (e.g.
            // `self.x.deinit()` inside a `deinit` method) does not poison the
            // same field name used in a LATER method (e.g. `self.x.get()` in
            // `fork`). Without this, cross-method state bleed is the dominant
            // source of use-after-move false positives.
            if (std.mem.startsWith(u8, line, "fn ") or
                std.mem.startsWith(u8, line, "pub fn ") or
                std.mem.startsWith(u8, line, "test "))
            {
                tracker.len = 0;
                continue;
            }

            // Skip declaration / signature lines (fn params, pub decls,
            // imports, braces) — they don't move or consume anything.
            if (isDeclarationLine(line)) continue;

            // Capture bindings `|name|` (switch prong, if-optional, while/
            // for capture) introduce a FRESH binding each time — reset any
            // prior tracker state for that name so sequential prongs/cases
            // don't collide (e.g. four `.x => |v| v.deinit(a)` prongs).
            if (!std.mem.startsWith(u8, line, "const ") and
                !std.mem.startsWith(u8, line, "var "))
            {
                var cp: usize = 0;
                while (std.mem.indexOfScalarPos(u8, line, cp, '|')) |ppos| {
                    cp = ppos + 1;
                    if (insideString(line, ppos)) continue;
                    // Skip `||` (empty capture) and `|=` / `||=` operators.
                    if (ppos + 1 < line.len and (line[ppos + 1] == '|' or line[ppos + 1] == '=')) continue;
                    if (ppos > 0 and (line[ppos - 1] == '|' or line[ppos - 1] == '=')) continue;
                    var ci = ppos + 1;
                    while (ci < line.len and (std.ascii.isAlphanumeric(line[ci]) or line[ci] == '_')) : (ci += 1) {}
                    if (ci < line.len and line[ci] == '|') {
                        const cname = line[ppos + 1 .. ci];
                        if (isIdent(cname) and !std.mem.eql(u8, cname, "_")) {
                            tracker.reset(cname, line_no + 1);
                        }
                    }
                }
            }

            // `defer x.deinit();` lines are handled by the deferred-release
            // pass; skip them here so they aren't double-counted.
            if (std.mem.startsWith(u8, line, "defer ")) continue;

            // Control-flow / jump lines (`if (...)`, `while (...)`,
            // `for (...)`, `return ...`, `switch (...)`, `else ...`) wrap
            // expressions — they don't declare or reassign anything, and
            // their conditions are reads, not moves.
            const cf = controlFlowExpr(line) != null and
                !std.mem.startsWith(u8, line, "const ") and
                !std.mem.startsWith(u8, line, "var ");

            // `errdefer x.deinit();` is a release-on-error, NOT a consume.
            const errdefer_line = std.mem.startsWith(u8, line, "errdefer ");

            // Instance definitions.
            if (std.mem.startsWith(u8, line, "var ")) {
                const rest = line[4..];
                const name_end = std.mem.indexOfAny(u8, rest, " :=") orelse rest.len;
                const name = rest[0..name_end];
                if (!isIdent(name)) continue;
                // Redeclaration shadows any previous binding of the same
                // name (e.g. a loop-local `var` in a second loop): reset
                // prior tracker state so it isn't flagged double-consume.
                tracker.reset(name, line_no + 1);
                if (mode == .pessimistic) {
                    // Pessimistic: `var` values are owned when they are
                    // resource-like. A NAMED constructor (`TypeName{...}`)
                    // likely holds resources, but an anonymous literal
                    // (`.{...}` / `.{}`) is plain data (zero-init or field
                    // values) — treating it as owned floods leak warnings on
                    // non-owning structs like `Cancel{}` or `[1][]u8{...}`.
                    if (isNamedStructInit(line)) {
                        tracker.add(name, line_no + 1, true);
                        // A struct-literal line is fully handled — skip the
                        // consumer/use scans so `.id` fields or substrings
                        // like `init` in `.id = ...` aren't misparsed.
                        continue;
                    }
                } else if (move_type) |mtype| {
                    if (isTypeInstance(line, mtype)) {
                        tracker.add(name, line_no + 1, true);
                    }
                }
            }

            // Move / new-value construction: `<var|const> <name> = <rhs>;`.
            const is_decl = std.mem.startsWith(u8, line, "const ") or
                (mode == .pessimistic and std.mem.startsWith(u8, line, "var "));
            if (is_decl) {
                const kw_len: usize = if (std.mem.startsWith(u8, line, "const ")) 6 else 4;
                const rest = line[kw_len..];
                if (std.mem.indexOfScalar(u8, rest, '=')) |eq| {
                    // Strip a possible type annotation: `const y: T = x;`.
                    var name_part = std.mem.trim(u8, rest[0..eq], " \t");
                    if (std.mem.indexOfScalar(u8, name_part, ':')) |colon| {
                        name_part = std.mem.trim(u8, name_part[0..colon], " \t");
                    }
                    const name = name_part;
                    // Take the RHS up to the end of the statement.
                    var rhs = std.mem.trim(u8, rest[eq + 1 ..], " \t");
                    const stmt_end = std.mem.indexOfScalar(u8, rhs, ';') orelse rhs.len;
                    rhs = std.mem.trim(u8, rhs[0..stmt_end], " \t");

                    // A move happens ONLY when the RHS is exactly a tracked
                    // variable (aliasing). Anything that constructs a new
                    // value — `x + 1`, `foo(x)`, `.{...}`, `@intCast(x)`,
                    // `&x`, `x.*` — is NOT a move (the false-positive escape
                    // for `const y = x + 1` / `const y = make(x)`).
                    // Redeclaration shadows a previous binding of the same
                    // name (loop-local `const connection = ...` in sequential
                    // loops): reset prior state before recording the move.
                    if (isIdent(name)) tracker.reset(name, line_no + 1);
                    if (isTrackedAliasingMove(rhs, tracker)) {
                        const state = tracker.get(rhs).?;
                        if (state.consumed) {
                            std.debug.print("[borrowck] error: {s}:{d}: move of already-consumed value '{s}'\n", .{ path, line_no + 1, rhs });
                        }
                        tracker.set(rhs, true, name);
                        if (isIdent(name) and !std.mem.eql(u8, name, rhs)) {
                            tracker.add(name, line_no + 1, true);
                        }
                    }
                }
            }

            // Method calls: `<name>.<method>(...)`.
            if (!cf and !errdefer_line) {
                for (consumers[0..consumer_count]) |consumer| {
                    var search: usize = 0;
                    while (std.mem.indexOfPos(u8, line, search, consumer)) |mpos| {
                        const call_start = mpos + consumer.len;
                        // Skip matches inside string literals.
                        if (insideString(line, mpos)) {
                            search = call_start;
                            continue;
                        }
                        if (call_start < line.len and line[call_start] == '(' and mpos > 0 and line[mpos - 1] == '.') {
                            // Walk back over the receiver identifier.
                            var rstart = mpos - 1;
                            while (rstart > 0 and (std.ascii.isAlphanumeric(line[rstart - 1]) or line[rstart - 1] == '_')) : (rstart -= 1) {}
                            const receiver = line[rstart .. mpos - 1];
                            // Skip discards (`_`, `self`), std namespaces, and
                            // deferred-release receivers (handled separately).
                            if (!isIgnoredReceiver(receiver) and !isDeferred(deferred_count, &deferred, receiver)) {
                                if (tracker.get(receiver)) |state| {
                                    if (state.consumed and !state.conditional) {
                                        std.debug.print("[borrowck] error: {s}:{d}: double-consume of '{s}' via {s}() (already consumed)\n", .{ path, line_no + 1, receiver, consumer });
                                    }
                                } else if (mode != .tagged) {
                                    // Conventional/pessimistic: lazily track any
                                    // value that receives a destructor call.
                                    tracker.add(receiver, line_no + 1, true);
                                }
                                tracker.set(receiver, true, consumer);
                                // A consume immediately followed by a
                                // diverging statement (`return`, `break`,
                                // `continue`, `unreachable`) happens only on
                                // the error/early-exit path — mark it
                                // conditional so the fallthrough path stays
                                // usable (catch-handler / switch-prong
                                // cleanup before `return`).
                                if (tracker.getPtr(receiver)) |p| {
                                    if (diverge_after[line_no]) p.conditional = true;
                                }
                                // Record the consume for branch merging.
                                if (in_if) {
                                    if (in_else) {
                                        if (else_consumed_len < else_consumed.len) {
                                            else_consumed[else_consumed_len] = receiver;
                                            else_consumed_len += 1;
                                        }
                                    } else if (if_consumed_len < if_consumed.len) {
                                        if_consumed[if_consumed_len] = receiver;
                                        if_consumed_len += 1;
                                    }
                                }
                            }
                        }
                        search = call_start;
                    }
                }
            }

            // Pessimistic: plain reassignment `x = <new value>;` revives a
            // variable (gives it a fresh, unconsumed definition). Not a use.
            if (mode == .pessimistic and !cf and !std.mem.startsWith(u8, line, "var ") and
                !std.mem.startsWith(u8, line, "const "))
            {
                if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
                    // Skip compound/comparison operators (+=, -=, ==, <=, ...)
                    // — those READ the current value.
                    const before_ok = eq == 0 or (line[eq - 1] != '+' and line[eq - 1] != '-' and
                        line[eq - 1] != '*' and line[eq - 1] != '/' and line[eq - 1] != '%' and
                        line[eq - 1] != '=' and line[eq - 1] != '!' and line[eq - 1] != '<' and
                        line[eq - 1] != '>' and line[eq - 1] != '&' and line[eq - 1] != '|' and
                        line[eq - 1] != '^');
                    const after_ok = eq + 1 >= line.len or line[eq + 1] != '=';
                    if (before_ok and after_ok) {
                        const lhs = std.mem.trim(u8, line[0..eq], " \t");
                        if (lhs.len > 0 and (std.ascii.isAlphabetic(lhs[0]) or lhs[0] == '_')) {
                            var bare = true;
                            for (lhs) |c| {
                                if (!std.ascii.isAlphanumeric(c) and c != '_') {
                                    bare = false;
                                    break;
                                }
                            }
                            if (bare and tracker.get(lhs) != null) {
                                tracker.reassign(lhs, line_no + 1);
                            }
                        }
                    }
                }
            }

            // Use-after-move: any other method call on a consumed value.
            if (tracker.len > 0 and !cf and !errdefer_line) {
                var pos: usize = 0;
                while (std.mem.indexOfScalarPos(u8, line, pos, '.')) |dot| {
                    // Skip dots inside string literals.
                    if (insideString(line, dot)) {
                        pos = dot + 1;
                        continue;
                    }
                    // Receiver identifier before the dot.
                    var rstart = dot;
                    while (rstart > 0 and (std.ascii.isAlphanumeric(line[rstart - 1]) or line[rstart - 1] == '_')) : (rstart -= 1) {}
                    const receiver = line[rstart..dot];
                    // Method name after the dot.
                    var mend = dot + 1;
                    while (mend < line.len and (std.ascii.isAlphanumeric(line[mend]) or line[mend] == '_')) : (mend += 1) {}
                    const method = line[dot + 1 .. mend];
                    const is_call = mend < line.len and line[mend] == '(';
                    if (receiver.len > 0 and method.len > 0 and is_call and
                        !isIgnoredReceiver(receiver) and
                        !isConsumer(consumer_count, &consumers, method))
                    {
                        if (tracker.get(receiver)) |state| {
                            if (state.consumed and !state.conditional) {
                                std.debug.print("[borrowck] error: {s}:{d}: use of moved/consumed value '{s}' in call to {s}()\n", .{ path, line_no + 1, receiver, method });
                            }
                        }
                    }
                    pos = mend;
                }
            }

            // Pessimistic: embedding a tracked value into a larger value
            // (struct literal field, tuple element, or plain RHS expression)
            // transfers ownership — `.field = out` / `= out` / `return out`.
            // This covers `break :blk .{ .array = out }`-style escapes that
            // would otherwise be flagged as leaks.
            if (mode == .pessimistic and tracker.len > 0) {
                var ti: usize = 0;
                while (ti < tracker.len) : (ti += 1) {
                    const tname = tracker.states[ti].name;
                    if (tracker.states[ti].consumed) continue;
                    if (isMovedOut(line, tname)) {
                        tracker.set(tname, true, "moved");
                    }
                }
            }
        }
    }

    // Deferred releases count as consumption — not leaks.
    for (deferred[0..deferred_count]) |name| {
        tracker.set(name, true, "defer");
    }

    // Values borrowed via `&name` escape the scope by borrow: the release
    // decision belongs to the callee, so they cannot leak here.
    for (borrowed[0..borrowed_count]) |name| {
        tracker.set(name, true, "borrowed");
    }

    // Values of types with no consuming method anywhere in the file cannot
    // leak (there is nothing to forget to call).
    for (ctorless[0..ctorless_count]) |name| {
        if (tracker.getPtr(name)) |p| p.no_consumer = true;
    }

    borrowck.checkResourceLeaks(tracker);
}

/// A snapshot of the tracker state before entering a control-flow branch.
/// Used to implement Rust-NLL-style path sensitivity: a consume on one
/// branch without a matching `else` makes the value only *conditionally*
/// released rather than definitely consumed.
const BranchSnapshot = struct {
    states: [1024]borrowck.VarState = undefined,
    len: usize = 0,

    fn save(self: *BranchSnapshot, tracker: *borrowck.StateTracker) void {
        self.len = 0;
        const n = @min(tracker.len, self.states.len);
        for (tracker.states[0..n]) |s| {
            self.states[self.len] = s;
            self.len += 1;
        }
    }

    /// Restore a variable to its pre-branch state (or remove it if it was
    /// introduced inside the branch).
    fn restore(self: *const BranchSnapshot, tracker: *borrowck.StateTracker, name: []const u8) void {
        for (self.states[0..self.len]) |s| {
            if (std.mem.eql(u8, s.name, name)) {
                if (tracker.getPtr(name)) |p| p.* = s;
                return;
            }
        }
        // Not present before the branch: it was added inside; drop it.
        tracker.remove(name);
    }

    fn had(self: *const BranchSnapshot, name: []const u8) bool {
        for (self.states[0..self.len]) |s| {
            if (std.mem.eql(u8, s.name, name)) return true;
        }
        return false;
    }
};

/// Merge branch states at the end of an `if`/`else` construct.
///
/// Rust NLL semantics: a value is only *definitely* consumed if it is
/// consumed on ALL paths through the branch.
///   - consumed in `if` AND in `else`  -> stays consumed (definite)
///   - consumed in `if` but NO `else`  -> conditional (maybe-consumed):
///     restore pre-branch state, then mark `conditional = true` so the
///     final report downgrades it to a warning instead of a hard leak.
///   - consumed in `if`/`else` asymmetrically -> restore + conditional.
fn mergeBranch(
    tracker: *borrowck.StateTracker,
    branch: *const BranchSnapshot,
    if_consumed: []const []const u8,
    if_has_else: bool,
    else_consumed: []const []const u8,
) void {
    for (if_consumed) |name| {
        const also_in_else = blk: {
            for (else_consumed) |e| {
                if (std.mem.eql(u8, e, name)) break :blk true;
            }
            break :blk false;
        };
        if (if_has_else and also_in_else) {
            // Consumed on both paths: definite consume — keep the consumed
            // state but clear any `conditional` flag a previous merge set.
            if (tracker.getPtr(name)) |p| {
                p.consumed = true;
                p.conditional = false;
            }
            continue;
        }
        // Conditional consume: restore pre-branch state, mark conditional.
        branch.restore(tracker, name);
        if (tracker.getPtr(name)) |p| {
            p.consumed = true;
            p.conditional = true;
        }
    }
    // A value consumed ONLY in the `else` branch (not in `if`): also
    // conditional (the `if` path leaves it alive).
    for (else_consumed) |name| {
        const also_in_if = blk: {
            for (if_consumed) |i| {
                if (std.mem.eql(u8, i, name)) break :blk true;
            }
            break :blk false;
        };
        if (!also_in_if) {
            branch.restore(tracker, name);
            if (tracker.getPtr(name)) |p| {
                p.consumed = true;
                p.conditional = true;
            }
        }
    }
}

/// True if the trimmed line begins a diverging control-flow statement
/// (`return`, `break`, `continue`, `unreachable`) — i.e. the code path
/// containing it never falls through.
fn isDivergeLine(line: []const u8) bool {
    const kws = [_][]const u8{ "return", "break", "continue", "unreachable" };
    for (kws) |kw| {
        if (std.mem.startsWith(u8, line, kw) and
            (line.len == kw.len or !std.ascii.isAlphanumeric(line[kw.len]) and line[kw.len] != '_'))
        {
            return true;
        }
    }
    return false;
}

/// True if `name` is a plain identifier (letters/digits/underscore, not
/// starting with a digit) — used to validate parsed variable names.
fn isIdent(name: []const u8) bool {
    if (name.len == 0) return false;
    if (!std.ascii.isAlphabetic(name[0]) and name[0] != '_') return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

fn isDeferred(count: usize, deferred: *const [256][]const u8, name: []const u8) bool {
    for (deferred[0..count]) |d| {
        if (std.mem.eql(u8, d, name)) return true;
    }
    return false;
}

/// True if `line` initializes with a struct literal: `... = T{...}` or
/// `... = .{...}` — a heuristic for resource-like owned values.
fn isStructLiteralInit(line: []const u8) bool {
    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return false;
    const rhs = std.mem.trim(u8, line[eq + 1 ..], " \t");
    if (rhs.len == 0) return false;
    if (rhs[0] == '.') {
        return rhs.len > 1 and rhs[1] == '{';
    }
    if (!std.ascii.isAlphabetic(rhs[0]) and rhs[0] != '_') return false;
    // `TypeName{` — identifier followed directly by `{`.
    var i: usize = 0;
    while (i < rhs.len and (std.ascii.isAlphanumeric(rhs[i]) or rhs[i] == '_' or rhs[i] == '.')) : (i += 1) {}
    return i < rhs.len and rhs[i] == '{';
}

/// True if `line` initializes with a NAMED struct constructor
/// `... = TypeName{...}` (or a call producing one). Anonymous literals
/// (`.{...}` / `.{}`) are plain data, not owned resources, so they are
/// excluded to avoid flooding pessimistic mode with non-owning-struct leaks.
fn isNamedStructInit(line: []const u8) bool {
    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return false;
    var rhs = std.mem.trim(u8, line[eq + 1 ..], " \t");
    if (rhs.len == 0) return false;
    if (rhs[0] == '.') return false; // anonymous literal — data, not owned
    // Skip error-handling prefix: `= try TypeName{...}` / `= try foo(...)`.
    if (std.mem.startsWith(u8, rhs, "try ")) rhs = std.mem.trim(u8, rhs[4..], " \t");
    if (rhs.len == 0) return false;
    if (!std.ascii.isAlphabetic(rhs[0]) and rhs[0] != '_') return false;
    // Named constructor: identifier path followed directly by `{`.
    var i: usize = 0;
    while (i < rhs.len and (std.ascii.isAlphanumeric(rhs[i]) or rhs[i] == '_' or rhs[i] == '.')) : (i += 1) {}
    return i < rhs.len and rhs[i] == '{';
}

/// True if `rhs` is exactly the name of a tracked variable — i.e. the
/// statement `name = rhs;` aliases/moves that variable's ownership.
///
/// False (NOT a move) when `rhs` constructs a new value, which covers the
/// common false positives:
///   `const y = x + 1;`     arithmetic
///   `const y = foo(x);`    function call
///   `const y = .{x};`      struct/enum literal
///   `const y = @intCast(x);` builtin call
///   `const y = &x;`        address-of (borrow, not move)
///   `const y = x.*;`       dereference
///   `const y = x[0];`      indexing
fn isTrackedAliasingMove(rhs: []const u8, tracker: *borrowck.StateTracker) bool {
    if (rhs.len == 0) return false;
    // Must start with an identifier character.
    if (!std.ascii.isAlphabetic(rhs[0]) and rhs[0] != '_') return false;
    // Must be a single bare identifier (letters/digits/underscore only).
    for (rhs) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    // And it must be a variable we're actually tracking.
    return tracker.get(rhs) != null;
}

/// Pessimistic mode: true if `name` is embedded into a larger value on
/// `line` — as a struct-literal field (`.field = name`), a plain RHS
/// (`x = name;`, `return name;`, `break :blk name;`), or a tuple element
/// — transferring ownership out of the local scope.
///
/// Requires the name to be preceded by `= ` / `return ` / `break` and
/// followed by a value terminator (`,`, `}`, `;`, `)`) so that reads like
/// `foo(out)` or `out.append(...)` are NOT treated as moves.
fn isMovedOut(line: []const u8, name: []const u8) bool {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, line, pos, name)) |mpos| {
        const after = mpos + name.len;
        // Identifier-boundary checks.
        const before_ok = mpos == 0 or
            !(std.ascii.isAlphanumeric(line[mpos - 1]) or line[mpos - 1] == '_');
        const after_ok = after >= line.len or
            !(std.ascii.isAlphanumeric(line[after]) or line[after] == '_');
        if (before_ok and after_ok and !insideString(line, mpos)) {
            // What follows must terminate the value (not `.method(...)` or `[i]`).
            const term_ok = after >= line.len or
                line[after] == ',' or line[after] == '}' or line[after] == ';' or
                line[after] == ')' or line[after] == ' ';
            if (term_ok) {
                // What precedes must introduce a value position: `= `, `, `,
                // `return `, `break :blk `, or an opening delimiter.
                var pb = mpos;
                while (pb > 0 and (line[pb - 1] == ' ' or line[pb - 1] == '\t')) : (pb -= 1) {}
                const value_pos = pb == 0 or
                    line[pb - 1] == '=' or line[pb - 1] == ',' or
                    line[pb - 1] == '{' or line[pb - 1] == '(' or
                    (pb >= 6 and std.mem.eql(u8, line[pb - 6 .. pb], "return")) or
                    (pb >= 5 and std.mem.eql(u8, line[pb - 5 .. pb], "break")) or
                    (pb >= 4 and std.mem.eql(u8, line[pb - 4 .. pb], "case"));
                if (value_pos) return true;
            }
        }
        pos = after;
    }
    return false;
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
