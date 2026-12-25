require "awsm-ast/conformance/driver"

# Compiles the programs in `programs` with different versions and shapes of debug
# information.
#
# Needs rustc with the wasm32-wasip1 target, and a clang (or CLANG) and wasm-ld (or
# WASM_LD) that support wasm32.
module Programs
  extend self

  SOURCES = File.join(__DIR__, "programs")
  RUST    = {
    "debug"   => %w(-g),
    "release" => %w(-g -O),
    "lines"   => %w(-C debuginfo=1 -O),
  }
  CXX = {
    "debug"   => %w(-g -O0),
    "release" => %w(-g -O2),
    "lines"   => %w(-gline-tables-only -O2),
  }

  # Returns the paths of the modules.
  def build(directory : String) : Array(String)
    modules = RUST.map do |shape, options|
      output = File.join(directory, "rust-#{shape}.wasm")
      Driver.run!("rustc", ["--target", "wasm32-wasip1", "--remap-path-prefix=#{SOURCES}=/src", File.join(SOURCES, "shapes.rs"), "-o", output] + options)
      output
    end
    clang, linker = Driver.tool("CLANG", "clang"), Driver.tool("WASM_LD", "wasm-ld")
    {4, 5}.each do |version|
      CXX.each do |shape, options|
        output = File.join(directory, "cxx-dwarf#{version}-#{shape}.wasm")
        Driver.run!(clang, ["--target=wasm32", "-c", "-ffunction-sections", "-ffile-prefix-map=#{SOURCES}=/src", "-fdebug-compilation-dir=/src",
                            File.join(SOURCES, "shapes.cc"), "-o", "#{output}.o", "-gdwarf-#{version}"] + options)
        # Not linked by clang, which might run wasm-opt on the result.
        Driver.run!(linker, ["--no-entry", "#{output}.o", "-o", output])
        modules << output
      end
    end
    modules
  end
end
