# awsm-debug

[![CI](https://github.com/awsm-cr/awsm-debug/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-debug/actions/workflows/ci.yml)

Pure-Crystal WebAssembly debugging, symbolization, DWARF inspection, and profiling utilities for the [`awsm`](https://github.com/awsm-cr) toolkit.

## Features

- **`Awsm::Debug::Symbolizer`**: Turns positions in a module into function names and source locations, including those of inlined functions, and formats backtraces.
- **`Awsm::Debug::DwarfInfo`**: Finds source locations by DWARF debug information, versions 2 to 5. Work and memory are bounded, and damaged information is ignored. Information in separate files (split DWARF, source maps) is not supported. Function names stay mangled, as in the module.
- **`Awsm::Debug::NameSection`**: Parses and writes the `name` custom section, with all subsections from 0 to 11.
- **`Awsm::Debug::Profiler` & `FunctionStats`**: Thread-safe (`Sync::RWLock` + lock-free `Atomic` counters, zero `Mutex`), per-function call/duration/gas profiler with sortable reports, formatted ASCII tables, and Speedscope JSON export.

## Installation

Add `awsm-debug` to your `shard.yml`:

```yaml
dependencies:
  awsm-debug:
    github: awsm-cr/awsm-debug
    version: ~> 0.1.0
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

### Backtraces

```crystal
require "awsm-debug"

symbolizer = Awsm::Debug::Symbolizer.new(wasm)

# Function indices, and offsets of instructions from the start of the module.
puts symbolizer.backtrace([{0_u32, 0x4d_u64}, {1_u32, 0x1cf_u64}])
# at math::divide(int, int) (/src/shapes.cc:9:63)
# at run (/src/shapes.cc:21:29)
```

With [`awsm-runtime`](https://github.com/awsm-cr/awsm-runtime), it shows where a trap happened:

```crystal
begin
  instance.call("run", [Awsm::Value.i32(3)])
rescue trap : Awsm::Error::Trap
  puts trap.message # => integer divide by zero
  puts symbolizer.backtrace(trap)
  # at math::divide(int, int) (/src/shapes.cc:9:63)
  # at run (/src/shapes.cc:21:29)
end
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

Names of functions come from the module and can contain anything. The table escapes control characters in them and shortens long ones.

## Development & Testing

```bash
shards install
crystal spec
crystal spec -Dmt
crystal tool format --check
crystal docs
```

`conformance/run.cr` compiles the programs beside it, and compares source locations all over them with those of `wasm-tools addr2line` and `llvm-symbolizer` (23 or newer). It needs rustc with the `wasm32-wasip1` target, clang and `wasm-ld`:

```bash
crystal build --release conformance/locate.cr -o locate
crystal run conformance/run.cr -- ./locate
```

## License

MIT — see [LICENSE](LICENSE).
