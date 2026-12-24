require "../../spec_helper"

private def fixture(name : String) : Bytes
  File.read(File.join(__DIR__, "../../data", name)).to_slice
end

private def export(name : String, index : UInt32, kind : Awsm::Types::ExternalKind = :function) : Awsm::AST::Export
  Awsm::AST::Export.new(name, kind, index)
end

describe Awsm::Debug::Symbolizer do
  it "prefers the name section, then exports, then numbers" do
    mod = Awsm::AST::Module.new
    mod.exports << export("export_zero", 0) << export("export_one", 1) << export("again", 1) << export("memory", 2, :memory)
    names = Awsm::Debug::NameSection.new
    names.function_names[0_u32] = "debug_zero"
    mod.custom_sections << names.to_custom_section

    symbolizer = Awsm::Debug::Symbolizer.new(mod)
    symbolizer.function_name(0).should eq("debug_zero")
    symbolizer.function_name(1).should eq("export_one")
    symbolizer.function_name(2).should be_nil
    symbolizer.backtrace([{0_u32, nil}, {1_u32, 0x1f_u64}, {2_u32, nil}]).should eq(<<-TEXT)
      at debug_zero
      at export_one (0x1f)
      at func[2]
      TEXT
  end

  it "ignores a malformed name section" do
    mod = Awsm::AST::Module.new
    mod.exports << export("f", 0)
    mod.custom_sections << Awsm::AST::CustomSection.new("name", Bytes[1, 50, 1])
    Awsm::Debug::Symbolizer.new(mod).function_name(0).should eq("f")
  end

  # Built from conformance/programs/shapes.cc, with the locations that `wasm-tools addr2line` gives.
  {"dwarf4.wasm", "dwarf5.wasm"}.each do |name|
    it "finds source lines and inlined functions in #{name}" do
      symbolizer = Awsm::Debug::Symbolizer.new(fixture(name))
      # The division, called from a function that inlined the check with the trap.
      symbolizer.backtrace([{0_u32, 0x4d_u64}, {1_u32, 0x1cf_u64}]).should eq(<<-TEXT)
        at math::divide(int, int) (/src/shapes.cc:9:63)
        at run (/src/shapes.cc:21:29)
        TEXT
      frames = symbolizer.frames(1, 0x19b)
      frames.map(&.to_s).should eq(["at _ZN4mathL5clampEi (/src/shapes.cc:12:16)", "at run (/src/shapes.cc:19:42)"])
      frames.map(&.function_index).should eq([1, 1])
      frames[0].location.should eq(Awsm::Debug::SourceLocation.new("_ZN4mathL5clampEi", "/src/shapes.cc", 12, 16))
    end
  end

  it "has no source lines without the start of the code section, or outside of it" do
    mod = Awsm::Binary::Parser.parse(fixture("dwarf4.wasm"))
    Awsm::Debug::Symbolizer.new(mod).frames(0, 0x4d).map(&.location).should eq([nil])
    symbolizer = Awsm::Debug::Symbolizer.new(fixture("dwarf4.wasm"))
    {0_u64, 0x46_u64, 0xffff_ffff_u64, UInt64::MAX}.each { |offset| symbolizer.frames(0, offset).map(&.location).should eq([nil]) }
  end

  it "rejects bytes that are not a module" do
    expect_raises(Awsm::Error::ParseError) { Awsm::Debug::Symbolizer.new("not a module".to_slice) }
  end
end
