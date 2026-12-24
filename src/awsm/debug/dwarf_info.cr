module Awsm::Debug
  # A resolved source code location corresponding to a WebAssembly code offset.
  #
  # Produced by `DwarfInfo` when decoding a DWARF `.debug_line` section.
  #
  # ```
  # loc = Awsm::Debug::SourceLocation.new(0x10_u64, "src/main.rs", 42_u32, 5_u32)
  # loc.to_s # => "src/main.rs:42:5"
  # ```
  struct SourceLocation
    # Code section byte offset (program counter) for this line table entry.
    getter address : UInt64

    # Source file path (directory joined with filename when available).
    getter file : String

    # 1-based source line number (`0` indicates compiler-generated code).
    getter line : UInt32

    # 1-based source column number (`0` indicates unspecified column).
    getter column : UInt32

    # Creates a new `SourceLocation`.
    #
    # - *address*: Code section byte offset.
    # - *file*: Source file path.
    # - *line*: Source line number.
    # - *column*: Source column number.
    #
    # ```
    # loc = Awsm::Debug::SourceLocation.new(0x20_u64, "lib.c", 10_u32, 0_u32)
    # loc.line # => 10_u32
    # ```
    def initialize(@address : UInt64, @file : String, @line : UInt32, @column : UInt32)
    end

    # Formats this source location as `"file:line:column"` (or `"file:line"`
    # when `#column` is `0`).
    #
    # - *io*: Destination `IO` stream.
    # - Returns: `nil`.
    #
    # ```
    # loc = Awsm::Debug::SourceLocation.new(0x10_u64, "src/main.rs", 42_u32, 5_u32)
    # loc.to_s # => "src/main.rs:42:5"
    # ```
    def to_s(io : IO) : Nil
      io << @file << ':' << @line
      if @column > 0
        io << ':' << @column
      end
    end
  end

  # Extracts DWARF custom sections from a WebAssembly module and decodes
  # `.debug_line` (DWARF v2–v5) and `.debug_str` tables.
  #
  # Modules without DWARF sections are handled gracefully (`#has_dwarf?` returns
  # `false`, `#lookup` returns `nil`, and `#string_at` returns `nil`).
  #
  # ```
  # mod = Awsm::AST::Module.new
  # dwarf = Awsm::Debug::DwarfInfo.from_module(mod)
  # dwarf.has_dwarf? # => false
  # ```
  class DwarfInfo
    # :nodoc:
    private record LineRow,
      address : UInt64,
      file : String,
      line : UInt32,
      column : UInt32,
      end_sequence : Bool

    # Raw `.debug_info` custom section bytes, if present.
    getter debug_info : Bytes?

    # Raw `.debug_line` custom section bytes, if present.
    getter debug_line : Bytes?

    # Raw `.debug_str` custom section bytes, if present.
    getter debug_str : Bytes?

    # Raw `.debug_abbrev` custom section bytes, if present.
    getter debug_abbrev : Bytes?

    # Raw `.debug_ranges` custom section bytes, if present.
    getter debug_ranges : Bytes?

    # Source map URL extracted from the `sourceMappingURL` custom section, if present.
    getter source_mapping_url : String?

    # Decoded `.debug_line` source locations sorted by ascending `#address`.
    getter line_table : Array(SourceLocation)

    @debug_line_str : Bytes?
    @rows : Array(LineRow)

    # Creates a new `DwarfInfo` from raw DWARF custom section slices.
    #
    # When *debug_line* is provided, its DWARF v2–v5 line-number programs are
    # decoded immediately into `#line_table`.
    #
    # - *debug_info*: Raw `.debug_info` section bytes.
    # - *debug_line*: Raw `.debug_line` section bytes.
    # - *debug_str*: Raw `.debug_str` section bytes.
    # - *debug_abbrev*: Raw `.debug_abbrev` section bytes.
    # - *debug_ranges*: Raw `.debug_ranges` section bytes.
    # - *source_mapping_url*: Optional source map URL string.
    # - *debug_line_str*: Optional `.debug_line_str` bytes (used by DWARF v5).
    #
    # ```
    # dwarf = Awsm::Debug::DwarfInfo.new(debug_str: "hello\0world\0".to_slice)
    # dwarf.string_at(6_u64) # => "world"
    # ```
    def initialize(
      @debug_info : Bytes? = nil,
      @debug_line : Bytes? = nil,
      @debug_str : Bytes? = nil,
      @debug_abbrev : Bytes? = nil,
      @debug_ranges : Bytes? = nil,
      @source_mapping_url : String? = nil,
      @debug_line_str : Bytes? = nil,
    )
      @rows = [] of LineRow
      @line_table = [] of SourceLocation

      if line_bytes = @debug_line
        parse_debug_line(line_bytes)
      end
    end

    # Extracts all recognized DWARF and source-map custom sections from *mod*.
    #
    # Recognizes `.debug_info`, `.debug_line`, `.debug_str`, `.debug_line_str`,
    # `.debug_abbrev`, `.debug_ranges`, and `sourceMappingURL`.
    #
    # - *mod*: Parsed WebAssembly module AST.
    # - Returns: A `DwarfInfo` instance (never `nil`; check `#has_dwarf?`).
    #
    # ```
    # mod = Awsm::AST::Module.new
    # dwarf = Awsm::Debug::DwarfInfo.from_module(mod)
    # dwarf.has_dwarf? # => false
    # ```
    def self.from_module(mod : Awsm::AST::Module) : DwarfInfo
      debug_info : Bytes? = nil
      debug_line : Bytes? = nil
      debug_str : Bytes? = nil
      debug_line_str : Bytes? = nil
      debug_abbrev : Bytes? = nil
      debug_ranges : Bytes? = nil
      source_mapping_url : String? = nil

      mod.custom_sections.each do |section|
        case section.name
        when ".debug_info"      then debug_info = section.data
        when ".debug_line"      then debug_line = section.data
        when ".debug_str"       then debug_str = section.data
        when ".debug_line_str"  then debug_line_str = section.data
        when ".debug_abbrev"    then debug_abbrev = section.data
        when ".debug_ranges"    then debug_ranges = section.data
        when "sourceMappingURL" then source_mapping_url = decode_source_mapping_url(section.data)
        end
      end

      new(
        debug_info: debug_info,
        debug_line: debug_line,
        debug_str: debug_str,
        debug_abbrev: debug_abbrev,
        debug_ranges: debug_ranges,
        source_mapping_url: source_mapping_url,
        debug_line_str: debug_line_str
      )
    end

    # Returns `true` if any DWARF custom section (`.debug_info`, `.debug_line`,
    # `.debug_str`, `.debug_abbrev`, or `.debug_ranges`) is present.
    #
    # ```
    # Awsm::Debug::DwarfInfo.new.has_dwarf? # => false
    # ```
    def has_dwarf? : Bool
      !(@debug_info.nil? && @debug_line.nil? && @debug_str.nil? &&
        @debug_abbrev.nil? && @debug_ranges.nil?)
    end

    # Reads a null-terminated UTF-8 string from `.debug_str` at byte *offset*.
    #
    # Returns `nil` if `.debug_str` is absent or *offset* is out of bounds.
    #
    # - *offset*: Zero-based byte offset into `.debug_str`.
    # - Returns: The decoded `String`, or `nil` if unavailable.
    #
    # ```
    # dwarf = Awsm::Debug::DwarfInfo.new(debug_str: "main\0helper\0".to_slice)
    # dwarf.string_at(0_u64) # => "main"
    # dwarf.string_at(5_u64) # => "helper"
    # ```
    def string_at(offset : UInt64) : String?
      read_cstring_from(@debug_str, offset)
    end

    # Looks up the `SourceLocation` for *code_offset* using binary search over
    # the decoded `.debug_line` table.
    #
    # Finds the entry with the largest `address <= code_offset`. Returns `nil`
    # if the line table is empty, *code_offset* precedes the first entry, or
    # *code_offset* falls past an `end_sequence` boundary.
    #
    # - *code_offset*: Byte offset within the WebAssembly code section.
    # - Returns: The matching `SourceLocation`, or `nil` if none matches.
    #
    # ```
    # dwarf = Awsm::Debug::DwarfInfo.new
    # dwarf.lookup(0x10_u64) # => nil
    # ```
    def lookup(code_offset : UInt64) : SourceLocation?
      return nil if @rows.empty?

      lo = 0
      hi = @rows.size - 1
      match = -1

      while lo <= hi
        mid = lo + ((hi - lo) >> 1)
        if @rows.unsafe_fetch(mid).address <= code_offset
          match = mid
          lo = mid + 1
        else
          hi = mid - 1
        end
      end

      return nil if match < 0
      row = @rows.unsafe_fetch(match)
      return nil if row.end_sequence

      SourceLocation.new(row.address, row.file, row.line, row.column)
    end

    private def self.decode_source_mapping_url(data : Bytes) : String
      return "" if data.empty?
      begin
        reader = Awsm::Binary::Reader.new(data)
        len = reader.read_u32
        if reader.position + len == data.size
          return String.new(reader.read_slice(len.to_i32))
        end
      rescue
        # Fall back to raw UTF-8 if not length-prefixed.
      end
      String.new(data)
    end

    private def read_cstring_from(section : Bytes?, offset : UInt64) : String?
      return nil unless bytes = section
      return nil if offset >= bytes.size.to_u64

      start = offset.to_i32
      finish = start
      while finish < bytes.size && bytes.unsafe_fetch(finish) != 0_u8
        finish += 1
      end
      String.new(bytes[start, finish - start])
    end

    # DWARF line-number program parser supporting DWARF versions 2, 3, 4, and 5.
    private def parse_debug_line(bytes : Bytes) : Nil
      pos = 0
      size = bytes.size

      while pos + 4 <= size
        unit_len_32 = read_u32_le(bytes, pos)
        pos += 4

        is_64bit = false
        if unit_len_32 == 0xFFFFFFFF_u32
          break if pos + 8 > size
          unit_length = read_u64_le(bytes, pos)
          pos += 8
          is_64bit = true
        else
          unit_length = unit_len_32.to_u64
        end

        break if unit_length == 0
        unit_end_u64 = pos.to_u64 + unit_length
        break if unit_end_u64 > size.to_u64
        unit_end = unit_end_u64.to_i32

        parse_line_unit(bytes, pos, unit_end, is_64bit)
        pos = unit_end
      end

      @rows.sort! do |a, b|
        cmp = a.address <=> b.address
        if cmp == 0
          # Place end_sequence markers before real rows at the same address so
          # adjacent sequences resolve to the new sequence's first row.
          (a.end_sequence ? 0 : 1) <=> (b.end_sequence ? 0 : 1)
        else
          cmp
        end
      end

      @rows.each do |row|
        unless row.end_sequence
          @line_table << SourceLocation.new(row.address, row.file, row.line, row.column)
        end
      end
    end

    private def parse_line_unit(bytes : Bytes, pos : Int32, unit_end : Int32, is_64bit : Bool) : Nil
      return if pos + 2 > unit_end
      version = read_u16_le(bytes, pos)
      pos += 2
      return if version < 2 || version > 5

      address_size = 4_u8
      if version >= 5
        return if pos + 2 > unit_end
        address_size = bytes.unsafe_fetch(pos)
        _segment_selector_size = bytes.unsafe_fetch(pos + 1)
        pos += 2
      end

      header_length = if is_64bit
                        return if pos + 8 > unit_end
                        val = read_u64_le(bytes, pos)
                        pos += 8
                        val
                      else
                        return if pos + 4 > unit_end
                        val = read_u32_le(bytes, pos).to_u64
                        pos += 4
                        val
                      end

      program_start_u64 = pos.to_u64 + header_length
      return if program_start_u64 > unit_end.to_u64
      program_start = program_start_u64.to_i32

      return if pos + 1 > program_start
      min_inst_len = bytes.unsafe_fetch(pos)
      pos += 1

      max_ops_per_inst = 1_u8
      if version >= 4
        return if pos + 1 > program_start
        max_ops_per_inst = bytes.unsafe_fetch(pos)
        pos += 1
      end
      max_ops_per_inst = 1_u8 if max_ops_per_inst == 0

      return if pos + 4 > program_start
      default_is_stmt = bytes.unsafe_fetch(pos) != 0_u8
      line_base = bytes.unsafe_fetch(pos + 1).to_i8!
      line_range = bytes.unsafe_fetch(pos + 2)
      opcode_base = bytes.unsafe_fetch(pos + 3)
      pos += 4

      std_op_count = opcode_base > 0 ? opcode_base.to_i32 - 1 : 0
      return if pos + std_op_count > program_start
      std_opcode_lengths = Bytes.new(std_op_count)
      std_op_count.times do |i|
        std_opcode_lengths[i] = bytes.unsafe_fetch(pos + i)
      end
      pos += std_op_count

      directories = [] of String
      files = [] of String

      if version >= 5
        pos = parse_v5_tables(bytes, pos, program_start, is_64bit, directories, files)
      else
        pos = parse_v2_v4_tables(bytes, pos, program_start, directories, files)
      end

      execute_line_program(
        bytes: bytes,
        pos: program_start,
        unit_end: unit_end,
        version: version,
        address_size: address_size,
        min_inst_len: min_inst_len,
        max_ops_per_inst: max_ops_per_inst,
        default_is_stmt: default_is_stmt,
        line_base: line_base,
        line_range: line_range,
        opcode_base: opcode_base,
        std_opcode_lengths: std_opcode_lengths,
        directories: directories,
        files: files
      )
    end

    private def parse_v2_v4_tables(
      bytes : Bytes,
      pos : Int32,
      limit : Int32,
      directories : Array(String),
      files : Array(String),
    ) : Int32
      # Directory index 0 is the compilation directory (empty).
      directories << ""
      while pos < limit && bytes.unsafe_fetch(pos) != 0_u8
        str, pos = read_cstring(bytes, pos, limit)
        directories << str
      end
      pos += 1 if pos < limit && bytes.unsafe_fetch(pos) == 0_u8

      # File indices in DWARF v2-v4 are 1-based.
      while pos < limit && bytes.unsafe_fetch(pos) != 0_u8
        name, pos = read_cstring(bytes, pos, limit)
        dir_idx, pos = read_uleb128(bytes, pos, limit)
        _mtime, pos = read_uleb128(bytes, pos, limit)
        _size, pos = read_uleb128(bytes, pos, limit)
        dir = dir_idx < directories.size ? directories[dir_idx.to_i32] : ""
        files << join_path(dir, name)
      end
      pos += 1 if pos < limit && bytes.unsafe_fetch(pos) == 0_u8
      pos
    end

    private def parse_v5_tables(
      bytes : Bytes,
      pos : Int32,
      limit : Int32,
      is_64bit : Bool,
      directories : Array(String),
      files : Array(String),
    ) : Int32
      return pos if pos >= limit
      dir_fmt_count = bytes.unsafe_fetch(pos)
      pos += 1
      dir_formats = Array(Tuple(UInt64, UInt64)).new(dir_fmt_count.to_i32)
      dir_fmt_count.times do
        ct, pos = read_uleb128(bytes, pos, limit)
        form, pos = read_uleb128(bytes, pos, limit)
        dir_formats << {ct, form}
      end

      dirs_count, pos = read_uleb128(bytes, pos, limit)
      dirs_count.times do
        path = ""
        dir_formats.each do |ct, form|
          str_val, _int_val, pos = read_dwarf_form(bytes, pos, limit, form, is_64bit)
          path = str_val if ct == 1_u64 && str_val # DW_LNCT_path
        end
        directories << path
      end

      return pos if pos >= limit
      file_fmt_count = bytes.unsafe_fetch(pos)
      pos += 1
      file_formats = Array(Tuple(UInt64, UInt64)).new(file_fmt_count.to_i32)
      file_fmt_count.times do
        ct, pos = read_uleb128(bytes, pos, limit)
        form, pos = read_uleb128(bytes, pos, limit)
        file_formats << {ct, form}
      end

      files_count, pos = read_uleb128(bytes, pos, limit)
      files_count.times do
        name = ""
        dir_idx = 0_u64
        file_formats.each do |ct, form|
          str_val, int_val, pos = read_dwarf_form(bytes, pos, limit, form, is_64bit)
          case ct
          when 1_u64 # DW_LNCT_path
            name = str_val if str_val
          when 2_u64 # DW_LNCT_directory_index
            dir_idx = int_val if int_val
          end
        end
        dir = dir_idx < directories.size ? directories[dir_idx.to_i32] : ""
        files << join_path(dir, name)
      end

      pos
    end

    private def read_dwarf_form(
      bytes : Bytes,
      pos : Int32,
      limit : Int32,
      form : UInt64,
      is_64bit : Bool,
    ) : Tuple(String?, UInt64?, Int32)
      case form
      when 0x08_u64 # DW_FORM_string
        str, pos = read_cstring(bytes, pos, limit)
        {str, nil, pos}
      when 0x0E_u64 # DW_FORM_strp
        offset, pos = read_offset(bytes, pos, limit, is_64bit)
        {read_cstring_from(@debug_str, offset), nil, pos}
      when 0x1F_u64 # DW_FORM_line_strp
        offset, pos = read_offset(bytes, pos, limit, is_64bit)
        str = read_cstring_from(@debug_line_str, offset) || read_cstring_from(@debug_str, offset)
        {str, nil, pos}
      when 0x0B_u64 # DW_FORM_data1
        return {nil, nil, limit} if pos + 1 > limit
        {nil, bytes.unsafe_fetch(pos).to_u64, pos + 1}
      when 0x05_u64 # DW_FORM_data2
        return {nil, nil, limit} if pos + 2 > limit
        {nil, read_u16_le(bytes, pos).to_u64, pos + 2}
      when 0x06_u64 # DW_FORM_data4
        return {nil, nil, limit} if pos + 4 > limit
        {nil, read_u32_le(bytes, pos).to_u64, pos + 4}
      when 0x07_u64 # DW_FORM_data8
        return {nil, nil, limit} if pos + 8 > limit
        {nil, read_u64_le(bytes, pos), pos + 8}
      when 0x1E_u64 # DW_FORM_data16 (MD5)
        next_pos = {pos + 16, limit}.min
        {nil, nil, next_pos}
      when 0x0F_u64 # DW_FORM_udata
        val, pos = read_uleb128(bytes, pos, limit)
        {nil, val, pos}
      when 0x0D_u64 # DW_FORM_sdata
        val, pos = read_sleb128(bytes, pos, limit)
        {nil, val.to_u64!, pos}
      when 0x09_u64 # DW_FORM_block
        len, pos = read_uleb128(bytes, pos, limit)
        next_pos = {pos + len.to_i32, limit}.min
        {nil, nil, next_pos}
      else
        {nil, nil, limit}
      end
    end

    private def execute_line_program(
      bytes : Bytes,
      pos : Int32,
      unit_end : Int32,
      version : UInt16,
      address_size : UInt8,
      min_inst_len : UInt8,
      max_ops_per_inst : UInt8,
      default_is_stmt : Bool,
      line_base : Int8,
      line_range : UInt8,
      opcode_base : UInt8,
      std_opcode_lengths : Bytes,
      directories : Array(String),
      files : Array(String),
    ) : Nil
      address = 0_u64
      op_index = 0_u32
      file = 1_u32
      line = 1_i64
      column = 0_u32
      is_stmt = default_is_stmt
      _basic_block = false
      _prologue_end = false
      _epilogue_begin = false
      _isa = 0_u32
      _discriminator = 0_u32

      while pos < unit_end
        opcode = bytes.unsafe_fetch(pos)
        pos += 1

        if opcode == 0_u8
          # Extended opcode
          ext_len, pos = read_uleb128(bytes, pos, unit_end)
          ext_end = {pos + ext_len.to_i32, unit_end}.min
          break if pos >= ext_end
          ext_op = bytes.unsafe_fetch(pos)
          pos += 1

          case ext_op
          when 1_u8 # DW_LNE_end_sequence
            @rows << LineRow.new(address, "", 0_u32, 0_u32, end_sequence: true)
            address = 0_u64
            op_index = 0_u32
            file = 1_u32
            line = 1_i64
            column = 0_u32
            is_stmt = default_is_stmt
            _basic_block = false
            _prologue_end = false
            _epilogue_begin = false
            _isa = 0_u32
            _discriminator = 0_u32
          when 2_u8 # DW_LNE_set_address
            addr_bytes = ext_end - pos
            if addr_bytes == 8 || (addr_bytes >= 8 && address_size == 8)
              address = read_u64_le(bytes, pos)
            elsif addr_bytes >= 4
              address = read_u32_le(bytes, pos).to_u64
            end
            op_index = 0_u32
          when 3_u8 # DW_LNE_define_file
            name, pos = read_cstring(bytes, pos, ext_end)
            dir_idx, pos = read_uleb128(bytes, pos, ext_end)
            _mtime, pos = read_uleb128(bytes, pos, ext_end)
            _size, pos = read_uleb128(bytes, pos, ext_end)
            dir = dir_idx < directories.size ? directories[dir_idx.to_i32] : ""
            files << join_path(dir, name)
          when 4_u8 # DW_LNE_set_discriminator
            disc, pos = read_uleb128(bytes, pos, ext_end)
            _discriminator = disc.to_u32
          end

          pos = ext_end
        elsif opcode < opcode_base
          # Standard opcode
          case opcode
          when 1_u8 # DW_LNS_copy
            emit_row(address, resolve_file(files, file, version), line, column)
            _basic_block = false
            _prologue_end = false
            _epilogue_begin = false
            _discriminator = 0_u32
          when 2_u8 # DW_LNS_advance_pc
            adv, pos = read_uleb128(bytes, pos, unit_end)
            address, op_index = advance_pc(address, op_index, adv, min_inst_len, max_ops_per_inst)
          when 3_u8 # DW_LNS_advance_line
            adv, pos = read_sleb128(bytes, pos, unit_end)
            line += adv
          when 4_u8 # DW_LNS_set_file
            f, pos = read_uleb128(bytes, pos, unit_end)
            file = f.to_u32
          when 5_u8 # DW_LNS_set_column
            c, pos = read_uleb128(bytes, pos, unit_end)
            column = c.to_u32
          when 6_u8 # DW_LNS_negate_stmt
            is_stmt = !is_stmt
          when 7_u8 # DW_LNS_set_basic_block
            _basic_block = true
          when 8_u8 # DW_LNS_const_add_pc
            if line_range > 0
              adv = ((255_u32 - opcode_base.to_u32) // line_range.to_u32).to_u64
              address, op_index = advance_pc(address, op_index, adv, min_inst_len, max_ops_per_inst)
            end
          when 9_u8 # DW_LNS_fixed_advance_pc
            break if pos + 2 > unit_end
            address += read_u16_le(bytes, pos).to_u64
            op_index = 0_u32
            pos += 2
          when 10_u8 # DW_LNS_set_prologue_end
            _prologue_end = true
          when 11_u8 # DW_LNS_set_epilogue_begin
            _epilogue_begin = true
          when 12_u8 # DW_LNS_set_isa
            isa_val, pos = read_uleb128(bytes, pos, unit_end)
            _isa = isa_val.to_u32
          else
            # Skip unknown standard opcode operands using header table
            idx = opcode.to_i32 - 1
            if idx >= 0 && idx < std_opcode_lengths.size
              std_opcode_lengths[idx].times do
                _, pos = read_uleb128(bytes, pos, unit_end)
              end
            end
          end
        else
          # Special opcode
          if line_range > 0
            adjusted = (opcode - opcode_base).to_u32
            op_advance = (adjusted // line_range.to_u32).to_u64
            address, op_index = advance_pc(address, op_index, op_advance, min_inst_len, max_ops_per_inst)
            line += line_base.to_i64 + (adjusted % line_range.to_u32).to_i64
            emit_row(address, resolve_file(files, file, version), line, column)
            _basic_block = false
            _prologue_end = false
            _epilogue_begin = false
            _discriminator = 0_u32
          end
        end
      end
    end

    private def emit_row(address : UInt64, file : String, line : Int64, column : UInt32) : Nil
      clamped_line = line < 0 ? 0_u32 : line.to_u32
      @rows << LineRow.new(address, file, clamped_line, column, end_sequence: false)
    end

    private def advance_pc(
      address : UInt64,
      op_index : UInt32,
      op_advance : UInt64,
      min_inst_len : UInt8,
      max_ops_per_inst : UInt8,
    ) : Tuple(UInt64, UInt32)
      if max_ops_per_inst <= 1
        {address + op_advance * min_inst_len.to_u64, 0_u32}
      else
        total = op_index.to_u64 + op_advance
        new_addr = address + min_inst_len.to_u64 * (total // max_ops_per_inst.to_u64)
        new_op = (total % max_ops_per_inst.to_u64).to_u32
        {new_addr, new_op}
      end
    end

    private def resolve_file(files : Array(String), file_idx : UInt32, version : UInt16) : String
      if version >= 5
        idx = file_idx.to_i32
        idx >= 0 && idx < files.size ? files[idx] : "<unknown>"
      else
        idx = file_idx.to_i32 - 1
        idx >= 0 && idx < files.size ? files[idx] : "<unknown>"
      end
    end

    private def join_path(dir : String, name : String) : String
      return name if dir.empty? || name.starts_with?('/')
      dir.ends_with?('/') ? "#{dir}#{name}" : "#{dir}/#{name}"
    end

    private def read_offset(bytes : Bytes, pos : Int32, limit : Int32, is_64bit : Bool) : Tuple(UInt64, Int32)
      if is_64bit
        return {0_u64, limit} if pos + 8 > limit
        {read_u64_le(bytes, pos), pos + 8}
      else
        return {0_u64, limit} if pos + 4 > limit
        {read_u32_le(bytes, pos).to_u64, pos + 4}
      end
    end

    private def read_cstring(bytes : Bytes, pos : Int32, limit : Int32) : Tuple(String, Int32)
      start = pos
      while pos < limit && bytes.unsafe_fetch(pos) != 0_u8
        pos += 1
      end
      str = String.new(bytes[start, pos - start])
      pos += 1 if pos < limit && bytes.unsafe_fetch(pos) == 0_u8
      {str, pos}
    end

    private def read_uleb128(bytes : Bytes, pos : Int32, limit : Int32) : Tuple(UInt64, Int32)
      result = 0_u64
      shift = 0_u32
      while pos < limit
        byte = bytes.unsafe_fetch(pos)
        pos += 1
        result |= (byte & 0x7F_u8).to_u64 << shift if shift < 64
        break if (byte & 0x80_u8) == 0
        shift += 7_u32
      end
      {result, pos}
    end

    private def read_sleb128(bytes : Bytes, pos : Int32, limit : Int32) : Tuple(Int64, Int32)
      result = 0_u64
      shift = 0_u32
      byte = 0_u8
      while pos < limit
        byte = bytes.unsafe_fetch(pos)
        pos += 1
        result |= (byte & 0x7F_u8).to_u64 << shift if shift < 64
        shift += 7_u32
        break if (byte & 0x80_u8) == 0
      end
      if shift < 64 && (byte & 0x40_u8) != 0
        result |= (~0_u64) << shift
      end
      {result.unsafe_as(Int64), pos}
    end

    private def read_u16_le(bytes : Bytes, pos : Int32) : UInt16
      IO::ByteFormat::LittleEndian.decode(UInt16, bytes[pos, 2])
    end

    private def read_u32_le(bytes : Bytes, pos : Int32) : UInt32
      IO::ByteFormat::LittleEndian.decode(UInt32, bytes[pos, 4])
    end

    private def read_u64_le(bytes : Bytes, pos : Int32) : UInt64
      IO::ByteFormat::LittleEndian.decode(UInt64, bytes[pos, 8])
    end
  end
end
