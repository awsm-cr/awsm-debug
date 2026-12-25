require "./dwarf/cursor"
require "./dwarf/sections"
require "./dwarf/form"
require "./dwarf/line_table"
require "./dwarf/unit"

module Awsm::Debug
  # A place in source code, and the function it is in.
  #
  # *function* is the name used by the linker if there is one, which most
  # languages encode more than the plain name in.
  record SourceLocation, function : String?, file : String?, line : UInt32?, column : UInt32? do
    # Writes `file:line:column`, as far as it is known.
    def to_s(io : IO) : Nil
      io << (file || "<unknown>")
      line.try { |line| io << ':' << line }
      column.try { |column| io << ':' << column } if line
    end
  end

  # Finds source code by the DWARF debug information (versions 2 to 5) in the
  # custom sections of a module.
  #
  # Reading starts with the first question. Debug information that is damaged,
  # or in separate files, is ignored as far as necessary.
  #
  # Not safe for use by several threads at once.
  class DwarfInfo
    def initialize(mod : AST::Module)
      @sections = Dwarf::Sections.new(mod)
    end

    # Whether there is any debug information.
    def empty? : Bool
      @sections.line.empty? && @sections.info.empty?
    end

    # Returns where the instruction at *address* comes from, relative to the
    # start of the contents of the code section.
    #
    # There are several places if functions were inlined: first that of the
    # instruction, then that of the call of the function that contains it, and
    # so on. Returns none if nothing is known.
    def find(address : UInt64) : Array(SourceLocation)
      @sections.start_lookup
      unit, scopes = scopes(address)
      sequence = find_sequence(address)
      row = sequence.try(&.find(address))
      table = sequence.try(&.table) || unit.try(&.line_table).try { |offset| line_tables[offset]? }
      file, line, column = row ? {row.file, row.line, row.column} : {nil, 0_u32, 0_u32}
      return row ? [location(nil, table, file, line, column)] : [] of SourceLocation if scopes.empty?

      scopes.reverse.map do |scope|
        entry = unit.try { |unit| guard { unit.entry(scope) } }
        name = unit.try { |unit| guard { unit.name(entry) } } if entry
        location = location(name, table, file, line, column)
        file, line, column = entry ? call_site(entry) : {nil, 0_u32, 0_u32}
        location
      end
    end

    # Line and column zero stand for code that does not come from any.
    private def location(function : String?, table : Dwarf::LineTable?, file : UInt64?, line : UInt32, column : UInt32) : SourceLocation
      path = guard { table.path(file) } if table && file
      return SourceLocation.new(function, path, nil, nil) if line == 0
      SourceLocation.new(function, path, line, column == 0 ? nil : column)
    end

    private def call_site(entry : Dwarf::Entry) : {UInt64?, UInt32, UInt32}
      {
        entry[Dwarf::Attribute::CallFile]?.try(&.number),
        entry[Dwarf::Attribute::CallLine]?.try(&.number.to_u32!) || 0_u32,
        entry[Dwarf::Attribute::CallColumn]?.try(&.number.to_u32!) || 0_u32,
      }
    end

    private def find_sequence(address : UInt64) : Dwarf::LineTable::Sequence?
      after = sequences.bsearch_index { |sequence| sequence.low > address } || sequences.size
      sequence = sequences[after - 1] if after > 0
      sequence if sequence && address < sequence.high
    end

    # Finds the functions that contain *address*, outermost first.
    private def scopes(address : UInt64) : {Dwarf::Unit?, Array(Dwarf::Unit::Scope)}
      units.each do |unit|
        ranges = guard { unit.ranges }
        next unless ranges && (ranges.empty? || ranges.any? { |low, high| low <= address < high })
        scopes = guard { unit.find(address) }
        return {unit, scopes} if scopes && !scopes.empty?
      end
      {nil, [] of Dwarf::Unit::Scope}
    end

    private getter units : Array(Dwarf::Unit) do
      units = [] of Dwarf::Unit
      abbreviations = {} of UInt64 => Hash(UInt64, Dwarf::Abbreviation)
      each_unit(@sections.info) { |unit, offset| units << Dwarf::Unit.new(@sections, unit, offset, abbreviations) }
      units
    end

    # Line tables by their offset in the section.
    private getter line_tables : Hash(UInt64, Dwarf::LineTable) do
      tables = {} of UInt64 => Dwarf::LineTable
      each_unit(@sections.line) { |unit, offset| tables[offset.to_u64] = Dwarf::LineTable.new(@sections, unit) }
      units.each do |unit|
        next unless table = unit.line_table.try { |offset| tables[offset]? }
        guard { table.directory = unit.directory }
      end
      tables
    end

    private getter sequences : Array(Dwarf::LineTable::Sequence) do
      line_tables.values.flat_map(&.sequences).sort_by!(&.low)
    end

    # Yields the units of a section, and carries on with the next if one is
    # malformed.
    private def each_unit(section : Bytes, & : Dwarf::Cursor, Int32 ->) : Nil
      guard do
        cursor = Dwarf::Cursor.new(section)
        until cursor.eof?
          offset = cursor.position
          unit = cursor.unit
          guard { yield unit, offset }
        end
      end
    end

    # Returns the value of the block, or `nil` if it finds malformed data.
    private def guard(&)
      yield
    rescue Dwarf::Malformed
      nil
    end
  end
end
