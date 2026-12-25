require "../../spec_helper"
require "json"

private def symbolizer(exports : Hash(UInt32, String)) : Awsm::Debug::Symbolizer
  mod = Awsm::AST::Module.new
  exports.each { |index, name| mod.exports << Awsm::AST::Export.new(name, Awsm::Types::ExternalKind::Function, index) }
  Awsm::Debug::Symbolizer.new(mod)
end

describe Awsm::Debug::Profiler do
  it "records call counts, min/max/avg/total durations, and gas" do
    profiler = Awsm::Debug::Profiler.new
    profiler.record(0_u32, 100.microseconds, gas: 10_u64)
    profiler.record(0_u32, 300.microseconds, gas: 25_u64)
    profiler.record(0_u32, 200.microseconds, gas: 15_u64)

    stats = profiler.report
    stats.size.should eq(1)
    s = stats.first
    s.func_index.should eq(0_u32)
    s.name.should eq("func[0]")
    s.calls.should eq(3_u64)
    s.total_time.should eq(600.microseconds)
    s.min_time.should eq(100.microseconds)
    s.max_time.should eq(300.microseconds)
    s.avg_time.should eq(200.microseconds)
    s.total_gas.should eq(50_u64)
  end

  it "measures block execution and returns the block value" do
    profiler = Awsm::Debug::Profiler.new
    result = profiler.measure(4_u32, gas: 77_u64) do
      21 * 2
    end

    result.should eq(42)
    stats = profiler.report
    stats.size.should eq(1)
    stats.first.func_index.should eq(4_u32)
    stats.first.calls.should eq(1_u64)
    stats.first.total_gas.should eq(77_u64)
  end

  it "sorts reports by all SortBy criteria and resolves names via Symbolizer" do
    sym = symbolizer({
      0_u32 => "fast_many",
      1_u32 => "slow_once",
      2_u32 => "gas_heavy",
    })

    profiler = Awsm::Debug::Profiler.new
    5.times { profiler.record(0_u32, 10.microseconds, gas: 5_u64) }    # total 50us, calls 5, gas 25
    profiler.record(1_u32, 500.microseconds, gas: 10_u64)              # total 500us, calls 1, gas 10
    2.times { profiler.record(2_u32, 100.microseconds, gas: 500_u64) } # total 200us, calls 2, gas 1000

    profiler.report(sym, Awsm::Debug::SortBy::TotalTime).map(&.name).should eq(["slow_once", "gas_heavy", "fast_many"])
    profiler.report(sym, Awsm::Debug::SortBy::Calls).map(&.name).should eq(["fast_many", "gas_heavy", "slow_once"])
    profiler.report(sym, Awsm::Debug::SortBy::AvgTime).map(&.name).should eq(["slow_once", "gas_heavy", "fast_many"])
    profiler.report(sym, Awsm::Debug::SortBy::MaxTime).map(&.name).should eq(["slow_once", "gas_heavy", "fast_many"])
    profiler.report(sym, Awsm::Debug::SortBy::Gas).map(&.name).should eq(["gas_heavy", "fast_many", "slow_once"])
    profiler.report(sym, Awsm::Debug::SortBy::FuncIndex).map(&.name).should eq(["fast_many", "slow_once", "gas_heavy"])
  end

  it "formats a human-readable report table and resets cleanly" do
    sym = symbolizer({0_u32 => "compute"})
    profiler = Awsm::Debug::Profiler.new
    profiler.format_report(sym).should eq("No profiling data recorded.")

    profiler.record(0_u32, 1500.microseconds, gas: 250_u64)
    table = profiler.format_report(sym)
    table.includes?("Function").should be_true
    table.includes?("compute").should be_true
    table.includes?("Gas").should be_true
    table.includes?("250").should be_true

    profiler.reset
    profiler.report.should be_empty
  end

  it "keeps names from forging or bloating a table" do
    sym = symbolizer({0_u32 => "a\nfunc[7]  1\e[2J\u202E", 1_u32 => "b" * 100_000})
    profiler = Awsm::Debug::Profiler.new
    2_u32.times { |index| profiler.record(index, 1.millisecond) }
    lines = profiler.format_report(sym).lines
    lines.size.should eq(4)
    lines[2].should start_with("a\\nfunc[7]  1\\u001B[2J\\u202E ".sub("\\n", "\\u000A"))
    lines[3].should start_with("#{"b" * 99}…  ")
    lines.max_of(&.size).should be < 200
  end

  it "exports valid Speedscope JSON" do
    sym = symbolizer({0_u32 => "main", 1_u32 => "work"})
    profiler = Awsm::Debug::Profiler.new
    profiler.record(0_u32, 2.milliseconds)
    profiler.record(1_u32, 3.milliseconds)

    raw = profiler.to_speedscope_json(sym, name: "test-prof")
    parsed = JSON.parse(raw)
    parsed["$schema"].as_s.should eq("https://www.speedscope.app/file-format-schema.json")
    parsed["version"].as_s.should eq("0.0.1")
    parsed["name"].as_s.should eq("test-prof")

    frames = parsed["shared"]["frames"].as_a.map { |f| f["name"].as_s }
    frames.should eq(["work", "main"])

    profile = parsed["profiles"][0]
    profile["type"].as_s.should eq("sampled")
    profile["unit"].as_s.should eq("nanoseconds")
    profile["endValue"].as_i64.should eq(5_000_000_i64)
    profile["weights"].as_a.map(&.as_i64).should eq([3_000_000_i64, 2_000_000_i64])
  end

  it "is thread-safe under concurrent multi-fiber recording" do
    profiler = Awsm::Debug::Profiler.new
    workers = 8
    iterations = 250
    done = Channel(Nil).new(workers)

    workers.times do |w|
      spawn do
        iterations.times do |i|
          fn_idx = (i % 4).to_u32
          profiler.record(fn_idx, ((w + 1) * 10).nanoseconds, gas: 3_u64)
        end
        done.send(nil)
      end
    end

    workers.times { done.receive }

    stats = profiler.report(sort_by: Awsm::Debug::SortBy::FuncIndex)
    stats.size.should eq(4)
    total_calls = stats.sum(&.calls)
    total_gas = stats.sum(&.total_gas)
    total_calls.should eq((workers * iterations).to_u64)
    total_gas.should eq((workers * iterations * 3).to_u64)
  end
end
