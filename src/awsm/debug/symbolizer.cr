module Awsm::Debug
  # A symbolized WebAssembly call stack frame.
  #
  # Combines a function index with its optional resolved symbol name and
  # optional DWARF source location (`#file`, `#line`, `#column`).
  #
  # ```
  # frame = Awsm::Debug::StackFrame.new(0_u32, "my_func", "src/main.rs", 42_u32, 5_u32)
  # frame.to_s # => "  at my_func (src/main.rs:42:5)"
  #
  # anon = Awsm::Debug::StackFrame.new(3_u32)
  # anon.to_s # => "  at func[3]"
  # ```
  struct StackFrame
    # Zero-based WebAssembly function index.
    getter func_index : UInt32

    # Resolved function name, or `nil` if unnamed.
    getter name : String?

    # Resolved source file path from DWARF debug info, or `nil` if unavailable.
    getter file : String?

    # Resolved 1-based source line number, or `nil` if unavailable.
    getter line : UInt32?

    # Resolved 1-based source column number, or `nil` if unavailable.
    getter column : UInt32?

    # Creates a new `StackFrame`.
    #
    # - *func_index*: Zero-based WebAssembly function index.
    # - *name*: Optional resolved function name.
    # - *file*: Optional source file path.
    # - *line*: Optional 1-based source line number.
    # - *column*: Optional 1-based source column number.
    #
    # ```
    # frame = Awsm::Debug::StackFrame.new(1_u32, "compute")
    # frame.to_s # => "  at compute"
    # ```
    def initialize(
      @func_index : UInt32,
      @name : String? = nil,
      @file : String? = nil,
      @line : UInt32? = nil,
      @column : UInt32? = nil,
    )
    end

    # Formats this stack frame in standard backtrace notation.
    #
    # Examples:
    # - `"  at my_func (src/main.rs:42:5)"` when name and full location are known
    # - `"  at my_func (src/main.rs:42)"` when column is `nil` or `0`
    # - `"  at my_func"` when no DWARF location is available
    # - `"  at func[3]"` when no symbol name is available
    #
    # - *io*: Destination `IO` stream.
    # - Returns: `nil`.
    #
    # ```
    # frame = Awsm::Debug::StackFrame.new(3_u32)
    # frame.to_s # => "  at func[3]"
    # ```
    def to_s(io : IO) : Nil
      io << "  at "
      if name = @name
        io << name
      else
        io << "func[" << @func_index << ']'
      end

      if file = @file
        io << " (" << file
        if line = @line
          io << ':' << line
          if (col = @column) && col > 0
            io << ':' << col
          end
        end
        io << ')'
      end
    end
  end

  # Resolves WebAssembly function indices and code offsets into human-readable
  # `StackFrame`s and formatted backtraces.
  #
  # Name resolution follows this priority order:
  # 1. `NameSection#function_names` (from the `"name"` custom section)
  # 2. Module function exports (`#export_names`) as a fallback
  # 3. Anonymous fallback `func[N]` when neither is present
  #
  # Source locations (`file`, `line`, `column`) are resolved via `DwarfInfo`
  # whenever a `code_offset` is provided.
  #
  # ```
  # mod = Awsm::AST::Module.new
  # mod.exports << Awsm::AST::Export.new("main", Awsm::Types::ExternalKind::Function, 0_u32)
  #
  # symbolizer = Awsm::Debug::Symbolizer.from_module(mod)
  # symbolizer.symbolize(0_u32).to_s # => "  at main"
  # ```
  class Symbolizer
    # Parsed `name` custom section, if available.
    getter name_section : NameSection?

    # Extracted DWARF debug info, if available.
    getter dwarf_info : DwarfInfo?

    # Fallback mapping from function index to exported function name.
    getter export_names : Hash(UInt32, String)

    # Creates a new `Symbolizer` from optional debug metadata components.
    #
    # - *name_section*: Optional parsed `NameSection`.
    # - *dwarf_info*: Optional `DwarfInfo` for code-offset-to-line lookup.
    # - *export_names*: Optional fallback map from function index to export name.
    #
    # ```
    # sym = Awsm::Debug::Symbolizer.new(export_names: {0_u32 => "entry"})
    # sym.function_name(0_u32) # => "entry"
    # ```
    def initialize(
      @name_section : NameSection? = nil,
      @dwarf_info : DwarfInfo? = nil,
      @export_names : Hash(UInt32, String) = {} of UInt32 => String,
    )
    end

    # Builds a `Symbolizer` from an `Awsm::AST::Module`.
    #
    # Automatically extracts the `"name"` custom section, DWARF custom sections,
    # and function exports from *mod*.
    #
    # - *mod*: Parsed WebAssembly module AST.
    # - Returns: A configured `Symbolizer`.
    #
    # ```
    # mod = Awsm::AST::Module.new
    # sym = Awsm::Debug::Symbolizer.from_module(mod)
    # sym.symbolize(0_u32).to_s # => "  at func[0]"
    # ```
    def self.from_module(mod : Awsm::AST::Module) : Symbolizer
      name_section = NameSection.from_module(mod)
      dwarf = DwarfInfo.from_module(mod)
      export_names = {} of UInt32 => String

      mod.exports.each do |exp|
        if exp.kind.function? && !export_names.has_key?(exp.index)
          export_names[exp.index] = exp.name
        end
      end

      new(
        name_section: name_section,
        dwarf_info: dwarf.has_dwarf? ? dwarf : nil,
        export_names: export_names
      )
    end

    # Resolves the human-readable name for *func_index*, or `nil` if unknown.
    #
    # Prefers `NameSection#function_names` and falls back to `#export_names`.
    #
    # - *func_index*: Zero-based WebAssembly function index.
    # - Returns: The resolved function name, or `nil`.
    #
    # ```
    # sym = Awsm::Debug::Symbolizer.new(export_names: {0_u32 => "add"})
    # sym.function_name(0_u32) # => "add"
    # sym.function_name(1_u32) # => nil
    # ```
    def function_name(func_index : UInt32) : String?
      if names = @name_section
        if name = names.function_names[func_index]?
          return name
        end
      end
      @export_names[func_index]?
    end

    # Symbolizes a single `(func_index, code_offset)` pair into a `StackFrame`.
    #
    # - *func_index*: Zero-based WebAssembly function index.
    # - *code_offset*: Optional byte offset within the code section for DWARF lookup.
    # - Returns: A `StackFrame` populated with any available symbol and source info.
    #
    # ```
    # sym = Awsm::Debug::Symbolizer.new(export_names: {0_u32 => "run"})
    # frame = sym.symbolize(0_u32)
    # frame.name # => "run"
    # ```
    def symbolize(func_index : UInt32, code_offset : UInt64? = nil) : StackFrame
      name = function_name(func_index)
      loc = if offset = code_offset
              @dwarf_info.try(&.lookup(offset))
            else
              nil
            end

      StackFrame.new(
        func_index: func_index,
        name: name,
        file: loc.try(&.file),
        line: loc.try(&.line),
        column: loc.try(&.column)
      )
    end

    # Symbolizes an ordered list of `{func_index, code_offset}` backtrace frames.
    #
    # - *frames*: Array of `{func_index, code_offset}` tuples (innermost frame first).
    # - Returns: An `Array(StackFrame)` of symbolized frames.
    #
    # ```
    # sym = Awsm::Debug::Symbolizer.new(export_names: {0_u32 => "main", 1_u32 => "helper"})
    # frames = sym.symbolize_backtrace([{1_u32, nil}, {0_u32, nil}])
    # frames.map(&.name) # => ["helper", "main"]
    # ```
    def symbolize_backtrace(frames : Array(Tuple(UInt32, UInt64?))) : Array(StackFrame)
      frames.map { |func_index, code_offset| symbolize(func_index, code_offset) }
    end

    # Symbolizes and formats a backtrace as a multi-line string.
    #
    # - *frames*: Array of `{func_index, code_offset}` tuples.
    # - Returns: Newline-delimited formatted stack frames.
    #
    # ```
    # sym = Awsm::Debug::Symbolizer.new(export_names: {0_u32 => "main"})
    # sym.format_backtrace([{0_u32, nil}]) # => "  at main"
    # ```
    def format_backtrace(frames : Array(Tuple(UInt32, UInt64?))) : String
      symbolize_backtrace(frames).map(&.to_s).join('\n')
    end
  end
end
