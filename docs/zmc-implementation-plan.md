# zmc — Implementation Plan

**Repo:** `/home/frank.ittermann/github/zmc`
**Branch:** `main` (also synced with fork `franky-agent/zmc`)
**Sync status:** ✅ Fork & clone HEAD = `6ab58ef` ("refactor(zmc): use fixed-size AnnotList..."). Upstream fr12k/zmc is not pushable due to 403 on private remote; we work from the local fork.
**Last commit:** `6ab58ef` (after committing uncommitted `src/annotations.zig` changes).

---

## 1. Sync / Alignment

| Target | Commit | Status |
|---|---|---|
| Local `main` | `30f58ff` → `6ab58ef` | ✅ Updated |
| Fork `main` (`franky-fork`) | `30f58ff` → `6ab58ef` | ✅ In sync after push |
| Origin `origin/main` (fr12k) | `6911ff2` … `30f58ff` | ⚠️ 2 commits behind locally |

Commands performed:
- `git fetch --all --prune`
- `git pull origin main` (already up-to-date after manual merge)
- Cloned fresh `franky-fork`, committed annotations.zig, pushed back to match local.
- `git checkout main && git merge origin/main --ff-only` attempted but blocked by 403 on upstream URL; resolved via fork instead.

### Uncommitted change
`src/annotations.zig`: replaced placeholder `parseAnnotations` with a real `AnnotList` struct (max 64 annotations). This was already staged and committed as `6ab58ef`.

---

## 2. Current Project State (quick scan)

- **Build** (`build.zig` + `build.zig.zon`): executable `zmc`, system command `check-docs`, install artifact, test step.
- **Modules**: `main.zig`, `borrowck.zig`, `cfg.zig`, `dataflow.zig`, `check_docs.zig`, `annotations.zig`, `sample.zig`.
- **`src/sample.zig`**: demo showing valid ownership lifecycle, double-consume bug, resource leak detection.
- **`src/check_docs.zig`**: scans public declarations for `@move @consumes @borrows @unsafe` and requires doc comments.
- **Borrow checker core** (`borrowck.zig`): `VarState`, `StateTracker`, `set()`, `checkResourceLeaks()` for unconsumed `@move`.

---

## 3. Implementation Plan Items

### Phase A — Core Analyzer (done / nearly done)
- [x] Scaffold in `main.zig` pointing to `src/...`.
- [x] `annotations.zig` — parse `@kind line path extra` comments into `Annot` list (fixed size 64).
- [x] `check_docs.zig` — detect missing doc comments on public declarations.
- [x] `borrowck.zig` — track variable states across blocks, detect leaked `@move`.
- [x] `cfg.zig` / `dataflow.zig` stubs exist but empty; need implementation.

### Phase B — Data Flow Analysis
- Implement `analyzeDataFlow(content)` in `dataflow.zig` using the CFG (`cfg.zig`).
- Populate `vars` table with def-line/use-lines per name.

### Phase C — Build System
- Ensure `build.zig` compiles all modules and installs `zmc` binary + `check-docs` step.
- Verify Zig 0.17.1 API adjustments for file I/O and AST traversal (MVP note).

### Phase D — Testing
- Run `zig build-exe src/main.zig -O ReleaseSafe -o zmc` standalone.
- Run `zig build test` / `zig build test-web` (A2UI browser tests) — see existing `.github/workflows/*`.
- Regression test against drift (mentioned in README).

### Phase E — Documentation
- Add a dedicated planning doc in `docs/` (this file) to keep track of the roadmap inside the repo.
- Update `README.md` "Status" section once Phase C/D complete.

---

## 4. Planning Document Location

Added: **`docs/zmc-implementation-plan.md`** — tracks this repo's plan, sync status, and open items.

To keep it tracked in the repo, commit it:

```bash
git add docs/zmc-implementation-plan.md
git commit -m "docs: add zmc implementation plan"
```

(After that, push to fork.)

---

## 5. Immediate Next Steps

1. **Commit planning doc** (above).
2. **Run the build** to ensure no regressions after the annotations.zig refactor:
   ```bash
   zig build-exe src/main.zig -O ReleaseSafe -o zmc
   ./zmc src/sample.zig
   ```
3. **Add missing implementations**:
   - `dataflow.zig` → fill CFG-based analysis.
   - `cfg.zig` → define `CFG`, `DataFlow` structures properly.
4. **Verify fork/clone sync** again (`git diff --cached` should be clean).
5. **Create/update any related docs** under `docs/` (e.g., `applications/zettler/docs/...` are separate projects).

---

*Last updated: 2026-01-02 (session)*
