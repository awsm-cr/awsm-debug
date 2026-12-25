# :nodoc:
module Awsm::Debug::Dwarf
  # The DWARF sections of a module. Missing ones are empty.
  class Sections
    getter info : Bytes
    getter abbrev : Bytes
    getter line : Bytes
    getter str : Bytes
    getter line_str : Bytes
    getter str_offsets : Bytes
    getter addr : Bytes
    getter ranges : Bytes
    getter rnglists : Bytes
    getter budget : Budget

    def initialize(mod : AST::Module)
      @info = Sections.find(mod, ".debug_info")
      @abbrev = Sections.find(mod, ".debug_abbrev")
      @line = Sections.find(mod, ".debug_line")
      @str = Sections.find(mod, ".debug_str")
      @line_str = Sections.find(mod, ".debug_line_str")
      @str_offsets = Sections.find(mod, ".debug_str_offsets")
      @addr = Sections.find(mod, ".debug_addr")
      @ranges = Sections.find(mod, ".debug_ranges")
      @rnglists = Sections.find(mod, ".debug_rnglists")
      # Generous for real modules, which refer to most data only once.
      total = @info.size.to_i64 + @abbrev.size + @line.size + @ranges.size + @rnglists.size
      @budget = Budget.new(1_000_000_i64 + 32 * total)
    end

    protected def self.find(mod : AST::Module, name : String) : Bytes
      mod.custom_sections.find(&.name.== name).try(&.data) || Bytes.empty
    end

    # Reads the string at *offset* of a section.
    def string(section : Bytes, offset : UInt64) : String
      String.new(Cursor.new(section, offset).string).scrub
    end
  end
end
