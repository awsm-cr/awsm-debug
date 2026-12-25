# Compares source locations found by awsm-debug with those of other tools.
#
#     crystal build --release conformance/locate.cr -o locate
#     crystal run conformance/run.cr -- ./locate
#
# For addresses all over the code section of each module, files, lines, columns and the
# nesting of inlined functions have to equal what `wasm-tools addr2line` says, and function
# names what `llvm-symbolizer` says. The tools may be given as WASM_TOOLS and
# LLVM_SYMBOLIZER (23 or newer). Modules are compiled from `programs` unless some are named.
require "awsm-ast/conformance/driver"
require "json"
require "./programs"

# Where a frame is. Without a file, or a line or column of 0, that is not known.
record Place, file : String, line : Int32, column : Int32 do
  def inspect(io : IO) : Nil
    io << file << ':' << line << ':' << column
  end
end

# Frames by address, with the innermost first.
alias Places = Hash(String, Array(Place))
alias Names = Hash(String, Array(String))

class Comparison
  MAX_ADDRESSES = 6000
  # Versions 18 and 20 of llvm-symbolizer give lines and names of different places for one
  # address in a module, so they can't be the reference.
  MIN_LLVM = 23

  def initialize(@locate : String, @tools : String, @symbolizer : String)
    version = Driver.run!(@symbolizer, ["--version"]).output.match(/version (\d+)/).try(&.[1].to_i) || 0
    Driver.fail("llvm-symbolizer #{MIN_LLVM} or newer is needed") if version < MIN_LLVM
  end

  # Prints how a module compares. Returns whether everything is the same.
  def check(path : String) : Bool
    addresses = addresses(path)
    places, names = with_awsm(path, addresses)
    expected_places, expected_names = with_wasm_tools(path, addresses), with_llvm(path, addresses)
    wrong_places = addresses.reject { |address| places[address] == expected_places[address]? }
    # Both name the functions of the module alike, but llvm-symbolizer has none for the few
    # addresses that belong to no instruction.
    located = addresses.reject { |address| places[address].empty? }
    wrong_names = located.reject { |address| names[address] == expected_names[address]? }
    inlined = places.count { |_, frames| frames.size > 1 }
    puts "#{File.basename(path).ljust(28)} #{addresses.size} addresses, #{located.size} located, #{inlined} inlined, " \
         "#{wrong_places.size} wrong places, #{wrong_names.size}/#{located.size} wrong names"
    wrong_places.first(3).each { |address| puts "  place #{address} #{places[address]} expected #{expected_places[address]?}" }
    wrong_names.first(3).each { |address| puts "  name #{address} #{names[address]} expected #{expected_names[address]?}" }
    wrong_places.empty? && wrong_names.empty? && !located.empty?
  end

  # Addresses all over the code section.
  private def addresses(path : String) : Array(String)
    section = Driver.run!(@tools, ["objdump", path]).output.match(/^\s*code\s*\|\s*0x([0-9a-f]+) -\s*0x([0-9a-f]+)/m)
    first, last = section ? {section[1].to_i(16), section[2].to_i(16)} : Driver.fail("#{path} has no code")
    # Odd, not to favour an alignment.
    step = {(last - first) // MAX_ADDRESSES, 1}.max | 1
    (first...last).step(step).map { |address| "0x#{address.to_s(16)}" }.to_a
  end

  private def with_awsm(path : String, addresses : Array(String)) : {Places, Names}
    places = addresses.to_h { |address| {address, [] of Place} }
    names = addresses.to_h { |address| {address, [] of String} }
    ask(@locate, [path], addresses).each_line do |line|
      address, name, file, row, column, located = line.split('\t')
      names[address] << name
      places[address] << Place.new(file, row.to_i? || 0, column.to_i? || 0) unless located.empty?
    end
    {places, names}
  end

  private def with_wasm_tools(path : String, addresses : Array(String)) : Places
    places = Places.new
    addresses.each_slice(1000) do |some|
      frames = [] of Place
      Driver.run!(@tools, ["addr2line", path] + some, timeout: 2.minutes).output.each_line do |line|
        # Further frames of an address have none before them.
        if match = line.match(/^(0x[0-9a-f]+): (.*)/)
          places[match[1]] = frames = [] of Place
          line = match[2]
        end
        next if line.starts_with?("no dwarf frames")
        place = line.match(/ (\S*\/\S*?)(?::(\d+))?(?::(\d+))?$/)
        frames << (place ? Place.new(place[1], place[2]?.try(&.to_i) || 0, place[3]?.try(&.to_i) || 0) : Place.new("", 0, 0))
      end
    end
    places
  end

  private def with_llvm(path : String, addresses : Array(String)) : Names
    ask(@symbolizer, ["--obj=#{path}", "--no-demangle", "--output-style=JSON"], addresses).lines.to_h do |line|
      item = JSON.parse(line)
      {item["Address"].as_s, item["Symbol"]?.try(&.as_a.map(&.["FunctionName"].as_s)) || [] of String}
    end
  end

  private def ask(program : String, arguments : Array(String), addresses : Array(String)) : String
    Driver.run!(program, arguments, input: addresses.join { |address| "#{address}\n" }, timeout: 2.minutes).output
  end
end

work = File.join(__DIR__, ".work")
parser = OptionParser.new do |options|
  options.banner = "Usage: run LOCATE [MODULE...] [options], where LOCATE is built from conformance/locate.cr"
  options.on("--work DIRECTORY", "where the programs are compiled") { |directory| work = directory }
end
parser.parse
Driver.fail(parser.to_s) if ARGV.empty?
comparison = Comparison.new(File.expand_path(ARGV[0]), Driver.tool("WASM_TOOLS", "wasm-tools"), Driver.tool("LLVM_SYMBOLIZER", "llvm-symbolizer"))
modules = ARGV.size > 1 ? ARGV.skip(1) : Driver.locked(work) { |place| Programs.build(place) }
exit 1 unless modules.map { |path| comparison.check(path) }.all?
