# zmc — Implementation Plan

**Repo:** `/home/frank.ittermann/github/zmc`
**Branch:** `main` (synced with fork `franky-agent/zmc` and upstream `fr12k/zmc`)
**Sync status:** ✅ Fork, clone, and upstream all synced at `ff7ec35`
**Last commit:** `ff7ec35` (Merge pull request #12 from franky-agent/main)

---

## 1. Sync / Alignment

| Target | Commit | Status |
|---|---|---|
| Local `main` | `ff7ec35` | ✅ Synced |
| Fork `main` (`franky-agent/zmc`) | `ff7ec35` | ✅ Synced |
| Origin `origin/main` (fr12k) | `ff7ec35` | ✅ Synced |

All PRs (#10, #11, #12) merged upstream.

---

## 2. Current Project State

- **Build** (`build.zig`): executable `zmc`, test step, `check-docs` step, `dataflow` step
- **Modules**: `main.zig`, `borrowck.zig`, `cfg.zig`, `dataflow.zig`, `check_docs.zig`, `annotations.zig`, `sample.zig`
- **`src/sample.zig`**: demo showing valid ownership lifecycle, double-consume bug, resource leak detection
- **`src/check_docs.zig`**: scans public declarations for `@move @consumes @borrows @unsafe` and requires doc comments
- **`src/borrowck.zig`**: `VarState`, `StateTracker`, `set()`, `checkResourceLeaks()` for unconsumed `@move`
- **`src/cfg.zig`**: `CFG` with `Node`/`Edge`, `addNode()`, `addEdge()`, `getNode()`; `DataFlow` with `VarInfo` def/use tracking
- **`src/dataflow.zig`**: `analyzeDataFlow()` parses source, builds CFG, tracks variable def/use
- **`src/annotations.zig`**: `Annot`, `Kind`, `AnnotList`, `parseAnnotations()` — parses `@move`, `@consumes`, `@borrows`, `@unsafe`
- **`src/main.zig`**: scaffold entry point

---

## 3. Implementation Status

| Phase | Status | Description |
|---|---|---|
| **A** Core Analyzer | ✅ Complete | Annotations parsing, borrow checking state tracking, docs checking |
| **B** Data Flow Analysis | ✅ Implemented | CFG with Node/Edge, DataFlow with VarInfo def/use tracking, analyzeDataFlow() |
| **C** Build System | ✅ Complete | zig build, zig build test, zig build check-docs all pass |
| **D** Testing | ✅ Passing | zig build test passes, zmc runs on sample.zig |
| **E** Documentation | ✅ Complete | docs/zmc-implementation-plan.md added |

---

## 4. Planning Document Location

Added: `docs/zmc-implementation-plan.md` — tracks sync status, project state, implementation phases (A–E), and open items.

---

## 5. Immediate Next Steps

1. All primary phases complete — repo is fully operational
2. ✅ Integrated `check-docs` and `analyzeDataFlow` output into `main.zig` 
3. ✅ Fixed critical bugs in `dataflow.zig` to ensure proper compilation and execution
4. ✅ Verified build system works: `zig build`, `zig build test`, `zig build check-docs`, `zig build dataflow`
5. Optionally: add unit tests to modules
6. Optionally: expand dataflow analysis to detect use-after-move patterns
7. Commit and push changes to main branch
8. Create PR upstream to fr12k/zmc

---

---

*Last updated: 2026-01-02 (session)*
