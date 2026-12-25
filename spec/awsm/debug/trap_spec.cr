require "../../spec_helper"
require "awsm-runtime"
require "awsm-wat"

private def trap_of(mod : Awsm::AST::Module, tier : Awsm::JIT::Tier) : Awsm::Error::Trap
  linker = Awsm::Runtime::Linker.new
  linker.define("host", "nop", -> { nil })
  compiled = Awsm::Runtime::CompiledModule.new(mod, tier)
  instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, compiled, linker)
  expect_raises(Awsm::Error::Trap) { instance.call("run") }
end

describe Awsm::Debug::Symbolizer do
  {Awsm::JIT::Tier::Baseline, Awsm::JIT::Tier::Optimized}.each do |tier|
    it "locates the instructions that led to a trap (#{tier})" do
      # Positions must count imports, unreachable code, both arms of `if` and nested blocks.
      wasm = Awsm::Binary::Encoder.encode(Awsm::Text::Parser.parse(<<-WAT))
        (module
          (import "host" "nop" (func $nop))
          (table 1 funcref)
          (elem (i32.const 0) $fail)
          (func $unused (local i32 i64) (drop (i64.const 123456789)))
          (func $fail (param i32) (local i64 f32)
            (block (br 0) (drop (i32.const 1000000)) (loop (br 0)))
            (if (local.get 0) (then (call $nop)) (else (drop (i32.const 7)) (nop)))
            (block (loop (drop (i32.div_u (local.get 0) (i32.const 0))))))
          (func $middle (call $nop) (call_indirect (param i32) (i32.const 1) (i32.const 0)))
          (func (export "run") (call $nop) (call $middle)))
        WAT
      symbolizer = Awsm::Debug::Symbolizer.new(wasm)
      trap = trap_of(Awsm::Binary::Parser.parse(wasm), tier)
      trap.frames.map(&.function).should eq([2, 3, 4])
      offsets = trap.frames.map { |frame| symbolizer.offset(frame.function, frame.position).not_nil! }
      # i32.div_u, call_indirect and call
      offsets.map { |offset| wasm[offset] }.should eq([0x6e, 0x11, 0x10])
      wasm[offsets[2], 2].should eq(Bytes[0x10, 3])
      symbolizer.backtrace(trap).lines.last.should eq("at run (0x#{offsets[2].to_s(16)})")
    end
  end

  it "has no offsets for imports, and for functions or instructions that do not exist" do
    symbolizer = Awsm::Debug::Symbolizer.new(Awsm::Binary::Encoder.encode(Awsm::Text::Parser.parse(%[(module (import "a" "b" (func)) (func nop))])))
    symbolizer.offset(0, 0).should be_nil
    symbolizer.offset(1, 0).should_not be_nil
    symbolizer.offset(1, 1).should be_nil
    symbolizer.offset(2, 0).should be_nil
    symbolizer.offset(UInt32::MAX, 0).should be_nil
  end

  # Traps of conformance/programs/shapes.cc: division by zero, and a check that was inlined.
  { 3 => {"integer divide by zero", ["at math::divide(int, int) (/src/shapes.cc:9:63)", "at run (/src/shapes.cc:21:29)"]},
   12 => {"unreachable", ["at _ZN4mathL5clampEi (/src/shapes.cc:12:16)", "at run (/src/shapes.cc:19:42)"]}}.each do |argument, (message, calls)|
    it "shows the source lines of a trap in a C++ program (#{message})" do
      wasm = File.read(File.join(__DIR__, "../../data/dwarf5.wasm")).to_slice
      mod = Awsm::Binary::Parser.parse(wasm)
      instance = Awsm::Runtime::ModuleInstance.new(Awsm::Runtime::Store.new, mod)
      trap = expect_raises(Awsm::Error::Trap, message) { instance.call("run", [Awsm::Value.i32(argument)]) }
      Awsm::Debug::Symbolizer.new(wasm).backtrace(trap).lines.should eq(calls)
    end
  end
end
