require "sync/rw_lock"

module Awsm::Debug
  # A function call in a backtrace.
  record StackFrame, function_index : UInt32, offset : UInt64?, name : String?, location : SourceLocation? do
    # Writes for example `at add (src/calc.rs:12:5)`.
    def to_s(io : IO) : Nil
      io << "at "
      if name = self.name
        io << name
      else
        io << "func[" << function_index << ']'
      end
      if location = self.location.try { |location| location if location.file }
        io << " (" << location << ')'
      elsif offset = self.offset
        io << " (0x" << offset.to_s(16) << ')'
      end
    end
  end

  # Turns positions in a module into names and source locations.
  #
  # ```
  # symbolizer = Awsm::Debug::Symbolizer.new(wasm)
  # puts symbolizer.backtrace([{1_u32, 0x42_u64}, {0_u32, 0x58_u64}])
  # # at divide (src/calc.rs:12:5)
  # # at main (src/main.rs:3:9)
  # ```
  #
  # With `awsm-runtime`, it shows where a trap happened:
  #
  # ```
  # begin
  #   instance.call("main")
  # rescue trap : Awsm::Error::Trap
  #   puts trap.message, symbolizer.backtrace(trap)
  # end
  # ```
  class Symbolizer
    @exports = {} of UInt32 => String
    @names : NameSection?
    @code : Bytes?
    @imports : UInt32
    # Where instructions start in the code section, by function.
    @offsets = {} of UInt32 => Array(UInt32)

    # Parses the binary module *wasm*. Raises `Awsm::Error::ParseError` if that
    # fails, but ignores malformed debug information.
    def self.new(wasm : Bytes) : self
      mod = Binary::Parser.parse(wasm)
      start, code = code_section(wasm) || {nil, nil}
      new(mod, start, code)
    end

    # *code_start* is where the contents of the code section start in the binary
    # module. Without it, there are no source locations. *code* are these contents,
    # needed to locate traps.
    def initialize(mod : AST::Module, @code_start : UInt64? = nil, @code : Bytes? = nil)
      @imports = mod.import_func_count
      mod.exports.each do |export|
        @exports.put_if_absent(export.index) { export.name } if export.kind.function?
      end
      @names = begin
        NameSection.from_module(mod)
      rescue Awsm::Error::ParseError
        nil
      end
      @lock = Sync::RWLock.new
      @dwarf = DwarfInfo.new(mod)
    end

    # Name of a function in the `name` section, or else one it is exported as.
    def function_name(index : UInt32) : String?
      @names.try(&.function_names[index]?) || @exports[index]?
    end

    # Describes the call of function *index* that is at the instruction with the
    # given *offset* from the start of the module.
    #
    # Returns several frames if functions were inlined there, innermost first.
    def frames(index : UInt32, offset : UInt64? = nil) : Array(StackFrame)
      locations = offset ? locate(offset) : [] of SourceLocation
      return [StackFrame.new(index, offset, function_name(index), nil)] if locations.empty?
      locations.map_with_index(1) do |location, i|
        # The outermost function is the one that exists in the module.
        name = i == locations.size ? function_name(index) || location.function : location.function
        StackFrame.new(index, offset, name, location)
      end
    end

    # Describes a list of calls, innermost first, with a line for each frame.
    def backtrace(calls : Enumerable({UInt32, UInt64?})) : String
      calls.flat_map { |index, offset| frames(index, offset) }.join('\n')
    end

    # Describes the calls that led to a trap, innermost first, with a line for each
    # frame. The trap must come from the module this symbolizer is for. Requires
    # `awsm-runtime`.
    def backtrace(trap : Error::Trap) : String
      backtrace(trap.frames.map { |frame| {frame.function, offset(frame.function, frame.position)} })
    end

    # Finds where an instruction starts in the binary module. *position* counts
    # the instructions of the function from zero, without `else` and `end`.
    def offset(function : UInt32, position : UInt32) : UInt64?
      return unless (start = @code_start) && (code = @code) && function >= @imports
      offsets = @lock.write { @offsets[function] ||= instruction_offsets(code, function - @imports) }
      offsets[position]?.try { |offset| start + offset }
    end

    private def instruction_offsets(code : Bytes, index : UInt32) : Array(UInt32)
      offsets = [] of UInt32
      reader = Binary::Reader.new(code)
      return offsets if index >= reader.read_u32
      index.times { reader.read_slice(reader.read_u32.to_i32) }
      reader.read_u32 # size
      reader.read_u32.times do
        reader.read_u32
        reader.read_value_type
      end
      Binary::InstructionDecoder.new(reader, offsets).decode_expression
      offsets
    end

    private def locate(offset : UInt64) : Array(SourceLocation)
      start = @code_start
      return [] of SourceLocation unless start && offset >= start
      @lock.write { @dwarf.find(offset - start) }
    end

    # Finds the contents of the code section in a valid module.
    private def self.code_section(wasm : Bytes) : {UInt64, Bytes}?
      reader = Binary::Reader.new(wasm)
      reader.read_slice(8)
      until reader.eof?
        id = reader.read_byte
        size = reader.read_u32
        start = reader.position.to_u64
        contents = reader.read_slice(size.to_i32)
        return {start, contents} if id == 10
      end
    end
  end
end
