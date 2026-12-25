# :nodoc:
module Awsm::Debug::Dwarf
  # Kinds of entries that matter here.
  module Tag
    COMPILE_UNIT       = 0x11_u64
    INLINED_SUBROUTINE = 0x1d_u64
    SUBPROGRAM         = 0x2e_u64
  end

  # Attributes that matter here.
  enum Attribute : UInt64
    Name            =   0x03
    StmtList        =   0x10
    LowPc           =   0x11
    HighPc          =   0x12
    CompDir         =   0x1b
    AbstractOrigin  =   0x31
    Specification   =   0x47
    Ranges          =   0x55
    CallColumn      =   0x57
    CallFile        =   0x58
    CallLine        =   0x59
    LinkageName     =   0x6e
    StrOffsetsBase  =   0x72
    AddrBase        =   0x73
    RnglistsBase    =   0x74
    MipsLinkageName = 0x2007
  end

  # Describes the layout of similar entries.
  record Abbreviation, tag : UInt64, children : Bool, attributes : Array({UInt64, Form, Int64}) do
    # What an abbreviation costs in addition, because it stays in memory. Units can
    # refer to any part of one table, and each gets a table of its own.
    private RETAINED = 8

    # Reads the table at *offset* of `.debug_abbrev`.
    def self.read_table(sections : Sections, offset : UInt64) : Hash(UInt64, Abbreviation)
      table = {} of UInt64 => Abbreviation
      cursor = Cursor.new(sections.abbrev, offset)
      while (code = cursor.uleb) != 0
        tag = cursor.uleb
        children = cursor.u8 != 0
        attributes = [] of {UInt64, Form, Int64}
        loop do
          sections.budget.spend(1)
          attribute, number = cursor.uleb, cursor.uleb
          break if attribute == 0 && number == 0
          form = Form.from_value?(number) || raise Malformed.new("Unknown form")
          attributes << {attribute, form, form.implicit_const? ? cursor.sleb : 0_i64}
        end
        sections.budget.spend(RETAINED)
        table[code] = Abbreviation.new(tag, children, attributes)
      end
      table
    end
  end

  # A debugging information entry.
  record Entry, tag : UInt64, children : Bool, offset : Int32, attributes : Hash(Attribute, Value) do
    def []?(attribute : Attribute) : Value?
      attributes[attribute]?
    end
  end

  # One unit of `.debug_info`: the functions of a source file.
  class Unit
    # Instructions that belong to a function, or to a copy of it inlined into
    # another one. *depth* is higher for functions inside of others.
    # Entries take much more memory than data, so only the *position* is kept.
    record Scope, low : UInt64, high : UInt64, depth : Int32, position : Int32 do
      def includes?(address : UInt64) : Bool
        low <= address < high
      end
    end

    # Offset of this unit in `.debug_info`.
    getter offset : Int32

    getter version : UInt64

    # Longest chain of entries that refer to another for their name.
    private MAX_REFERENCES = 8

    # Most functions around an instruction. Compilers stay far below that.
    private MAX_SCOPES = 256

    @address_size = 4_u8
    @entries : Cursor
    @abbreviations : Hash(UInt64, Abbreviation)
    @root : Entry

    # Reads the header and first entry of a unit. *unit* is at the start of it,
    # behind the length, and *offset* where that begins.
    def initialize(@sections : Sections, unit : Cursor, @offset : Int32, tables : Hash(UInt64, Hash(UInt64, Abbreviation)))
      @version = unit.unsigned(2)
      raise Malformed.new("Unsupported version") unless 2 <= @version <= 5
      if @version >= 5
        type = unit.u8
        @address_size = unit.u8
        table = unit.offset
        case type
        when 4, 5 then unit.take(8)                    # Skeleton and split units.
        when 2, 6 then unit.take(unit.wide? ? 16 : 12) # Type units.
        end
      else
        table = unit.offset
        @address_size = unit.u8
      end
      @abbreviations = tables[table] ||= Abbreviation.read_table(@sections, table)
      @entries = unit
      @root = uninitialized Entry
      @root = read(pointerof(unit)) || raise Malformed.new("Empty unit")
      @entries = unit
    end

    # Directory the paths in the line table are relative to.
    def directory : String
      @root[Attribute::CompDir]?.try { |value| string(value, @sections.budget) } || ""
    end

    # Offset of the line table in `.debug_line`.
    def line_table : UInt64?
      @root[Attribute::StmtList]?.try(&.number)
    end

    # Where the instructions of the unit are. Empty if it does not say.
    getter ranges : Array({UInt64, UInt64}) { ranges(@root) }

    # Functions of the unit that contain *address*, outermost first.
    def find(address : UInt64) : Array(Scope)
      found = scopes.select(&.includes?(address)).sort_by!(&.depth).uniq!(&.depth)
      raise Malformed.new("Too many functions within each other") if found.size > MAX_SCOPES
      found
    end

    # The entry that a scope comes from.
    def entry(scope : Scope) : Entry
      entry_at(scope.position) || raise Malformed.new("Missing entry")
    end

    # Name of a function: the unique one for the linker if possible.
    def name(entry : Entry, references : Int32 = 0) : String?
      {Attribute::LinkageName, Attribute::MipsLinkageName, Attribute::Name}.each do |attribute|
        entry[attribute]?.try { |value| return string(value) }
      end
      return if references == MAX_REFERENCES
      reference = entry[Attribute::AbstractOrigin]? || entry[Attribute::Specification]?
      follow(reference).try { |target| name(target, references + 1) } if reference
    end

    private getter scopes : Array(Scope) { read_scopes }

    private def read_scopes : Array(Scope)
      scopes = [] of Scope
      cursor = @entries
      return scopes unless @root.children
      depth = 1
      until depth == 0 || cursor.eof?
        entry = read(pointerof(cursor))
        unless entry
          depth -= 1
          next
        end
        if entry.tag.in?(Tag::SUBPROGRAM, Tag::INLINED_SUBROUTINE)
          ranges(entry).each do |low, high|
            scopes << Scope.new(low, high, depth, entry.offset) if Dwarf.live?(low) && low < high
          end
        end
        depth += 1 if entry.children
      end
      scopes
    end

    # Reads the next entry, or `nil` at the end of a list of children.
    private def read(cursor : Cursor*, budget : Budget = @sections.budget) : Entry?
      offset = cursor.value.position
      budget.spend(1)
      code = cursor.value.uleb
      return if code == 0
      abbreviation = @abbreviations[code]? || raise Malformed.new("Unknown abbreviation")
      budget.spend(abbreviation.attributes.size)
      attributes = nil
      abbreviation.attributes.each do |number, form, constant|
        value = Value.read(cursor, form, @address_size, constant)
        if attribute = Attribute.from_value?(number)
          (attributes ||= {} of Attribute => Value)[attribute] = value
        end
      end
      Entry.new(abbreviation.tag, abbreviation.children, offset, attributes || NO_ATTRIBUTES)
    end

    private NO_ATTRIBUTES = {} of Attribute => Value

    # The entry a reference points to, if it is in this unit.
    private def follow(reference : Value) : Entry?
      offset = reference.form.ref_addr? ? reference.number : reference.number &+ @offset
      return unless @entries.position <= offset < @entries.position + @entries.size
      entry_at(offset)
    end

    private def entry_at(position : Int) : Entry?
      cursor = @entries
      cursor.take(position - cursor.position)
      read(pointerof(cursor), @sections.lookup)
    end

    private def ranges(entry : Entry) : Array({UInt64, UInt64})
      if value = entry[Attribute::Ranges]?
        return @version >= 5 ? read_ranges(value) : read_old_ranges(value)
      end
      low = entry[Attribute::LowPc]?.try { |bound| address(bound) }
      return [] of {UInt64, UInt64} unless low && (value = entry[Attribute::HighPc]?)
      absolute = value.form.addr? || value.form.addrx? || value.form.addrx1? || value.form.addrx2? || value.form.addrx3? || value.form.addrx4?
      [{low, absolute ? address(value) : low &+ value.number}]
    end

    # Address that those in lists of ranges are relative to.
    private def base : UInt64
      @root[Attribute::LowPc]?.try { |value| address(value) } || 0_u64
    end

    # Reads a list of `.debug_ranges`, used up to version 4.
    private def read_old_ranges(value : Value) : Array({UInt64, UInt64})
      ranges = [] of {UInt64, UInt64}
      base = base()
      highest = @address_size >= 8 ? UInt64::MAX : (1_u64 << (@address_size * 8)) - 1
      cursor = Cursor.new(@sections.ranges, value.number)
      loop do
        @sections.budget.spend(1)
        low, high = cursor.unsigned(@address_size), cursor.unsigned(@address_size)
        return ranges if low == 0 && high == 0
        if low == highest
          base = high
        elsif Dwarf.live?(low &+ base)
          ranges << {low &+ base, high &+ base}
        end
      end
    end

    # Reads a list of `.debug_rnglists`.
    private def read_ranges(value : Value) : Array({UInt64, UInt64})
      ranges = [] of {UInt64, UInt64}
      base = base()
      offset = value.number
      if value.form.rnglistx?
        start = base_of(Attribute::RnglistsBase)
        offset = start &+ indexed(@sections.rnglists, start, offset, @entries.wide? ? 8 : 4)
      end
      cursor = Cursor.new(@sections.rnglists, offset)
      loop do
        @sections.budget.spend(1)
        range = case cursor.u8
                when 0 then return ranges
                when 1 then base = address_at(cursor.uleb); nil
                when 2 then {address_at(cursor.uleb), address_at(cursor.uleb)}
                when 3
                  low = address_at(cursor.uleb)
                  {low, low &+ cursor.uleb}
                when 4 then {base &+ cursor.uleb, base &+ cursor.uleb}
                when 5 then base = cursor.unsigned(@address_size); nil
                when 6 then {cursor.unsigned(@address_size), cursor.unsigned(@address_size)}
                when 7
                  low = cursor.unsigned(@address_size)
                  {low, low &+ cursor.uleb}
                else raise Malformed.new("Unknown range")
                end
        ranges << range if range && Dwarf.live?(range[0])
      end
    end

    private def address(value : Value) : UInt64
      value.form.addr? ? value.number : address_at(value.number)
    end

    private def address_at(index : UInt64) : UInt64
      indexed(@sections.addr, base_of(Attribute::AddrBase), index, @address_size.to_i32)
    end

    # Text of an attribute of an entry.
    private def string(value : Value, budget : Budget = @sections.lookup) : String
      case value.form
      when .string?    then @sections.string(@sections.info, value.number, budget)
      when .strp?      then @sections.string(@sections.str, value.number, budget)
      when .line_strp? then @sections.string(@sections.line_str, value.number, budget)
      when .strx?, .strx1?, .strx2?, .strx3?, .strx4?
        offset = indexed(@sections.str_offsets, base_of(Attribute::StrOffsetsBase), value.number, @entries.wide? ? 8 : 4)
        @sections.string(@sections.str, offset, budget)
      else raise Malformed.new("Unsupported form")
      end
    end

    private def base_of(attribute : Attribute) : UInt64
      @root[attribute]?.try(&.number) || 0_u64
    end

    # Reads element *index* of the table at *base*.
    private def indexed(section : Bytes, base : UInt64, index : UInt64, size : Int32) : UInt64
      raise Malformed.new("Offset out of bounds") if index > section.size
      Cursor.new(section, base &+ index * size).unsigned(size)
    end
  end
end
