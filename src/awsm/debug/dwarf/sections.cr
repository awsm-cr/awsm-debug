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

    # For reading what is kept: tables, and where functions are.
    getter budget : Budget

    # For answering one question, which must not depend on those asked before.
    getter lookup : Budget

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
      # Generous for real modules, which refer to most data only once. What is spent
      # also bounds memory: a unit of work leaves at most a few dozen bytes behind.
      total = @info.size.to_i64 + @abbrev.size + @line.size + @ranges.size + @rnglists.size + @str.size + @line_str.size
      @budget = Budget.new(1_000_000_i64 + 4 * total)
      @lookup = Budget.new(LOOKUP)
    end

    # Entries, attributes and bytes of names that one question may read.
    private LOOKUP = 1_000_000_i64

    # Has to be called before each question.
    def start_lookup : Nil
      @lookup = Budget.new(LOOKUP)
    end

    protected def self.find(mod : AST::Module, name : String) : Bytes
      mod.custom_sections.find(&.name.== name).try(&.data) || Bytes.empty
    end

    # Reads the string at *offset* of a section.
    def string(section : Bytes, offset : UInt64, budget : Budget = lookup) : String
      text = Cursor.new(section, offset).string
      budget.spend(text.size)
      String.new(text).scrub
    end
  end
end
