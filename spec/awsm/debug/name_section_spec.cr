require "../../spec_helper"

describe Awsm::Debug::NameSection do
  it "rejects sizes that do not fit in the section" do
    {Bytes[0, 0xff, 0xff, 0xff, 0xff, 0x07], Bytes[0, 0xff, 0xff, 0xff, 0xff, 0x0f], Bytes[1, 2, 0]}.each do |data|
      expect_raises(Awsm::Error::MalformedSection) { Awsm::Debug::NameSection.parse(data) }
    end
  end

  it "round-trips all subsections" do
    names = Awsm::Debug::NameSection.new(module_name: "calculator")
    names.function_names[0_u32] = "add"
    names.function_names[2_u32] = "mul"
    names.function_names[1_u32] = "sub"

    names.local_names[0_u32] = {0_u32 => "lhs", 1_u32 => "rhs"}
    names.local_names[1_u32] = {0_u32 => "a", 1_u32 => "b"}

    names.label_names[0_u32] = {0_u32 => "loop_start", 1_u32 => "done"}
    names.type_names[0_u32] = "binop_i32"
    names.table_names[0_u32] = "dispatch_table"
    names.memory_names[0_u32] = "heap"
    names.global_names[0_u32] = "stack_ptr"
    names.elem_names[0_u32] = "callbacks"
    names.data_names[0_u32] = "rodata"
    names.field_names[2_u32] = {1_u32 => "next"}
    names.tag_names[0_u32] = "error"

    bytes = names.to_bytes
    parsed = Awsm::Debug::NameSection.parse(bytes)

    parsed.should eq(names)
    parsed.module_name.should eq("calculator")
    parsed.function_names.should eq({0_u32 => "add", 1_u32 => "sub", 2_u32 => "mul"})
    parsed.local_names[0_u32].should eq({0_u32 => "lhs", 1_u32 => "rhs"})
    parsed.label_names[0_u32].should eq({0_u32 => "loop_start", 1_u32 => "done"})
    parsed.type_names[0_u32].should eq("binop_i32")
    parsed.table_names[0_u32].should eq("dispatch_table")
    parsed.memory_names[0_u32].should eq("heap")
    parsed.global_names[0_u32].should eq("stack_ptr")
    parsed.elem_names[0_u32].should eq("callbacks")
    parsed.data_names[0_u32].should eq("rodata")
    parsed.field_names[2_u32].should eq({1_u32 => "next"})
    parsed.tag_names[0_u32].should eq("error")
  end

  it "round-trips through Awsm::AST::CustomSection and Awsm::AST::Module" do
    names = Awsm::Debug::NameSection.new(module_name: "mod_a")
    names.function_names[0_u32] = "entry"

    mod = Awsm::AST::Module.new
    Awsm::Debug::NameSection.from_module(mod).should be_nil

    custom = names.to_custom_section
    custom.name.should eq("name")
    mod.custom_sections << custom

    extracted = Awsm::Debug::NameSection.from_module(mod)
    extracted.should eq(names)
  end

  it "encodes empty NameSection to empty bytes and parses empty bytes" do
    empty = Awsm::Debug::NameSection.new
    bytes = empty.to_bytes
    bytes.empty?.should be_true

    parsed = Awsm::Debug::NameSection.parse(Bytes.empty)
    parsed.should eq(empty)
  end

  it "skips unknown subsection IDs gracefully" do
    io = IO::Memory.new
    writer = Awsm::Binary::Writer.new(io)

    # Unknown subsection ID 42 with 3 bytes payload
    writer.write_byte(42_u8)
    writer.write_u32(3_u32)
    writer.write_bytes(Bytes[0xAA, 0xBB, 0xCC])

    # Known subsection 1 (function names)
    known = Awsm::Debug::NameSection.new
    known.function_names[5_u32] = "after_unknown"
    writer.write_bytes(known.to_bytes)

    parsed = Awsm::Debug::NameSection.parse(io.to_slice)
    parsed.function_names.should eq({5_u32 => "after_unknown"})
  end

  it "raises MalformedSection on truncated subsection payload" do
    # Subsection 1 claiming 50 bytes, but only 2 bytes follow
    bad = Bytes[1_u8, 50_u8, 0x01_u8, 0x00_u8]
    expect_raises(Awsm::Error::MalformedSection) do
      Awsm::Debug::NameSection.parse(bad)
    end
  end
end
