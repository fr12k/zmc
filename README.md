# zmc - Comment-Driven Static Analyzer for Zig

A practical static analyzer that uses structured doc-comments to enforce Rust-like ownership and borrowing guarantees in Zig code, without modifying the Zig compiler or breaking compatibility with standard Zig tools.

## Features

- **@move**: Marks types as affine (move-only)
- **@consumes**: Marks functions that consume their arguments
- **@borrows**: Tracks shared vs mutable borrows and lifetimes
- **@unsafe**: Whitelists low-level operations with audit reasons

## Quick Start

### As a standalone binary (CLI)
```bash
zig build-exe src/main.zig -O ReleaseSafe -o zmc
./zmc src/sample.zig
```

### As a build.zig dependency
```zig
const std = @import("std");

pub const Build = struct {
    pub fn init() !void {
        const b = &std.Build.Module.CreateOptions{};
        
        // Add zmc executable
        const zmc = b.addExecutable(.{
            .name = "zmc",
            .root_module = b,
        });
        
        // Or add as library module
        // const zmc_lib = b.addModule("zmc", .{ .source_file = "src/main.zig" });
        // b.addImport("zmc", zmc_lib);
    }
};
```

### As a Zig package dependency
```zig
# In your build.zig.zon
dependencies: {
    zmc = "0.1.0",
}
```

```zig
// In your build.zig
const zmc = b.dependency("zmc", b.version("0.1.0"));
const zmc_mod = zmc.module("zmc");
b.root_module.addImport("zmc", zmc_mod);
```

## Usage

```bash
zig build-exe src/main.zig -O ReleaseSafe
./main src/sample.zig
```

## Example

```zig
const std = @import("std");

/// @move
pub const SafeBuffer = struct {
    len: usize,

    /// @consumes(self)
    pub fn deinit(self: SafeBuffer) void {
        _ = self;
    }
};

pub fn main() void {
    var buf = SafeBuffer{ .len = 16 };
    buf.deinit();  // OK: consumed
    // buf.len;    // ERROR: use after move
}
```

## Test Cases

See `src/sample.zig` for test cases covering:
- Valid ownership lifecycle
- Use-after-move bugs
- Double-consume bugs
- Unconsumed @move leaks

## Integration Examples

### 1. Standalone CLI tool
```bash
# Build
zig build-exe src/main.zig -O ReleaseSafe -o zmc

# Run
./zmc path/to/your/file.zig
```

### 2. Build dependency in another project
```zig
// build.zig
const std = @import("std");

pub const Build = struct {
    pub fn init(b: *std.Build) !void {
        const zmc = b.dependency("zmc", b.version("0.1.0"));
        const zmc_bin = zmc.artifact("zmc");
        
        const test = b.addTest(.{
            .root_module = b,
        });
        test.dependOn(zmc_bin);
    }
};
```

### 3. Library integration
```zig
// build.zig
const std = @import("std");

pub const Build = struct {
    pub fn init(b: *std.Build) !void {
        const zmc = b.dependency("zmc", b.version("0.1.0"));
        const zmc_module = zmc.module("zmc");
        
        const exe = b.addExecutable(.{
            .name = "myapp",
            .root_module = b,
        });
        exe.root_module.addImport("zmc", zmc_module);
    }
};
```

## Status

MVP scaffold - core analyzer logic needs Zig 0.17.1 API adjustments for file I/O and AST traversal.
