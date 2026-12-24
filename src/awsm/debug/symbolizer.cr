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
  class Symbolizer
    @exports = {} of UInt32 => String
    @names : NameSection?

    # Parses the binary module *wasm*. Raises `Awsm::Error::ParseError` if that
    # fails, but ignores malformed debug information.
    def self.new(wasm : Bytes) : self
      new(Binary::Parser.parse(wasm), code_start(wasm))
    end

    # *code_start* is where the contents of the code section start in the binary
    # module. Without it, there are no source locations.
    def initialize(mod : AST::Module, @code_start : UInt64? = nil)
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

    private def locate(offset : UInt64) : Array(SourceLocation)
      start = @code_start
      return [] of SourceLocation unless start && offset >= start
      @lock.write { @dwarf.find(offset - start) }
    end

    # Finds the contents of the code section in a valid module.
    private def self.code_start(wasm : Bytes) : UInt64?
      reader = Binary::Reader.new(wasm)
      reader.read_slice(8)
      until reader.eof?
        id = reader.read_byte
        size = reader.read_u32
        return reader.position.to_u64 if id == 10
        reader.read_slice(size.to_i32)
      end
    end
  end
end
