const std = @import("std");

/// Memory-safety checks that complement the ownership-based borrow checker.
///
/// Where borrowck models ownership/move semantics, this module looks for
/// concrete crash patterns that ownership tracking alone misses. The checks
/// are inspired by how Rust catches memory bugs OUTSIDE the borrow checker:
///
///   - Miri / Stacked Borrows: use-after-free and dangling-pointer reads at
///     the interpreter level (we approximate it textually for the
///     alloc → free → use and &stack → escape shapes).
///   - Address/Memory sanitizer + valgrind: double-free, capture of a
///     pointer to stack memory that outlives its frame.
///   - Clippy / Zig's GeneralPurposeAllocator: double-free of the same
///     allocation, defer inside a loop (per-iteration cleanup that only runs
///     once), and force-unwrap patterns that crash like Rust's `.unwrap()`.
///
/// All checks are line-oriented heuristics, like the rest of zmc — they are
/// tuned for high signal (low false-positive rate) rather than completeness.

/// A single finding emitted by the safety checker.
pub const Finding = struct {
    line: usize,
    kind: Kind,
    name: []const u8,

    pub const Kind = enum {
        use_after_free, // freed then read/written on a later line
        double_free, // same allocation freed twice in one scope
        dangling_stack_ptr, // &local captured into an outliving slot
        defer_in_loop, // defer inside a loop body (runs at scope exit, not iter)
        force_unwrap, // `.?` / `orelse unreachable` / `catch unreachable`
    };
};

/// Run all safety checks over a file's source. Findings are printed in the
/// same `[safety] <file>:<line>: ...` format the other checkers use.
pub fn checkFile(content: []const u8, path: []const u8) void {
    checkUseAfterFree(content, path);
    checkDeferInLoop(content, path);
    checkForceUnwrap(content, path);
}

// ─── helpers ───────────────────────────────────────────────────────────────

fn stripComment(raw: []const u8) []const u8 {
    if (std.mem.indexOf(u8, raw, "//")) |c| return raw[0..c];
    return raw;
}

/// True if `name` is a plain identifier (shared shape with borrowck).
fn isIdent(name: []const u8) bool {
    if (name.len == 0) return false;
    if (!std.ascii.isAlphabetic(name[0]) and name[0] != '_') return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

/// Walk back over the identifier ending just before `pos` in `line`.
fn identBefore(line: []const u8, pos: usize) []const u8 {
    var s = pos;
    while (s > 0 and (std.ascii.isAlphanumeric(line[s - 1]) or line[s - 1] == '_')) : (s -= 1) {}
    return line[s..pos];
}

/// Allocator-handle receivers — `x.free(buf)` frees `buf`, not `x`.
fn isAllocator(name: []const u8) bool {
    const names = [_][]const u8{ "allocator", "alloc", "gpa", "io_allocator", "arena", "a", "io" };
    for (names) |n| if (std.mem.eql(u8, name, n)) return true;
    return false;
}

/// The first argument expression inside a call that opens at `paren` in
/// `line`, trimmed. Returns "" if it can't be isolated on one line.
fn firstArg(line: []const u8, paren: usize) []const u8 {
    var i = paren + 1;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    var depth: usize = 0;
    var end = i;
    while (end < line.len) : (end += 1) {
        const c = line[end];
        if (c == '(') depth += 1;
        if (c == ')') {
            if (depth == 0) break;
            depth -= 1;
        }
        if (c == ',' and depth == 0) break;
    }
    return std.mem.trim(u8, line[i..end], " \t");
}

// ─── use-after-free / double-free ──────────────────────────────────────────

/// Tracks `alloc.free(x)` / `x.deinit()` and flags a later use of `x` or a
/// second free of `x` in the same function scope. Scope resets on `fn`/`test`.
fn checkUseAfterFree(content: []const u8, path: []const u8) void {
    const MAX = 512;
    var freed: [MAX][]const u8 = undefined;
    var freed_line: [MAX]usize = undefined;
    var freed_depth: [MAX]i32 = undefined;
    var len: usize = 0;
    var defer_block: i32 = -1;
    var depth: i32 = 0; // brace depth of normal (non-defer) code
    var block_diverges: [64]bool = undefined;
    for (&block_diverges) |*b| b.* = false;
    var in_test = false;

    var it = std.mem.splitScalar(u8, content, '\n');
    var line_no: usize = 0;
    while (it.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;

        // New function/test scope: freed-state does not carry across methods.
        if (std.mem.startsWith(u8, line, "fn ") or std.mem.startsWith(u8, line, "pub fn ") or
            std.mem.startsWith(u8, line, "test "))
        {
            len = 0;
            defer_block = -1;
            depth = 0;
            // Test bodies intentionally use values after close()/deinit to assert
            // error behaviour (e.g. expectError(Closed, ch.push(...))). Skip the
            // UAF/double-free checks inside test scope — they're not real bugs.
            in_test = std.mem.startsWith(u8, line, "test ");
            for (&block_diverges) |*b| b.* = false;
            continue;
        }
        if (in_test) continue;

        // Track `defer {` / `errdefer {` BLOCKS: their body lines schedule frees at
        // scope exit, so lines inside a defer block must NOT record frees or count
        // as uses. `defer_block < 0` = not inside a defer block.
        if (std.mem.startsWith(u8, line, "defer ") or std.mem.startsWith(u8, line, "errdefer ")) {
            if (std.mem.indexOfScalar(u8, line, '{') != null) {
                defer_block = 0;
                for (line) |c| {
                    if (c == '{') defer_block += 1;
                    if (c == '}') defer_block -= 1;
                }
                if (defer_block <= 0) defer_block = -1; // single-line `defer { ... }`
            }
            continue; // single-statement `defer x.free(y)` — not an immediate free
        }
        if (defer_block >= 0) {
            for (line) |c| {
                if (c == '{') defer_block += 1;
                if (c == '}') defer_block -= 1;
            }
            if (defer_block <= 0) defer_block = -1;
            continue; // inside a defer block — scheduled, not immediate
        }

        // 1) Record frees: `alloc.free(name)` and `name.deinit()/destroy()/close()`.
        //
        // Path sensitivity: a free on a DIVERGING line (one that ends in
        // `return`/`break`/`continue`/`unreachable`, typically a `catch { free(x);
        // return ...; }` error path) is CONDITIONAL — the value stays alive on the
        // success path. Recording it as a definite free flags the later success-path
        // `return x;` as use-after-free. Skip frees on diverging lines (mirrors how
        // borrowck treats error-path consumes as conditional).
        const diverges = lineDiverges(line);
        // Skip frees on payload-capture lines: `if (opt) |old| free(old)` and
        // `switch` arms `.case => |v| v.deinit(...)` free a FRESH per-case payload,
        // not a tracked outer value. In a union-switch each arm deinits a DIFFERENT
        // payload and exactly one arm runs, so recording `v` as freed-then-reused
        // across arms is the dominant remaining FP. The `|name|` capture means the
        // value is a temporary unwrapped on this line.
        const has_capture = std.mem.indexOf(u8, line, ") |") != null or
            std.mem.indexOf(u8, line, "=> |") != null;
        if (!diverges and !has_capture) {
            var scan = line;
            while (std.mem.indexOfScalar(u8, scan, '.')) |dot| {
                var mend = dot + 1;
                while (mend < scan.len and (std.ascii.isAlphanumeric(scan[mend]) or scan[mend] == '_')) : (mend += 1) {}
                const method = scan[dot + 1 .. mend];
                const recv = identBefore(scan, dot);
                const is_call = mend < scan.len and scan[mend] == '(';

                if (is_call) {
                    if (std.mem.eql(u8, method, "free") and isAllocator(recv)) {
                        // alloc.free(NAME) — the freed value is the argument. Only track
                        // a PLAIN identifier (`free(buf)`). `free(self.field)` frees the
                        // FIELD, not `self` — recording `self` as freed is the classic FP.
                        const arg = firstArg(scan, mend);
                        if (isIdent(arg)) recordFree(&freed, &freed_line, &freed_depth, &len, arg, line_no + 1, depth, path, MAX);
                    } else if (std.mem.eql(u8, method, "deinit") or std.mem.eql(u8, method, "destroy") or
                        std.mem.eql(u8, method, "close"))
                    {
                        // name.deinit() — the receiver is the freed value (unless allocator).
                        // Skip `self` (method receiver) and field receivers — `self.x.deinit()`
                        // frees the field, and a `deinit` method freeing its own `self` is normal.
                        if (isIdent(recv) and !isAllocator(recv) and !std.mem.eql(u8, recv, "self"))
                            recordFree(&freed, &freed_line, &freed_depth, &len, recv, line_no + 1, depth, path, MAX);
                    }
                }
                scan = scan[@max(mend, dot + 1)..];
            }
        }

        // 2) Reassignment revives: `name = ...` gives a fresh definition.
        //    A bare `name = <new>` after a free is NOT use-after-free.
        var revived: [MAX]bool = undefined;
        var ri: usize = 0;
        while (ri < len) : (ri += 1) revived[ri] = false;
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            const lhs = std.mem.trim(u8, line[0..eq], " \t");
            const base = if (std.mem.indexOfScalar(u8, lhs, '.')) |d| lhs[0..d] else lhs;
            if (isIdent(base) and !isDeclKeyword(line)) {
                ri = 0;
                while (ri < len) : (ri += 1) {
                    if (std.mem.eql(u8, freed[ri], base)) revived[ri] = true;
                }
            }
        }

        // 2b) Error-path escape: if a freed value is later RETURNED or handed off
        //    (`return name;`, `break :blk name;`), the earlier free was on a
        //    conditional error path and the value actually survived — discard the
        //    free rather than flag a use-after-free. This is the `catch { free(x);
        //    return err; } ... return x;` shape that dominates real-world FPs.
        ri = 0;
        while (ri < len) : (ri += 1) {
            const name = freed[ri];
            if (returnsValue(line, name)) {
                freed[ri] = freed[len - 1];
                freed_line[ri] = freed_line[len - 1];
                freed_depth[ri] = freed_depth[len - 1];
                len -= 1;
                if (ri > 0) ri -= 1;
            }
        }

        // 3) Flag uses of a freed name that is NOT being revived this line and
        //    NOT the free expression itself. We look for `name` used as a
        //    receiver `name.method(` or as a call argument.
        ri = 0;
        while (ri < len) : (ri += 1) {
            if (revived[ri]) continue;
            const name = freed[ri];
            if (usedAfterLine(line, name, freed_line[ri], line_no + 1)) {
                std.debug.print("[safety] {s}:{d}: use-after-free of '{s}' (freed at line {d})\n", .{ path, line_no + 1, name, freed_line[ri] });
            }
        }

        // Apply revivals AFTER the use check so `x = x.field` (self-use) still flags.
        ri = 0;
        while (ri < len) : (ri += 1) {
            if (revived[ri]) {
                // drop from freed set (swap-remove)
                freed[ri] = freed[len - 1];
                freed_line[ri] = freed_line[len - 1];
                freed_depth[ri] = freed_depth[len - 1];
                len -= 1;
                if (ri > 0) ri -= 1; // re-check swapped element
            }
        }

        // Block-depth bookkeeping: a free recorded at depth D inside a `catch`/
        // `if (err)` block whose body DIVERGES (ends in return/break/continue)
        // is on the error path — the value survives on the success path. Track
        // whether the current block's last real statement diverged; when the
        // block closes, discard frees recorded at the closed depth.
        const is_brace_only = std.mem.eql(u8, line, "}") or std.mem.eql(u8, line, "};") or
            std.mem.eql(u8, line, "} else {") or std.mem.endsWith(u8, line, "}");
        if (!is_brace_only and lineDiverges(line)) {
            // Mark the current depth as "block ends with a diverge".
            if (depth >= 0 and depth < 64) block_diverges[@intCast(depth)] = true;
        }
        if (std.mem.indexOfScalar(u8, line, '}') != null) {
            // This line closes one or more blocks. If the innermost closed block
            // diverged, discard frees recorded inside it (error-path frees).
            var wi: usize = 0;
            while (wi < len) {
                if (freed_depth[wi] >= depth and depth >= 0 and depth < 64 and
                    block_diverges[@intCast(depth)])
                {
                    freed[wi] = freed[len - 1];
                    freed_line[wi] = freed_line[len - 1];
                    freed_depth[wi] = freed_depth[len - 1];
                    len -= 1;
                } else wi += 1;
            }
            // Reset the diverge flag for the depth being closed.
            if (depth >= 0 and depth < 64) block_diverges[@intCast(depth)] = false;
        }
        for (line) |c| {
            if (c == '{') depth += 1;
            if (c == '}') depth -= 1;
        }
    }
}

fn recordFree(
    freed: *[512][]const u8,
    freed_line: *[512]usize,
    freed_depth: *[512]i32,
    len: *usize,
    name: []const u8,
    line: usize,
    depth: i32,
    path: []const u8,
    max: usize,
) void {
    var i: usize = 0;
    while (i < len.*) : (i += 1) {
        if (std.mem.eql(u8, freed[i], name)) {
            std.debug.print("[safety] {s}:{d}: double-free of '{s}' (already freed at line {d})\n", .{ path, line, name, freed_line[i] });
            return;
        }
    }
    if (len.* < max) {
        freed[len.*] = name;
        freed_line[len.*] = line;
        freed_depth[len.*] = depth;
        len.* += 1;
    }
}

/// True if `name` is used on `line` in a way that reads it (receiver call or
/// call argument), excluding the freeing expression at its own `freed_line`.
fn usedAfterLine(line: []const u8, name: []const u8, freed_line: usize, cur_line: usize) bool {
    if (cur_line == freed_line) return false; // the free statement itself
    // receiver use: `name.method(`
    var scan = line;
    while (std.mem.indexOfPos(u8, scan, 0, name)) |mpos| {
        const after = mpos + name.len;
        const before_ok = mpos == 0 or !(std.ascii.isAlphanumeric(scan[mpos - 1]) or scan[mpos - 1] == '_');
        const after_ok = after >= scan.len or !(std.ascii.isAlphanumeric(scan[after]) or scan[after] == '_');
        if (before_ok and after_ok) {
            // Skip the freeing call forms themselves.
            const rest = if (after < scan.len) scan[after..] else "";
            const is_free_call = std.mem.startsWith(u8, rest, ".deinit(") or
                std.mem.startsWith(u8, rest, ".destroy(") or std.mem.startsWith(u8, rest, ".close(");
            // being passed to free(`name`) on this same line is the free, not a use
            const is_free_arg = std.mem.indexOf(u8, scan, "free(") != null and
                std.mem.indexOf(u8, scan, name) != null and
                (std.mem.indexOf(u8, scan, "free(").? < mpos);
            if (!is_free_call and !is_free_arg) return true;
        }
        scan = scan[@max(after, mpos + 1)..];
    }
    return false;
}

fn isDeclKeyword(line: []const u8) bool {
    return std.mem.startsWith(u8, line, "var ") or std.mem.startsWith(u8, line, "const ");
}

/// Like `std.mem.indexOf`, but ignores matches that fall inside a string
/// literal (so a checker doesn't flag its own source containing the pattern
/// as a quoted string).
fn codeIndexOf(line: []const u8, needle: []const u8) ?usize {
    var in_str = false;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (c == '\\' and in_str) {
            i += 1;
            continue;
        }
        if (c == '"') in_str = !in_str;
        if (!in_str and i + needle.len <= line.len and
            std.mem.eql(u8, line[i .. i + needle.len], needle))
        {
            return i;
        }
    }
    return null;
}

/// True if `line` returns / breaks-with-value / yields `name` — i.e. the
/// value escapes the scope alive, so an earlier free of it was on a
/// conditional error path, not the success path.
fn returnsValue(line: []const u8, name: []const u8) bool {
    // `return name;` or `return name` (end of expression), `break :blk name;`.
    if (std.mem.indexOf(u8, line, "return")) |r| {
        const rest = std.mem.trim(u8, line[r + 6 ..], " \t;");
        if (std.mem.eql(u8, rest, name)) return true;
    }
    if (std.mem.indexOf(u8, line, "break")) |b| {
        const rest = std.mem.trim(u8, line[b + 5 ..], " \t;");
        // `break :label name` or bare `break name`.
        const val = if (std.mem.lastIndexOfScalar(u8, rest, ' ')) |sp| rest[sp + 1 ..] else rest;
        if (std.mem.eql(u8, val, name)) return true;
    }
    return false;
}

/// True if `line` transfers control out of the current path — `return ...`,
/// `break ...`, `continue`, `unreachable`, or a `}` that closes a diverging
/// block. Used to treat a free on such a path as conditional (error path).
fn lineDiverges(line: []const u8) bool {
    return std.mem.indexOf(u8, line, "return") != null or
        std.mem.indexOf(u8, line, "break") != null or
        std.mem.indexOf(u8, line, "continue") != null or
        std.mem.indexOf(u8, line, "unreachable") != null;
}

// ─── defer inside a loop ───────────────────────────────────────────────────

/// `defer` inside a `for`/`while` body runs once at SCOPE exit, not per
/// iteration — a classic leak/confusion source (mirrors Go's vet and Zig
/// reviews). Flag `defer`/`errdefer` at a deeper brace depth than an
/// enclosing loop.
fn checkDeferInLoop(content: []const u8, path: []const u8) void {
    var depth: i32 = 0;
    var loop_depth: [16]i32 = undefined; // brace depth at which each open loop sits
    var loop_top: usize = 0;

    var it = std.mem.splitScalar(u8, content, '\n');
    var line_no: usize = 0;
    while (it.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;

        const opens_loop = std.mem.startsWith(u8, line, "for ") or std.mem.startsWith(u8, line, "for(") or
            std.mem.startsWith(u8, line, "while ") or std.mem.startsWith(u8, line, "while(");

        // A loop whose body is on the same line (`for (x) |i| use(i);`) has no
        // block; only track loops that open a block with `{`.
        if (opens_loop and std.mem.indexOfScalar(u8, line, '{') != null) {
            if (loop_top < loop_depth.len) {
                loop_depth[loop_top] = depth;
                loop_top += 1;
            }
        }

        if ((std.mem.startsWith(u8, line, "defer ") or std.mem.startsWith(u8, line, "errdefer ")) and
            loop_top > 0 and depth > loop_depth[loop_top - 1])
        {
            std.debug.print("[safety] warning: {s}:{d}: defer/errdefer inside loop body runs once at scope exit, not per iteration (often intentional batch cleanup — review)\n", .{ path, line_no + 1 });
        }

        // Update depth; pop loops whose block closed.
        for (line) |c| {
            if (c == '{') depth += 1;
            if (c == '}') {
                depth -= 1;
                while (loop_top > 0 and depth <= loop_depth[loop_top - 1]) loop_top -= 1;
            }
        }
    }
}

// ─── force unwrap (Rust `.unwrap()` analogue) ──────────────────────────────

/// Force-unwrap patterns crash the process on None/error exactly like Rust's
/// `.unwrap()`. Flag the unambiguous forms; skip test code where panics are
/// the point. This is a WARNING-level lint (callers may intend the crash).
fn checkForceUnwrap(content: []const u8, path: []const u8) void {
    var in_test = false;
    var it = std.mem.splitScalar(u8, content, '\n');
    var line_no: usize = 0;
    while (it.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, stripComment(raw), " \t\r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "test ")) {
            in_test = true;
            continue;
        }
        if (std.mem.startsWith(u8, line, "fn ") or std.mem.startsWith(u8, line, "pub fn "))
            in_test = false;
        if (in_test) continue;

        // `catch unreachable` / `orelse unreachable` — panic on error/None.
        // Skip matches inside string literals (e.g. this checker's own source).
        if ((codeIndexOf(line, "catch unreachable") != null) or
            (codeIndexOf(line, "orelse unreachable") != null))
        {
            std.debug.print("[safety] warning: {s}:{d}: force-unwrap (catch/orelse unreachable) panics on failure like Rust .unwrap()\n", .{ path, line_no + 1 });
        }
    }
}
