# Integration Plan: Single Binary for All Analyses

## Goal
Create a single `zmc` binary that can run:
- Annotation parsing
- Check-docs (documentation comment checking)
- Data flow analysis
- Borrow checking
- CFG building

All as subcommands of one executable.

## Current Architecture
- `main.zig` - entry point, just prints scaffold message
- `annotations.zig` - parses `@move`, `@consumes`, `@borrows`, `@unsafe`
- `check_docs.zig` - checks public declarations have doc comments
- `dataflow.zig` - CFG + DataFlow analysis, variable def/use tracking
- `borrowck.zig` - VarState + StateTracker for resource leak detection
- `cfg.zig` - CFG and DataFlow structs

## Status (2025-12-04)
- ✅ All build steps working: `zig build`, `zig build test`, `zig build check-docs`, `zig build dataflow`
- ✅ All modules have library APIs (public functions/structs exported)
- ✅ Modules can be imported into main module via build.zig

### Pending: CLI integration
- Update build.zig to include all modules in main executable (needs proper imports)
- Implement main.zig CLI with argument parsing, file reading, dispatch
- Test all subcommands work

### Working Alternative
The functionality is already accessible via build steps:
- `zig build check-docs` - runs documentation checking
- `zig build dataflow` - runs data flow analysis
- `zig build test` - runs tests

## Implementation Steps (remaining)

1. **Update build.zig** - Include all modules in main executable with proper `@import` paths
2. **Implement main.zig CLI** - Argument parsing, file reading, dispatch to modules
3. **Test** - All subcommands work
4. **Update docs** - Document the new CLI
