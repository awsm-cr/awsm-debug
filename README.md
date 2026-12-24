# awsm-debug

> [!WARNING]
> **Experimental.** It works standalone, but is **not** yet connected to runtime traps.

[![CI](https://github.com/awsm-cr/awsm-debug/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-debug/actions/workflows/ci.yml)

Pure-Crystal WebAssembly debugging, symbolization, DWARF inspection, and profiling utilities for the [`awsm`](https://github.com/awsm-cr) toolkit.

## Features

- **`Awsm::Debug::NameSection`**: Full WebAssembly `name` custom section parser & encoder supporting subsections 0–9 (module, function, local, label, type, table, memory, global, element, and data names) with lossless binary round-tripping.
- **`Awsm::Debug::DwarfInfo`**: Extracts DWARF custom sections (`.debug_info`, `.debug_line`, `.debug_str`, `.debug_abbrev`, `.debug_ranges`, `sourceMappingURL`) from `Awsm::AST::Module`, decodes DWARF v2–v5 `.debug_line` line-number programs into a binary-searchable `SourceLocation` table, and resolves `.debug_str` null-terminated strings.
- **`Awsm::Debug::Symbolizer` & `StackFrame`**: Resolves `(func_index, code_offset)` pairs into human-readable `StackFrame`s combining `NameSection`, module exports fallback, and `DwarfInfo` source locations, with formatted backtrace generation.
- **`Awsm::Debug::Profiler` & `FunctionStats`**: Thread-safe (`Sync::RWLock` + lock-free `Atomic` counters, zero `Mutex`), per-function call/duration/gas profiler with sortable reports, formatted ASCII tables, and Speedscope JSON export.

## Installation

Add `awsm-debug` to your `shard.yml`:

```yaml
dependencies:
  awsm-debug:
    github: awsm-cr/awsm-debug
```

Run `shards install`.

## Usage

### Parsing & Encoding the `name` Custom Section

```crystal
require "awsm-debug"

names = Awsm::Debug::NameSection.new(module_name: "calculator")
names.function_names[0_u32] = "add"
names.function_names[1_u32] = "sub"
names.local_names[0_u32] = {0_u32 => "lhs", 1_u32 => "rhs"}

# Encode to a WebAssembly custom section and parse back
custom_section = names.to_custom_section
parsed = Awsm::Debug::NameSection.parse(custom_section.data)
puts parsed.module_name        # => "calculator"
puts parsed.function_names[0]  # => "add"
```

### Inspecting DWARF Debug Information

```crystal
require "awsm-debug"

dwarf = Awsm::Debug::DwarfInfo.from_module(mod)
if dwarf.has_dwarf?
  if loc = dwarf.lookup(0x42_u64)
    puts "#{loc.file}:#{loc.line}:#{loc.column}"
  end
end
```

### Symbolizing Stack Frames & Backtraces

```crystal
require "awsm-debug"

symbolizer = Awsm::Debug::Symbolizer.from_module(mod)
backtrace = symbolizer.format_backtrace([
  {0_u32, 0x42_u64},
  {1_u32, nil},
])
puts backtrace
# =>   at add (src/calc.rs:12:5)
# =>   at sub
```

### Profiling Functions

```crystal
require "awsm-debug"

profiler = Awsm::Debug::Profiler.new

result = profiler.measure(0_u32, gas: 150_u64) do
  # execute WebAssembly function
  42
end

puts profiler.format_report(symbolizer)
File.write("profile.speedscope.json", profiler.to_speedscope_json(symbolizer))
```

## Development & Testing

```bash
shards install
crystal spec
crystal spec -Dmt
crystal tool format --check
crystal docs
```

## License

MIT — see [LICENSE](LICENSE).
