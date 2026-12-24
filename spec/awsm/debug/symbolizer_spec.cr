require "../../spec_helper"

describe Awsm::Debug::Symbolizer do
  it "formats StackFrame with full location, line-only, name-only, and anonymous" do
    f1 = Awsm::Debug::StackFrame.new(0_u32, "my_func", "src/main.rs", 42_u32, 5_u32)
    f1.to_s.should eq("  at my_func (src/main.rs:42:5)")

    f2 = Awsm::Debug::StackFrame.new(1_u32, "helper", "src/lib.rs", 10_u32, 0_u32)
    f2.to_s.should eq("  at helper (src/lib.rs:10)")

    f3 = Awsm::Debug::StackFrame.new(2_u32, "exported_fn")
    f3.to_s.should eq("  at exported_fn")

    f4 = Awsm::Debug::StackFrame.new(3_u32)
    f4.to_s.should eq("  at func[3]")
  end

  it "prefers NameSection over exports, falls back to exports, then func[N]" do
    mod = Awsm::AST::Module.new
    mod.exports << Awsm::AST::Export.new("export_zero", Awsm::Types::ExternalKind::Function, 0_u32)
    mod.exports << Awsm::AST::Export.new("export_one", Awsm::Types::ExternalKind::Function, 1_u32)
    mod.exports << Awsm::AST::Export.new("memory", Awsm::Types::ExternalKind::Memory, 0_u32)

    names = Awsm::Debug::NameSection.new
    names.function_names[0_u32] = "debug_zero"
    mod.custom_sections << names.to_custom_section

    sym = Awsm::Debug::Symbolizer.from_module(mod)
    sym.function_name(0_u32).should eq("debug_zero")
    sym.function_name(1_u32).should eq("export_one")
    sym.function_name(2_u32).should be_nil

    bt = sym.format_backtrace([
      {0_u32, nil},
      {1_u32, nil},
      {2_u32, nil},
    ])
    bt.should eq("  at debug_zero\n  at export_one\n  at func[2]")
  end

  it "attaches DWARF source locations when code_offset is provided" do
    prog = IO::Memory.new
    # DW_LNE_set_address 0x20
    prog.write_byte(0_u8)
    prog.write_byte(5_u8)
    prog.write_byte(2_u8)
    IO::ByteFormat::LittleEndian.encode(0x20_u32, prog)
    # line = 1 + 41 = 42, col = 5
    prog.write_byte(3_u8)
    Awsm::LEB128.write_i32(prog, 41)
    prog.write_byte(5_u8)
    Awsm::LEB128.write_u32(prog, 5_u32)
    prog.write_byte(1_u8) # copy

    # Build minimal DWARF v4 .debug_line
    header = IO::Memory.new
    header.write_byte(1_u8)
    header.write_byte(1_u8)
    header.write_byte(1_u8)
    header.write_byte((-5_i8).to_u8!)
    header.write_byte(14_u8)
    header.write_byte(13_u8)
    header.write(Bytes[0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1])
    header.write("src\0\0".to_slice)
    header.write("main.rs\0".to_slice)
    Awsm::LEB128.write_u32(header, 1_u32)
    Awsm::LEB128.write_u32(header, 0_u32)
    Awsm::LEB128.write_u32(header, 0_u32)
    header.write_byte(0_u8)

    unit = IO::Memory.new
    IO::ByteFormat::LittleEndian.encode(4_u16, unit)
    IO::ByteFormat::LittleEndian.encode(header.to_slice.size.to_u32, unit)
    unit.write(header.to_slice)
    unit.write(prog.to_slice)

    sec = IO::Memory.new
    IO::ByteFormat::LittleEndian.encode(unit.to_slice.size.to_u32, sec)
    sec.write(unit.to_slice)

    mod = Awsm::AST::Module.new
    mod.exports << Awsm::AST::Export.new("my_func", Awsm::Types::ExternalKind::Function, 0_u32)
    mod.custom_sections << Awsm::AST::CustomSection.new(".debug_line", sec.to_slice)

    sym = Awsm::Debug::Symbolizer.from_module(mod)
    frame = sym.symbolize(0_u32, 0x24_u64)
    frame.to_s.should eq("  at my_func (src/main.rs:42:5)")
  end
end
