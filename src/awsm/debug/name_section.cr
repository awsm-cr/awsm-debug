# Pure-Crystal WebAssembly debugging, symbolization, DWARF inspection, and
# profiling utilities.
#
# ```
# require "awsm-debug"
#
# names = Awsm::Debug::NameSection.new(module_name: "demo")
# names.function_names[0_u32] = "main"
# custom_section = names.to_custom_section
# ```
module Awsm::Debug
  # Parser and encoder for the WebAssembly `name` custom section.
  #
  # Implements the WebAssembly core and extended `name` section specification
  # covering subsections 0 through 11:
  # - `0`: Module name (`#module_name`)
  # - `1`: Function names (`#function_names`)
  # - `2`: Local variable names (`#local_names`)
  # - `3`: Label names (`#label_names`)
  # - `4`: Type names (`#type_names`)
  # - `5`: Table names (`#table_names`)
  # - `6`: Memory names (`#memory_names`)
  # - `7`: Global names (`#global_names`)
  # - `8`: Element segment names (`#elem_names`)
  # - `9`: Data segment names (`#data_names`)
  # - `10`: Field names (`#field_names`)
  # - `11`: Tag names (`#tag_names`)
  #
  # Unknown subsection IDs encountered during parsing are skipped gracefully.
  #
  # ```
  # names = Awsm::Debug::NameSection.new(module_name: "math")
  # names.function_names[0_u32] = "add"
  # bytes = names.to_bytes
  # parsed = Awsm::Debug::NameSection.parse(bytes)
  # parsed.function_names[0_u32] # => "add"
  # ```
  class NameSection
    # Optional module name from subsection `0`.
    property module_name : String?

    # Mapping from function index to function name from subsection `1`.
    getter function_names : Hash(UInt32, String)

    # Mapping from function index to a map of local index to local name from subsection `2`.
    getter local_names : Hash(UInt32, Hash(UInt32, String))

    # Mapping from function index to a map of label index to label name from subsection `3`.
    getter label_names : Hash(UInt32, Hash(UInt32, String))

    # Mapping from type index to type name from subsection `4`.
    getter type_names : Hash(UInt32, String)

    # Mapping from table index to table name from subsection `5`.
    getter table_names : Hash(UInt32, String)

    # Mapping from memory index to memory name from subsection `6`.
    getter memory_names : Hash(UInt32, String)

    # Mapping from global index to global name from subsection `7`.
    getter global_names : Hash(UInt32, String)

    # Mapping from element segment index to element name from subsection `8`.
    getter elem_names : Hash(UInt32, String)

    # Mapping from data segment index to data name from subsection `9`.
    getter data_names : Hash(UInt32, String)

    # Field names (subsection 10), by type index and field index.
    getter field_names : Hash(UInt32, Hash(UInt32, String))

    # Tag names (subsection 11), by tag index.
    getter tag_names : Hash(UInt32, String)

    # Creates a new `NameSection` with optional initial name tables.
    #
    # - *module_name*: Optional module name (subsection 0).
    # - *function_names*: Function index-to-name mapping (subsection 1).
    # - *local_names*: Per-function local index-to-name mapping (subsection 2).
    # - *label_names*: Per-function label index-to-name mapping (subsection 3).
    # - *type_names*: Type index-to-name mapping (subsection 4).
    # - *table_names*: Table index-to-name mapping (subsection 5).
    # - *memory_names*: Memory index-to-name mapping (subsection 6).
    # - *global_names*: Global index-to-name mapping (subsection 7).
    # - *elem_names*: Element segment index-to-name mapping (subsection 8).
    # - *data_names*: Data segment index-to-name mapping (subsection 9).
    #
    # ```
    # names = Awsm::Debug::NameSection.new(module_name: "app")
    # names.module_name # => "app"
    # ```
    def initialize(
      @module_name : String? = nil,
      @function_names : Hash(UInt32, String) = {} of UInt32 => String,
      @local_names : Hash(UInt32, Hash(UInt32, String)) = {} of UInt32 => Hash(UInt32, String),
      @label_names : Hash(UInt32, Hash(UInt32, String)) = {} of UInt32 => Hash(UInt32, String),
      @type_names : Hash(UInt32, String) = {} of UInt32 => String,
      @table_names : Hash(UInt32, String) = {} of UInt32 => String,
      @memory_names : Hash(UInt32, String) = {} of UInt32 => String,
      @global_names : Hash(UInt32, String) = {} of UInt32 => String,
      @elem_names : Hash(UInt32, String) = {} of UInt32 => String,
      @data_names : Hash(UInt32, String) = {} of UInt32 => String,
      @field_names : Hash(UInt32, Hash(UInt32, String)) = {} of UInt32 => Hash(UInt32, String),
      @tag_names : Hash(UInt32, String) = {} of UInt32 => String,
    )
    end

    # Parses a binary WebAssembly `name` custom section payload.
    #
    # Raises `Awsm::Error::MalformedSection` if a subsection header or payload
    # is truncated or malformed. Unknown subsection IDs are skipped.
    #
    # - *bytes*: Raw payload bytes of the `"name"` custom section (excluding
    #   the custom section's own name header).
    # - Returns: A populated `NameSection`.
    #
    # ```
    # names = Awsm::Debug::NameSection.new(module_name: "example")
    # parsed = Awsm::Debug::NameSection.parse(names.to_bytes)
    # parsed.module_name # => "example"
    # ```
    def self.parse(bytes : Bytes) : NameSection
      section = new
      reader = Awsm::Binary::Reader.new(bytes)

      until reader.eof?
        subsection_id = reader.read_byte
        subsection_size = reader.read_u32

        if subsection_size > Int32::MAX || reader.position + subsection_size > bytes.size
          raise Awsm::Error::MalformedSection.new(
            "name",
            "subsection #{subsection_id} size (#{subsection_size}) exceeds remaining bytes"
          )
        end

        payload = reader.read_slice(subsection_size.to_i32)
        sub_reader = Awsm::Binary::Reader.new(payload)

        case subsection_id
        when 0_u8
          section.module_name = sub_reader.read_name
        when 1_u8
          parse_name_map(sub_reader, section.function_names)
        when 2_u8
          parse_indirect_name_map(sub_reader, section.local_names)
        when 3_u8
          parse_indirect_name_map(sub_reader, section.label_names)
        when 4_u8
          parse_name_map(sub_reader, section.type_names)
        when 5_u8
          parse_name_map(sub_reader, section.table_names)
        when 6_u8
          parse_name_map(sub_reader, section.memory_names)
        when 7_u8
          parse_name_map(sub_reader, section.global_names)
        when 8_u8
          parse_name_map(sub_reader, section.elem_names)
        when 9_u8
          parse_name_map(sub_reader, section.data_names)
        when 10_u8
          parse_indirect_name_map(sub_reader, section.field_names)
        when 11_u8
          parse_name_map(sub_reader, section.tag_names)
        else
          # Skip unknown subsection IDs per the WebAssembly spec.
        end
      end

      section
    rescue ex : Awsm::Error::MalformedSection
      raise ex
    rescue ex : Awsm::Error::ParseError
      raise Awsm::Error::MalformedSection.new("name", ex.message || "invalid binary encoding")
    end

    # Extracts and parses the `"name"` custom section from *mod*, if present.
    #
    # Returns `nil` when *mod* contains no `"name"` custom section.
    #
    # - *mod*: Parsed WebAssembly module AST.
    # - Returns: A `NameSection` or `nil`.
    #
    # ```
    # mod = Awsm::AST::Module.new
    # Awsm::Debug::NameSection.from_module(mod) # => nil
    # ```
    def self.from_module(mod : Awsm::AST::Module) : NameSection?
      custom = mod.custom_sections.find { |s| s.name == "name" }
      return nil unless custom
      parse(custom.data)
    end

    # Encodes this `NameSection` into its WebAssembly binary payload.
    #
    # Subsections are emitted in ascending ID order (`0..11`), omitting empty
    # subsections. Indices within name maps are sorted in ascending order for
    # spec compliance and deterministic output.
    #
    # - Returns: Binary payload `Bytes` suitable for a `"name"` custom section.
    #
    # ```
    # names = Awsm::Debug::NameSection.new(module_name: "demo")
    # bytes = names.to_bytes
    # bytes.empty? # => false
    # ```
    def to_bytes : Bytes
      io = IO::Memory.new
      writer = Awsm::Binary::Writer.new(io)

      if mod_name = @module_name
        write_subsection(writer, 0_u8) { |w| w.write_name(mod_name) }
      end

      write_name_map_subsection(writer, 1_u8, @function_names)
      write_indirect_name_map_subsection(writer, 2_u8, @local_names)
      write_indirect_name_map_subsection(writer, 3_u8, @label_names)
      write_name_map_subsection(writer, 4_u8, @type_names)
      write_name_map_subsection(writer, 5_u8, @table_names)
      write_name_map_subsection(writer, 6_u8, @memory_names)
      write_name_map_subsection(writer, 7_u8, @global_names)
      write_name_map_subsection(writer, 8_u8, @elem_names)
      write_name_map_subsection(writer, 9_u8, @data_names)
      write_indirect_name_map_subsection(writer, 10_u8, @field_names)
      write_name_map_subsection(writer, 11_u8, @tag_names)

      io.to_slice.dup
    end

    # Encodes this `NameSection` as an `Awsm::AST::CustomSection` named `"name"`.
    #
    # - Returns: An `Awsm::AST::CustomSection` ready to append to a module.
    #
    # ```
    # names = Awsm::Debug::NameSection.new(module_name: "demo")
    # section = names.to_custom_section
    # section.name # => "name"
    # ```
    def to_custom_section : Awsm::AST::CustomSection
      Awsm::AST::CustomSection.new("name", to_bytes)
    end

    # Returns `true` if all subsections of `self` equal those of *other*.
    #
    # - *other*: Another `NameSection` to compare with.
    # - Returns: `true` when all name mappings match, `false` otherwise.
    #
    # ```
    # a = Awsm::Debug::NameSection.new(module_name: "m")
    # b = Awsm::Debug::NameSection.new(module_name: "m")
    # a == b # => true
    # ```
    def ==(other : self) : Bool
      @module_name == other.module_name &&
        @function_names == other.function_names &&
        @local_names == other.local_names &&
        @label_names == other.label_names &&
        @type_names == other.type_names &&
        @table_names == other.table_names &&
        @memory_names == other.memory_names &&
        @global_names == other.global_names &&
        @elem_names == other.elem_names &&
        @data_names == other.data_names &&
        @field_names == other.field_names &&
        @tag_names == other.tag_names
    end

    private def self.parse_name_map(reader : Awsm::Binary::Reader, target : Hash(UInt32, String)) : Nil
      count = reader.read_u32
      count.times do
        idx = reader.read_u32
        name = reader.read_name
        target[idx] = name
      end
    end

    private def self.parse_indirect_name_map(
      reader : Awsm::Binary::Reader,
      target : Hash(UInt32, Hash(UInt32, String)),
    ) : Nil
      count = reader.read_u32
      count.times do
        outer_idx = reader.read_u32
        inner = target[outer_idx] ||= {} of UInt32 => String
        parse_name_map(reader, inner)
      end
    end

    private def write_subsection(writer : Awsm::Binary::Writer, id : UInt8, &) : Nil
      payload = writer.with_section_buffer do |sub|
        yield sub
      end
      writer.write_byte(id)
      writer.write_u32(payload.size.to_u32)
      writer.write_bytes(payload)
    end

    private def write_name_map_subsection(
      writer : Awsm::Binary::Writer,
      id : UInt8,
      map : Hash(UInt32, String),
    ) : Nil
      return if map.empty?
      write_subsection(writer, id) do |sub|
        write_name_map(sub, map)
      end
    end

    private def write_indirect_name_map_subsection(
      writer : Awsm::Binary::Writer,
      id : UInt8,
      map : Hash(UInt32, Hash(UInt32, String)),
    ) : Nil
      return if map.empty?
      write_subsection(writer, id) do |sub|
        keys = map.keys.sort!
        sub.write_u32(keys.size.to_u32)
        keys.each do |outer_idx|
          sub.write_u32(outer_idx)
          write_name_map(sub, map[outer_idx])
        end
      end
    end

    private def write_name_map(writer : Awsm::Binary::Writer, map : Hash(UInt32, String)) : Nil
      keys = map.keys.sort!
      writer.write_u32(keys.size.to_u32)
      keys.each do |idx|
        writer.write_u32(idx)
        writer.write_name(map[idx])
      end
    end
  end
end
