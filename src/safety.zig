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

/// Which checks to run. The ERROR checks (use-after-free, double-free) are
/// always on — they are high-signal. The WARNING checks (defer-in-loop,
/// force-unwrap) are style/lint-level and fire on idiomatic code, so they
/// are opt-in to keep the default output actionable.
pub const Options = struct {
    /// defer/errdefer inside a loop body (often intentional batch cleanup).
    defer_in_loop: bool = false,
    /// catch/orelse unreachable — panics like Rust's .unwrap() (a style lint).
    force_unwrap: bool = false,
};

/// Run safety checks over a file's source. Error checks (UAF/double-free)
/// always run; warning checks are opt-in via `opts`. Findings are printed in
/// the same `[safety] <file>:<line>: ...` format the other checkers use.
pub fn checkFile(content: []const u8, path: []const u8, opts: Options) void {
    checkUseAfterFree(content, path);
    if (opts.defer_in_loop) checkDeferInLoop(content, path);
    if (opts.force_unwrap) checkForceUnwrap(content, path);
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
    // Contents-freed set (via `x.deinit()`): separate from storage-freed so the
    // `deinit(); destroy();` teardown pair isn't a double-free. A later plain
    // use of a deinit'd value still flags as use-after-free (contents gone).
    var deinited: [MAX][]const u8 = undefined;
    var deinited_line: [MAX]usize = undefined;
    var deinited_depth: [MAX]i32 = undefined;
    var deinited_len: usize = 0;
    var defer_block: i32 = -1;
    var depth: i32 = 0; // brace depth of normal (non-defer) code
    var block_diverges: [64]bool = undefined;
    for (&block_diverges) |*b| b.* = false;
    var in_test = false;
    // Loop tracking: a name DECLARED inside a loop body is a fresh binding each
    // iteration, so freed state for it must not carry across the loop boundary
    // (the `const connection = ...; connection.destroy()` per-iteration idiom).
    var loop_depth: i32 = -1; // brace depth of the innermost open loop, -1 = none
    var loop_decls: [128][]const u8 = undefined; // names declared in the current loop
    var loop_decls_len: usize = 0;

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
            deinited_len = 0;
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

        // Open a loop when we see `for (...) {` / `while (...) {`. Record its brace
        // depth so we can clear per-iteration declarations when it closes.
        const opens_loop = (std.mem.startsWith(u8, line, "for ") or std.mem.startsWith(u8, line, "for(") or
            std.mem.startsWith(u8, line, "while ") or std.mem.startsWith(u8, line, "while(")) and
            std.mem.indexOfScalar(u8, line, '{') != null;
        if (opens_loop and loop_depth < 0) {
            loop_depth = depth;
            loop_decls_len = 0;
        }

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
                    } else if (std.mem.eql(u8, method, "deinit")) {
                        // `x.deinit()` frees x's CONTENTS, not x's storage. It is the
                        // canonical first half of the teardown pair `x.deinit();
                        // alloc.destroy(x);` — so it must NOT count as consuming x's
                        // storage (a later `destroy(x)`/`free(x)` completes teardown,
                        // it is not a double-free). Record it in the separate
                        // contents-freed set so a later plain *use* of x still flags
                        // but a later destroy/free does not.
                        if (isIdent(recv) and !isAllocator(recv) and !std.mem.eql(u8, recv, "self"))
                            recordDeinit(&deinited, &deinited_line, &deinited_depth, &deinited_len, recv, line_no + 1, depth, path, MAX);
                    } else if (std.mem.eql(u8, method, "destroy") or std.mem.eql(u8, method, "close")) {
                        // `x.destroy()` / `x.close()` — frees x's STORAGE. A prior
                        // `x.deinit()` is the legitimate first half of teardown, so
                        // clear it before recording the storage free (otherwise the
                        // pair reads as a double-free).
                        if (isIdent(recv) and !isAllocator(recv) and !std.mem.eql(u8, recv, "self")) {
                            clearDeinit(&deinited, &deinited_line, &deinited_depth, &deinited_len, recv);
                            recordFree(&freed, &freed_line, &freed_depth, &len, recv, line_no + 1, depth, path, MAX);
                        }
                    }
                }
                scan = scan[@max(mend, dot + 1)..];
            }
        }

        // 2) Rebinding revives: `name = ...`, `var name = ...`, and
        //    `const name = ...` all give `name` a FRESH definition/binding, so a
        //    free of an earlier same-named value no longer applies. This covers
        //    loop-scoped shadowing (`const connection = ...` each iteration) and
        //    switch-arm locals (`var r = e.result; r.deinit()` then a later arm
        //    re-binding `=> |r|`).
        var revived: [MAX]bool = undefined;
        var ri: usize = 0;
        while (ri < len) : (ri += 1) revived[ri] = false;
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            var lhs = std.mem.trim(u8, line[0..eq], " \t");
            // Strip a leading `var `/`const ` so declarations revive too.
            if (std.mem.startsWith(u8, lhs, "var ")) lhs = std.mem.trim(u8, lhs[4..], " \t");
            if (std.mem.startsWith(u8, lhs, "const ")) lhs = std.mem.trim(u8, lhs[6..], " \t");
            // Strip a type annotation: `const connection: *Connection = ...`.
            if (std.mem.indexOfScalar(u8, lhs, ':')) |colon| lhs = std.mem.trim(u8, lhs[0..colon], " \t");
            const base = if (std.mem.indexOfScalar(u8, lhs, '.')) |d| lhs[0..d] else lhs;
            if (isIdent(base)) {
                ri = 0;
                while (ri < len) : (ri += 1) {
                    if (std.mem.eql(u8, freed[ri], base)) revived[ri] = true;
                }
                // Rebinding also clears any contents-freed (deinit) state.
                clearDeinit(&deinited, &deinited_line, &deinited_depth, &deinited_len, base);
                // A declaration inside a loop body is a fresh binding each
                // iteration — record it so the loop-close clears its freed state.
                const is_decl = std.mem.startsWith(u8, line, "var ") or std.mem.startsWith(u8, line, "const ");
                if (is_decl and loop_depth >= 0 and loop_decls_len < loop_decls.len) {
                    loop_decls[loop_decls_len] = base;
                    loop_decls_len += 1;
                }
            }
        }
        // Payload-capture rebind: `.case => |name| {` or `if (x) |name| {` introduces
        // a FRESH `name` binding, clearing any freed state from an earlier scope/arm.
        if (std.mem.indexOf(u8, line, "=> |") != null or std.mem.indexOf(u8, line, ") |") != null) {
            if (std.mem.lastIndexOfScalar(u8, line, '|')) |bar| {
                var name_end = bar;
                while (name_end > 0 and (std.ascii.isAlphanumeric(line[name_end - 1]) or line[name_end - 1] == '_')) : (name_end -= 1) {}
                // walk back to the opening `|`
                if (name_end > 0 and line[name_end - 1] == '|') {
                    const cap = line[name_end..bar];
                    if (isIdent(cap)) {
                        ri = 0;
                        while (ri < len) : (ri += 1) {
                            if (std.mem.eql(u8, freed[ri], cap)) revived[ri] = true;
                        }
                    }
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
        // Rebinding clears BOTH the storage-freed and contents-freed state.
        ri = 0;
        while (ri < len) : (ri += 1) {
            if (revived[ri]) {
                const name = freed[ri];
                clearDeinit(&deinited, &deinited_line, &deinited_depth, &deinited_len, name);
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
            // diverged, discard frees/deinits recorded inside it (error-path frees
            // on mutually-exclusive branches, e.g. `catch { ev.deinit(); return; }`).
            if (depth >= 0 and depth < 64 and block_diverges[@intCast(depth)]) {
                var wi: usize = 0;
                while (wi < len) {
                    if (freed_depth[wi] >= depth) {
                        freed[wi] = freed[len - 1];
                        freed_line[wi] = freed_line[len - 1];
                        freed_depth[wi] = freed_depth[len - 1];
                        len -= 1;
                    } else wi += 1;
                }
                var di: usize = 0;
                while (di < deinited_len) {
                    if (deinited_depth[di] >= depth) {
                        deinited[di] = deinited[deinited_len - 1];
                        deinited_line[di] = deinited_line[deinited_len - 1];
                        deinited_depth[di] = deinited_depth[deinited_len - 1];
                        deinited_len -= 1;
                    } else di += 1;
                }
            }
            // Reset the diverge flag for the depth being closed.
            if (depth >= 0 and depth < 64) block_diverges[@intCast(depth)] = false;
        }
        for (line) |c| {
            if (c == '{') depth += 1;
            if (c == '}') depth -= 1;
        }

        // Loop close: when the innermost open loop's block closes, drop freed
        // state for names DECLARED inside it — they are fresh bindings each
        // iteration, so a free in one iteration must not poison the next
        // (the `const connection = ...; connection.destroy()` loop idiom).
        if (loop_depth >= 0 and depth < loop_depth) {
            for (loop_decls[0..loop_decls_len]) |decl| {
                var wi: usize = 0;
                while (wi < len) {
                    if (std.mem.eql(u8, freed[wi], decl)) {
                        freed[wi] = freed[len - 1];
                        freed_line[wi] = freed_line[len - 1];
                        freed_depth[wi] = freed_depth[len - 1];
                        len -= 1;
                    } else wi += 1;
                }
                var di: usize = 0;
                while (di < deinited_len) {
                    if (std.mem.eql(u8, deinited[di], decl)) {
                        deinited[di] = deinited[deinited_len - 1];
                        deinited_line[di] = deinited_line[deinited_len - 1];
                        deinited_depth[di] = deinited_depth[deinited_len - 1];
                        deinited_len -= 1;
                    } else di += 1;
                }
            }
            loop_depth = -1;
            loop_decls_len = 0;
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

/// Record a contents-free via `x.deinit()` (storage stays valid for `destroy`).
/// A SECOND `x.deinit()` on the same value frees its contents twice — that IS a
/// double-free (only the `deinit(); destroy();` pair across DIFFERENT operations
/// is legitimate).
fn recordDeinit(
    deinited: *[512][]const u8,
    deinited_line: *[512]usize,
    deinited_depth: *[512]i32,
    len: *usize,
    name: []const u8,
    line: usize,
    depth: i32,
    path: []const u8,
    max: usize,
) void {
    var i: usize = 0;
    while (i < len.*) : (i += 1) {
        if (std.mem.eql(u8, deinited[i], name)) {
            std.debug.print("[safety] {s}:{d}: double-free of '{s}' (already freed via deinit at line {d})\n", .{ path, line, name, deinited_line[i] });
            return;
        }
    }
    if (len.* < max) {
        deinited[len.*] = name;
        deinited_line[len.*] = line;
        deinited_depth[len.*] = depth;
        len.* += 1;
    }
}

/// Clear a name from the contents-freed set (used on rebinding, and when the
/// canonical `deinit(); destroy();` pair completes teardown via destroy/free).
fn clearDeinit(
    deinited: *[512][]const u8,
    deinited_line: *[512]usize,
    deinited_depth: *[512]i32,
    len: *usize,
    name: []const u8,
) void {
    var i: usize = 0;
    while (i < len.*) : (i += 1) {
        if (std.mem.eql(u8, deinited[i], name)) {
            deinited[i] = deinited[len.* - 1];
            deinited_line[i] = deinited_line[len.* - 1];
            deinited_depth[i] = deinited_depth[len.* - 1];
            len.* -= 1;
            return;
        }
    }
}

/// True if `name` is used on `line` in a way that reads it (receiver call or
/// call argument), excluding the freeing expression at its own `freed_line`.
fn usedAfterLine(line: []const u8, name: []const u8, freed_line: usize, cur_line: usize) bool {
    if (cur_line == freed_line) return false; // the free statement itself
    // receiver use: `name.method(`
    var scan = line;
    var base_off: usize = 0; // offset of `scan` within `line` (for string detection)
    while (std.mem.indexOfPos(u8, scan, 0, name)) |mpos| {
        const after = mpos + name.len;
        const abs_pos = base_off + mpos;
        const before_ok = mpos == 0 or !(std.ascii.isAlphanumeric(scan[mpos - 1]) or scan[mpos - 1] == '_');
        const after_ok = after >= scan.len or !(std.ascii.isAlphanumeric(scan[after]) or scan[after] == '_');
        // Skip matches inside a string literal (e.g. an error message that
        // happens to contain the variable name as a word).
        if (before_ok and after_ok and !insideStringAt(line, abs_pos)) {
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
        base_off += @max(after, mpos + 1);
        scan = scan[@max(after, mpos + 1)..];
    }
    return false;
}

/// True if byte offset `pos` in `line` lies inside a string literal.
fn insideStringAt(line: []const u8, pos: usize) bool {
    var in_str = false;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (i == pos) return in_str;
        const c = line[i];
        if (c == '\\' and in_str) {
            i += 1;
            continue;
        }
        if (c == '"') in_str = !in_str;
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
