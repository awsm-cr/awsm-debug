# Prints a line for each stack frame at given addresses: the address, function,
# file, line and column, separated by tabs.
#
#   locate MODULE < ADDRESSES
#
# Addresses are hexadecimal, one per line, and relative to the module.
require "../src/awsm-debug"

# Returns where the functions in the code section end.
def function_ends(wasm : Bytes) : Array(UInt64)
  reader = Awsm::Binary::Reader.new(wasm)
  reader.read_slice(8)
  until reader.read_byte == 10
    reader.read_slice(reader.read_u32.to_i32)
  end
  reader.read_u32
  Array.new(reader.read_u32.to_i32) do
    reader.read_slice(reader.read_u32.to_i32)
    reader.position.to_u64
  end
end

wasm = File.read(ARGV[0]).to_slice
symbolizer = Awsm::Debug::Symbolizer.new(wasm)
imports = Awsm::Binary::Parser.parse(wasm).import_func_count
ends = function_ends(wasm)
STDIN.each_line do |line|
  address = line.to_u64(16, prefix: true)
  index = ends.bsearch_index { |stop| stop > address } || ends.size
  symbolizer.frames(imports + index, address).each do |frame|
    location = frame.location
    puts "#{line}\t#{frame.name}\t#{location.try(&.file)}\t#{location.try(&.line)}\t#{location.try(&.column)}\t#{location ? "located" : ""}"
  end
end
