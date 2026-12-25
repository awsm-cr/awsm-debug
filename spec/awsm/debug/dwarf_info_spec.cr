require "../../spec_helper"

private def fixture(name : String) : Awsm::AST::Module
  Awsm::Binary::Parser.parse(File.read(File.join(__DIR__, "../../data", name)).to_slice)
end

private def with_sections(sections : Hash(String, Bytes)) : Awsm::Debug::DwarfInfo
  mod = Awsm::AST::Module.new
  sections.each { |name, data| mod.custom_sections << Awsm::AST::CustomSection.new(name, data) }
  Awsm::Debug::DwarfInfo.new(mod)
end

# A version 5 unit of `.debug_line` with these tables and program.
private def line_unit(tables : Bytes, program : Bytes = Bytes.empty) : Bytes
  header = Bytes[1, 1, 1, 0xfb, 14, 13, 0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1] + tables
  unit = Bytes[5, 0, 4, 0, header.size, 0, 0, 0] + header + program
  Bytes[unit.size, 0, 0, 0] + unit
end

private def little(number : Int, size : Int32) : Bytes
  Bytes.new(size) { |i| (number >> (8 * i)).to_u8! }
end

private def info_unit(entries : Bytes, table : Int = 0) : Bytes
  unit = Bytes[4, 0] + little(table, 4) + Bytes[4] + entries
  little(unit.size, 4) + unit
end

# *depth* functions inlined into each other at the addresses 1 to 1000, all with
# one name of *size* bytes.
private def inlined(depth : Int32, size : Int32) : Awsm::Debug::DwarfInfo
  place = Bytes[0x11, 0x01, 0x12, 0x06, 0, 0] # Attributes: start and length.
  range = little(1, 4) + little(1000, 4)
  entries = IO::Memory.new
  entries.write(Bytes[1] + range)
  depth.times { entries.write(Bytes[2, 0, 0, 0, 0] + range) }
  with_sections({
    ".debug_abbrev" => Bytes[1, 0x11, 1] + place + Bytes[2, 0x1d, 1, 0x03, 0x0e] + place + Bytes[0],
    ".debug_info"   => info_unit(entries.to_slice),
    ".debug_str"    => Bytes.new(size, 'a'.ord.to_u8) + Bytes[0],
  })
end

describe Awsm::Debug::DwarfInfo do
  it "is empty without debug information" do
    info = with_sections({"name" => Bytes[0]})
    info.empty?.should be_true
    info.find(1).should be_empty
    Awsm::Debug::DwarfInfo.new(fixture("dwarf4.wasm")).empty?.should be_false
  end

  it "works with a line table alone" do
    # One directory "d" and file "f", then rows at 0x10 (line 3) and the end at 0x12.
    tables = Bytes[1, 1, 8, 1, 'd'.ord, 0, 2, 1, 8, 2, 11, 1, 'f'.ord, 0, 0]
    program = Bytes[0, 5, 2, 0x10, 0, 0, 0, 3, 2, 4, 0, 5, 7, 1, 2, 2, 0, 1, 1]
    info = with_sections({".debug_line" => line_unit(tables, program)})
    info.find(0x11).should eq([Awsm::Debug::SourceLocation.new(nil, "d/f", 3, 7)])
    info.find(0x11)[0].to_s.should eq("d/f:3:7")
    info.find(0x0f).should be_empty
    info.find(0x12).should be_empty
  end

  it "ignores functions the linker removed" do
    tables = Bytes[1, 1, 8, 1, 'd'.ord, 0, 2, 1, 8, 2, 11, 1, 'f'.ord, 0, 0]
    program = Bytes[0, 5, 2, 0, 0, 0, 0, 4, 0, 1, 2, 100, 0, 1, 1]
    with_sections({".debug_line" => line_unit(tables, program)}).find(0x10).should be_empty
  end

  it "rejects tables that announce endless entries without contents" do
    endless = Bytes[0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 1]
    {Bytes[0] + endless, Bytes[1, 1, 0x19] + endless}.each do |tables|
      with_sections({".debug_line" => line_unit(tables)}).find(1).should be_empty
    end
  end

  it "gives up on information that takes too much work" do
    # An entry with many attributes that take no space, used by every byte.
    abbreviation = Bytes[1, 0x11, 1, 0, 0, 2, 0x2e, 0] + Bytes.new(200_000) { |i| i.even? ? 0x3f_u8 : 0x19_u8 } + Bytes[0, 0, 0]
    unit = Bytes[4, 0, 0, 0, 0, 0, 4, 1] + Bytes.new(200_000, 2)
    size = Bytes.new(4)
    IO::ByteFormat::LittleEndian.encode(unit.size.to_u32, size)
    info = with_sections({".debug_abbrev" => abbreviation, ".debug_info" => size + unit})
    elapsed = Time.measure { info.find(1).should be_empty }
    # Without a limit this takes hours. With it, seconds at most, even on a busy machine.
    elapsed.should be < 1.minute
  end

  it "bounds how many functions are within each other, and the size of their names" do
    inlined(100, 10).find(5).map(&.function).should eq(["a" * 10] * 100)
    inlined(5000, 1).find(5).should be_empty
    names = inlined(200, 100_000).find(5).map(&.function)
    names.size.should eq(200)
    names.compact.sum(&.size).should be <= 1_000_000
  end

  it "answers any number of questions" do
    info = inlined(100, 1000)
    30.times { info.find(5).count(&.function).should eq(100) }
  end

  it "bounds the memory for tables that overlap" do
    count = 4000
    abbreviations, units = IO::Memory.new, IO::Memory.new
    count.times do |i|
      abbreviations.write(Bytes[(i & 0x7f) | 0x80, i >> 7, 0x2e, 0, 0, 0])
      units.write(info_unit(Bytes[0], i * 6))
    end
    abbreviations.write_byte(0)
    info = with_sections({".debug_abbrev" => abbreviations.to_slice, ".debug_info" => units.to_slice})
    before = GC.stats.total_bytes
    info.find(1).should be_empty
    # Without a limit it is more than a gigabyte.
    (GC.stats.total_bytes - before).should be < 200_000_000
  end

  it "survives any damage" do
    random = Random.new(1)
    {"dwarf4.wasm", "dwarf5.wasm"}.each do |name|
      mod = fixture(name)
      sections = mod.custom_sections.select(&.name.starts_with?(".debug_"))
      1000.times do
        damaged = sections.to_h { |section| {section.name, section.data.dup} }
        random.rand(1..4).times do
          data = damaged.values.sample(random)
          data[random.rand(data.size)] = {0_u8, 0x7f_u8, 0x80_u8, 0xff_u8, random.rand(UInt8)}.sample(random)
        end
        damaged[damaged.keys.sample(random)] = Bytes.empty if random.rand(10) == 0
        info = with_sections(damaged)
        (0_u64..0x1c0_u64).step(9) { |address| info.find(address).each(&.to_s) }
      end
    end
  end
end
