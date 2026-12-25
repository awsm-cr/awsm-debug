# :nodoc:
module Awsm::Debug::Dwarf
  # One unit of `.debug_line`: which source line each instruction comes from.
  class LineTable
    # The instructions from *address* to the next row come from this place.
    record Row, address : UInt64, file : UInt64, line : UInt32, column : UInt32

    # Rows for consecutive instructions, in the order of their addresses. The
    # last one only marks the end.
    record Sequence, rows : Array(Row), table : LineTable do
      def low : UInt64
        rows.first.address
      end

      def high : UInt64
        rows.last.address
      end

      # Finds the row for *address*, which must not be below `#low`.
      def find(address : UInt64) : Row
        after = rows.bsearch_index { |row| row.address > address } || rows.size
        rows[{after - 1, 0}.max]
      end
    end

    private record FileEntry, name : Value, directory : UInt64

    getter sequences = [] of Sequence

    # Directory of the compilation, which other paths may be relative to.
    property directory = ""

    @version = 0_u64
    @directories = [] of Value
    @files = [] of FileEntry

    # Parses the unit *unit* is at the start of.
    def initialize(@sections : Sections, unit : Cursor)
      @version = unit.unsigned(2)
      raise Malformed.new("Unsupported version") unless 2 <= @version <= 5
      address_size = 4_u8
      if @version >= 5
        address_size = unit.u8
        unit.u8 # Size of segment selectors.
      end
      header_size = unit.offset
      program = unit
      program.take(header_size)

      minimum_length = unit.u8
      unit.u8 if @version >= 4 # Only matters for VLIW processors.
      unit.u8                  # Whether rows start statements.
      line_base = unit.u8.to_i8!
      line_range = unit.u8
      opcode_base = unit.u8
      operand_counts = opcode_base == 0 ? Bytes.empty : unit.take(opcode_base - 1)
      @version >= 5 ? read_tables(unit, address_size) : read_old_tables(unit)
      run(program, minimum_length, line_base, line_range, opcode_base, operand_counts)
    end

    # Path of the file with a number used in this unit or in its counterpart in
    # `.debug_info`, or `nil` if there is none.
    def path(number : UInt64) : String?
      if @version < 5
        return if number == 0
        number -= 1
      end
      return unless entry = @files[number]?
      path = directory
      if entry.directory != 0 || @version >= 5
        parent = @directories[@version < 5 ? entry.directory - 1 : entry.directory]?
        path = join(path, string(parent)) if parent
      end
      join(path, string(entry.name))
    end

    private def string(value : Value) : String
      case value.form
      when .string?    then @sections.string(@sections.line, value.number)
      when .strp?      then @sections.string(@sections.str, value.number)
      when .line_strp? then @sections.string(@sections.line_str, value.number)
      else                  raise Malformed.new("Unsupported form")
      end
    end

    private def join(base : String, path : String) : String
      return path if base.empty? || path.starts_with?('/') || path.matches?(/\A([a-zA-Z]:)?\\|\A[a-zA-Z]:\//)
      separator = base.includes?('\\') && !base.includes?('/') ? '\\' : '/'
      base.ends_with?(separator) ? base + path : "#{base}#{separator}#{path}"
    end

    # Reads the tables of versions 2 to 4. Both end with an empty name.
    private def read_old_tables(unit : Cursor) : Nil
      while name = old_name(pointerof(unit))
        @directories << name
      end
      while name = old_name(pointerof(unit))
        directory = unit.uleb
        unit.uleb # Time of last modification.
        unit.uleb # Size.
        @files << FileEntry.new(name, directory)
      end
    end

    private def old_name(unit : Cursor*) : Value?
      position = unit.value.position
      name = unit.value.string
      Value.new(Form::String, position.to_u64) unless name.empty?
    end

    private def read_tables(unit : Cursor, address_size : UInt8) : Nil
      read_table(pointerof(unit), address_size) { |name, _| @directories << name }
      read_table(pointerof(unit), address_size) { |name, directory| @files << FileEntry.new(name, directory) }
    end

    # Reads a self-describing table of version 5, and yields the path and
    # directory number of each entry.
    private def read_table(unit : Cursor*, address_size : UInt8, & : Value, UInt64 ->) : Nil
      formats = Array.new(unit.value.u8.to_i32) do
        {unit.value.uleb, Form.from_value?(unit.value.uleb) || raise Malformed.new("Unknown form")}
      end
      unit.value.uleb.times do
        @sections.budget.spend(formats.size)
        start = unit.value.position
        path = nil
        directory = 0_u64
        formats.each do |content, form|
          value = Value.read(unit, form, address_size)
          case content
          when 1 then path = value
          when 2 then directory = value.number
          end
        end
        # Without this, a few bytes could announce any number of entries.
        raise Malformed.new("Empty entry") if unit.value.position == start
        yield path || raise(Malformed.new("Entry without a path")), directory
      end
    end

    # Runs the program that generates the rows.
    private def run(program : Cursor, minimum_length : UInt8, line_base : Int8, line_range : UInt8, opcode_base : UInt8, operand_counts : Bytes) : Nil
      rows = [] of Row
      row = Row.new(0, 1, 1, 0)
      until program.eof?
        opcode = program.u8
        if opcode >= opcode_base
          raise Malformed.new("Special opcode without a line range") if line_range == 0
          operation = opcode - opcode_base
          row = row.copy_with(
            address: row.address &+ (operation // line_range).to_u64 &* minimum_length,
            line: row.line &+ line_base &+ operation % line_range,
          )
          rows << row
          next
        end
        case opcode
        when 0
          extended = Cursor.new(program.take(program.uleb))
          next if extended.eof?
          case extended.u8
          when 1 # DW_LNE_end_sequence
            finish(rows << row)
            rows = [] of Row
            row = Row.new(0, 1, 1, 0)
          when 2 # DW_LNE_set_address
            row = row.copy_with(address: extended.unsigned({extended.size, 8}.min))
          end
        when 1 then rows << row
        when 2 then row = row.copy_with(address: row.address &+ program.uleb &* minimum_length)
        when 3 then row = row.copy_with(line: row.line &+ program.sleb)
        when 4 then row = row.copy_with(file: program.uleb)
        when 5 then row = row.copy_with(column: program.uleb.to_u32!)
        when 8
          raise Malformed.new("Special opcode without a line range") if line_range == 0
          row = row.copy_with(address: row.address &+ ((255_u8 - opcode_base) // line_range).to_u64 &* minimum_length)
        when 9 then row = row.copy_with(address: row.address &+ program.unsigned(2))
        else        operand_counts[opcode - 1].times { program.uleb }
        end
      end
    end

    private def finish(rows : Array(Row)) : Nil
      sequence = Sequence.new(rows, self)
      @sequences << sequence if Dwarf.live?(sequence.low) && sequence.low < sequence.high
    end
  end

  # Whether *address* can be that of code. Linkers set the addresses of functions
  # they removed to zero, or the highest numbers.
  def self.live?(address : UInt64) : Bool
    0 < address < 0xffff_fffe
  end
end
