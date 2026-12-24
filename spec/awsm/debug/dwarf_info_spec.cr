require "../../spec_helper"

# Helper to build synthetic DWARF v4 .debug_line sections for testing.
private def build_dwarf_v4_line_section(
  dirs : Array(String),
  files : Array(Tuple(String, UInt32)),
  program_bytes : Bytes,
) : Bytes
  header = IO::Memory.new
  header.write_byte(1_u8)           # minimum_instruction_length
  header.write_byte(1_u8)           # maximum_operations_per_instruction (v4)
  header.write_byte(1_u8)           # default_is_stmt
  header.write_byte((-5_i8).to_u8!) # line_base = -5
  header.write_byte(14_u8)          # line_range = 14
  header.write_byte(13_u8)          # opcode_base = 13
  # standard_opcode_lengths (12 bytes for opcodes 1..12)
  header.write(Bytes[0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1])

  dirs.each do |d|
    header.write(d.to_slice)
    header.write_byte(0_u8)
  end
  header.write_byte(0_u8) # end of include_directories

  files.each do |name, dir_idx|
    header.write(name.to_slice)
    header.write_byte(0_u8)
    Awsm::LEB128.write_u32(header, dir_idx)
    Awsm::LEB128.write_u32(header, 0_u32) # mtime
    Awsm::LEB128.write_u32(header, 0_u32) # size
  end
  header.write_byte(0_u8) # end of file_names

  header_bytes = header.to_slice

  unit = IO::Memory.new
  IO::ByteFormat::LittleEndian.encode(4_u16, unit)                    # version 4
  IO::ByteFormat::LittleEndian.encode(header_bytes.size.to_u32, unit) # header_length
  unit.write(header_bytes)
  unit.write(program_bytes)
  unit_bytes = unit.to_slice

  result = IO::Memory.new
  IO::ByteFormat::LittleEndian.encode(unit_bytes.size.to_u32, result)
  result.write(unit_bytes)
  result.to_slice.dup
end

# Helper to build synthetic DWARF v5 .debug_line sections for testing.
private def build_dwarf_v5_line_section(
  dirs : Array(String),
  files : Array(Tuple(String, UInt32)),
  program_bytes : Bytes,
) : Bytes
  header = IO::Memory.new
  header.write_byte(1_u8)           # minimum_instruction_length
  header.write_byte(1_u8)           # maximum_operations_per_instruction
  header.write_byte(1_u8)           # default_is_stmt
  header.write_byte((-5_i8).to_u8!) # line_base
  header.write_byte(14_u8)          # line_range
  header.write_byte(13_u8)          # opcode_base
  header.write(Bytes[0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1])

  # directory_entry_format: 1 entry -> DW_LNCT_path (1), DW_FORM_string (0x08)
  header.write_byte(1_u8)
  Awsm::LEB128.write_u32(header, 1_u32)
  Awsm::LEB128.write_u32(header, 0x08_u32)
  Awsm::LEB128.write_u32(header, dirs.size.to_u32)
  dirs.each do |d|
    header.write(d.to_slice)
    header.write_byte(0_u8)
  end

  # file_name_entry_format: 2 entries -> (path: string), (dir_idx: udata)
  header.write_byte(2_u8)
  Awsm::LEB128.write_u32(header, 1_u32)    # DW_LNCT_path
  Awsm::LEB128.write_u32(header, 0x08_u32) # DW_FORM_string
  Awsm::LEB128.write_u32(header, 2_u32)    # DW_LNCT_directory_index
  Awsm::LEB128.write_u32(header, 0x0F_u32) # DW_FORM_udata
  Awsm::LEB128.write_u32(header, files.size.to_u32)
  files.each do |name, dir_idx|
    header.write(name.to_slice)
    header.write_byte(0_u8)
    Awsm::LEB128.write_u32(header, dir_idx)
  end

  header_bytes = header.to_slice

  unit = IO::Memory.new
  IO::ByteFormat::LittleEndian.encode(5_u16, unit)                    # version 5
  unit.write_byte(4_u8)                                               # address_size
  unit.write_byte(0_u8)                                               # segment_selector_size
  IO::ByteFormat::LittleEndian.encode(header_bytes.size.to_u32, unit) # header_length
  unit.write(header_bytes)
  unit.write(program_bytes)
  unit_bytes = unit.to_slice

  result = IO::Memory.new
  IO::ByteFormat::LittleEndian.encode(unit_bytes.size.to_u32, result)
  result.write(unit_bytes)
  result.to_slice.dup
end

describe Awsm::Debug::DwarfInfo do
  it "gracefully handles modules without DWARF sections" do
    mod = Awsm::AST::Module.new
    dwarf = Awsm::Debug::DwarfInfo.from_module(mod)

    dwarf.has_dwarf?.should be_false
    dwarf.debug_info.should be_nil
    dwarf.debug_line.should be_nil
    dwarf.debug_str.should be_nil
    dwarf.debug_abbrev.should be_nil
    dwarf.debug_ranges.should be_nil
    dwarf.source_mapping_url.should be_nil
    dwarf.line_table.should be_empty
    dwarf.lookup(0x10_u64).should be_nil
    dwarf.string_at(0_u64).should be_nil
  end

  it "extracts DWARF custom sections and sourceMappingURL from a module" do
    mod = Awsm::AST::Module.new
    mod.custom_sections << Awsm::AST::CustomSection.new(".debug_info", Bytes[1, 2, 3])
    mod.custom_sections << Awsm::AST::CustomSection.new(".debug_str", "main\0helper\0".to_slice)
    mod.custom_sections << Awsm::AST::CustomSection.new(".debug_abbrev", Bytes[4, 5])
    mod.custom_sections << Awsm::AST::CustomSection.new(".debug_ranges", Bytes[6, 7])

    url_io = IO::Memory.new
    Awsm::Binary::Writer.new(url_io).write_name("https://example.com/app.wasm.map")
    mod.custom_sections << Awsm::AST::CustomSection.new("sourceMappingURL", url_io.to_slice)

    dwarf = Awsm::Debug::DwarfInfo.from_module(mod)
    dwarf.has_dwarf?.should be_true
    dwarf.debug_info.should eq(Bytes[1, 2, 3])
    dwarf.debug_abbrev.should eq(Bytes[4, 5])
    dwarf.debug_ranges.should eq(Bytes[6, 7])
    dwarf.source_mapping_url.should eq("https://example.com/app.wasm.map")
    dwarf.string_at(0_u64).should eq("main")
    dwarf.string_at(5_u64).should eq("helper")
    dwarf.string_at(99_u64).should be_nil
  end

  it "decodes DWARF v4 .debug_line programs and supports binary search lookup" do
    prog = IO::Memory.new
    # DW_LNE_set_address 0x10 (4 bytes)
    prog.write_byte(0_u8)
    prog.write_byte(5_u8)
    prog.write_byte(2_u8)
    IO::ByteFormat::LittleEndian.encode(0x10_u32, prog)
    # DW_LNS_advance_line +41 -> line = 1 + 41 = 42
    prog.write_byte(3_u8)
    Awsm::LEB128.write_i32(prog, 41)
    # DW_LNS_set_column 5
    prog.write_byte(5_u8)
    Awsm::LEB128.write_u32(prog, 5_u32)
    # DW_LNS_copy -> row (0x10, src/main.rs, 42, 5)
    prog.write_byte(1_u8)

    # Special opcode: advance_pc = 4, advance_line = +1 -> (0x14, src/main.rs, 43, 5)
    # opcode = (line_delta - line_base) + (line_range * addr_delta) + opcode_base
    #        = (1 - (-5)) + (14 * 4) + 13 = 6 + 56 + 13 = 75
    prog.write_byte(75_u8)

    # DW_LNS_advance_pc 8 -> 0x1C, then DW_LNE_end_sequence
    prog.write_byte(2_u8)
    Awsm::LEB128.write_u32(prog, 8_u32)
    prog.write_byte(0_u8)
    prog.write_byte(1_u8)
    prog.write_byte(1_u8)

    debug_line = build_dwarf_v4_line_section(
      dirs: ["src"],
      files: [{"main.rs", 1_u32}],
      program_bytes: prog.to_slice
    )

    dwarf = Awsm::Debug::DwarfInfo.new(debug_line: debug_line)
    dwarf.has_dwarf?.should be_true
    dwarf.line_table.size.should eq(2)

    dwarf.lookup(0x0F_u64).should be_nil

    loc1 = dwarf.lookup(0x10_u64)
    loc1.should_not be_nil
    loc1.try(&.file).should eq("src/main.rs")
    loc1.try(&.line).should eq(42_u32)
    loc1.try(&.column).should eq(5_u32)
    loc1.try(&.to_s).should eq("src/main.rs:42:5")

    # Intermediate address maps to preceding row
    loc_mid = dwarf.lookup(0x13_u64)
    loc_mid.try(&.line).should eq(42_u32)

    loc2 = dwarf.lookup(0x14_u64)
    loc2.try(&.line).should eq(43_u32)

    loc2_mid = dwarf.lookup(0x1B_u64)
    loc2_mid.try(&.line).should eq(43_u32)

    # At/past end_sequence returns nil
    dwarf.lookup(0x1C_u64).should be_nil
    dwarf.lookup(0x40_u64).should be_nil
  end

  it "decodes DWARF v5 .debug_line programs with 0-based file/dir tables" do
    prog = IO::Memory.new
    # DW_LNE_set_address 0x100
    prog.write_byte(0_u8)
    prog.write_byte(5_u8)
    prog.write_byte(2_u8)
    IO::ByteFormat::LittleEndian.encode(0x100_u32, prog)
    # DW_LNS_set_file 0 (0-based in DWARF v5)
    prog.write_byte(4_u8)
    Awsm::LEB128.write_u32(prog, 0_u32)
    # DW_LNS_advance_line +9 -> line 10
    prog.write_byte(3_u8)
    Awsm::LEB128.write_i32(prog, 9)
    # DW_LNS_set_column 3
    prog.write_byte(5_u8)
    Awsm::LEB128.write_u32(prog, 3_u32)
    # DW_LNS_copy
    prog.write_byte(1_u8)
    # DW_LNS_advance_pc 16, end_sequence
    prog.write_byte(2_u8)
    Awsm::LEB128.write_u32(prog, 16_u32)
    prog.write_byte(0_u8)
    prog.write_byte(1_u8)
    prog.write_byte(1_u8)

    debug_line = build_dwarf_v5_line_section(
      dirs: ["pkg/core"],
      files: [{"engine.zig", 0_u32}],
      program_bytes: prog.to_slice
    )

    dwarf = Awsm::Debug::DwarfInfo.new(debug_line: debug_line)
    loc = dwarf.lookup(0x108_u64)
    loc.should_not be_nil
    loc.try(&.file).should eq("pkg/core/engine.zig")
    loc.try(&.line).should eq(10_u32)
    loc.try(&.column).should eq(3_u32)
  end
end
