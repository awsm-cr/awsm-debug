require "json"
require "sync"

module Awsm::Debug
  # Sort order for `Profiler#report` and `Profiler#format_report`.
  #
  # ```
  # sort = Awsm::Debug::SortBy::TotalTime
  # sort.total_time? # => true
  # ```
  enum SortBy
    # Sort by total accumulated execution time (descending).
    TotalTime
    # Sort by total invocation count (descending).
    Calls
    # Sort by average execution time per call (descending).
    AvgTime
    # Sort by maximum single-call execution time (descending).
    MaxTime
    # Sort by total accumulated gas consumed (descending).
    Gas
    # Sort by WebAssembly function index (ascending).
    FuncIndex
  end

  # Aggregated profiling statistics for a single WebAssembly function.
  #
  # Returned by `Profiler#report`.
  #
  # ```
  # stats = Awsm::Debug::FunctionStats.new(
  #   func_index: 0_u32,
  #   name: "add",
  #   calls: 10_u64,
  #   total_time: 500.microseconds,
  #   min_time: 20.microseconds,
  #   max_time: 100.microseconds,
  #   avg_time: 50.microseconds,
  #   total_gas: 1000_u64
  # )
  # stats.calls # => 10_u64
  # ```
  struct FunctionStats
    # Zero-based WebAssembly function index.
    getter func_index : UInt32

    # Resolved function name (or `"func[N]"` when unnamed).
    getter name : String

    # Total number of recorded invocations.
    getter calls : UInt64

    # Total accumulated wall-clock execution duration.
    getter total_time : Time::Span

    # Shortest single-call duration recorded.
    getter min_time : Time::Span

    # Longest single-call duration recorded.
    getter max_time : Time::Span

    # Mean duration per call (`total_time / calls`).
    getter avg_time : Time::Span

    # Total gas units consumed across all calls.
    getter total_gas : UInt64

    # Creates a new `FunctionStats` snapshot.
    #
    # - *func_index*: Zero-based WebAssembly function index.
    # - *name*: Display name of the function.
    # - *calls*: Total invocation count.
    # - *total_time*: Total accumulated duration.
    # - *min_time*: Minimum single-call duration.
    # - *max_time*: Maximum single-call duration.
    # - *avg_time*: Average duration per call.
    # - *total_gas*: Total accumulated gas consumed.
    #
    # ```
    # stats = Awsm::Debug::FunctionStats.new(
    #   0_u32, "main", 1_u64, 1.millisecond, 1.millisecond, 1.millisecond, 1.millisecond, 0_u64
    # )
    # stats.name # => "main"
    # ```
    def initialize(
      @func_index : UInt32,
      @name : String,
      @calls : UInt64,
      @total_time : Time::Span,
      @min_time : Time::Span,
      @max_time : Time::Span,
      @avg_time : Time::Span,
      @total_gas : UInt64,
    )
    end
  end

  # Thread-safe, low-contention per-function WebAssembly profiler.
  #
  # Uses a `Sync::RWLock` for the function registry and lock-free `Atomic`
  # counters for all per-function metrics (call count, total/min/max duration,
  # and optional gas accounting), making it safe for concurrent multi-threaded
  # (`-Dmt`) execution without using `Mutex`.
  #
  # ```
  # profiler = Awsm::Debug::Profiler.new
  # value = profiler.measure(0_u32, gas: 42_u64) { 1 + 1 }
  # value                       # => 2
  # profiler.report.first.calls # => 1_u64
  # ```
  class Profiler
    # :nodoc:
    private class AtomicEntry
      def initialize
        @calls = Atomic(UInt64).new(0_u64)
        @total_nanos = Atomic(UInt64).new(0_u64)
        @min_nanos = Atomic(UInt64).new(UInt64::MAX)
        @max_nanos = Atomic(UInt64).new(0_u64)
        @total_gas = Atomic(UInt64).new(0_u64)
      end

      def record(nanos : UInt64, gas : UInt64) : Nil
        @calls.add(1_u64)
        @total_nanos.add(nanos)
        @total_gas.add(gas) if gas > 0_u64

        loop do
          current = @min_nanos.get
          break if nanos >= current
          _, swapped = @min_nanos.compare_and_set(current, nanos)
          break if swapped
        end

        loop do
          current = @max_nanos.get
          break if nanos <= current
          _, swapped = @max_nanos.compare_and_set(current, nanos)
          break if swapped
        end
      end

      def snapshot(func_index : UInt32, name : String) : FunctionStats
        calls = @calls.get
        total_nanos = @total_nanos.get
        min_raw = @min_nanos.get
        min_nanos = (calls == 0_u64 || min_raw == UInt64::MAX) ? 0_u64 : min_raw
        max_nanos = @max_nanos.get
        avg_nanos = calls > 0_u64 ? (total_nanos // calls) : 0_u64
        total_gas = @total_gas.get

        FunctionStats.new(
          func_index: func_index,
          name: name,
          calls: calls,
          total_time: nanos_to_span(total_nanos),
          min_time: nanos_to_span(min_nanos),
          max_time: nanos_to_span(max_nanos),
          avg_time: nanos_to_span(avg_nanos),
          total_gas: total_gas
        )
      end

      private def nanos_to_span(nanos : UInt64) : Time::Span
        seconds = (nanos // 1_000_000_000_u64).to_i64
        rem = (nanos % 1_000_000_000_u64).to_i32
        Time::Span.new(seconds: seconds, nanoseconds: rem)
      end
    end

    @lock : Sync::RWLock
    @entries : Hash(UInt32, AtomicEntry)

    # Creates a new empty `Profiler`.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # profiler.report.empty? # => true
    # ```
    def initialize
      @lock = Sync::RWLock.new
      @entries = {} of UInt32 => AtomicEntry
    end

    # Records a single function invocation with its measured *duration* and
    # optional *gas* consumption.
    #
    # Negative durations are clamped to `Time::Span.zero`.
    #
    # - *func_index*: Zero-based WebAssembly function index.
    # - *duration*: Elapsed execution time for the call.
    # - *gas*: Optional gas units consumed during the call (default `0_u64`).
    # - Returns: `nil`.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # profiler.record(0_u32, 250.microseconds, gas: 120_u64)
    # profiler.report.first.total_gas # => 120_u64
    # ```
    def record(func_index : UInt32, duration : Time::Span, gas : UInt64 = 0_u64) : Nil
      nanos = duration <= Time::Span.zero ? 0_u64 : duration.total_nanoseconds.to_u64
      entry = fetch_or_create_entry(func_index)
      entry.record(nanos, gas)
    end

    # Times the execution of *block*, records the elapsed duration under
    # *func_index*, and returns the block's result.
    #
    # The duration is recorded even if the block raises an exception.
    #
    # - *func_index*: Zero-based WebAssembly function index.
    # - *gas*: Optional gas units to attribute to this call (default `0_u64`).
    # - Returns: The return value of the yielded block.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # sum = profiler.measure(0_u32) { 20 + 22 }
    # sum # => 42
    # ```
    def measure(func_index : UInt32, gas : UInt64 = 0_u64, &)
      start = Time.instant
      begin
        yield
      ensure
        record(func_index, Time.instant - start, gas)
      end
    end

    # Generates a sorted snapshot of profiling statistics for all recorded
    # functions.
    #
    # - *symbolizer*: Optional `Symbolizer` used to resolve function names.
    # - *sort_by*: Sort criterion (defaults to `SortBy::TotalTime`).
    # - Returns: An `Array(FunctionStats)` ordered by *sort_by*.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # profiler.record(0_u32, 1.millisecond)
    # profiler.record(1_u32, 5.milliseconds)
    # profiler.report.first.func_index # => 1_u32
    # ```
    def report(
      symbolizer : Symbolizer? = nil,
      sort_by : SortBy = SortBy::TotalTime,
    ) : Array(FunctionStats)
      stats = @lock.read do
        @entries.map do |func_index, entry|
          name = symbolizer.try(&.function_name(func_index)) || "func[#{func_index}]"
          entry.snapshot(func_index, name)
        end
      end

      stats.sort! do |a, b|
        cmp = case sort_by
              when SortBy::TotalTime then b.total_time <=> a.total_time
              when SortBy::Calls     then b.calls <=> a.calls
              when SortBy::AvgTime   then b.avg_time <=> a.avg_time
              when SortBy::MaxTime   then b.max_time <=> a.max_time
              when SortBy::Gas       then b.total_gas <=> a.total_gas
              when SortBy::FuncIndex then a.func_index <=> b.func_index
              else                        0
              end
        cmp == 0 ? (a.func_index <=> b.func_index) : cmp
      end

      stats
    end

    # Longest name in a table, in characters. All rows are as wide as the longest.
    private MAX_NAME = 100

    # Formats a human-readable table summarizing all recorded functions.
    #
    # Names come from the module: they are shortened if they are very long, and
    # characters that are not printable are escaped.
    #
    # - *symbolizer*: Optional `Symbolizer` used to resolve function names.
    # - *sort_by*: Sort criterion (defaults to `SortBy::TotalTime`).
    # - Returns: A formatted multi-line table string.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # profiler.record(0_u32, 1.millisecond, gas: 50_u64)
    # table = profiler.format_report
    # table.includes?("func[0]") # => true
    # ```
    def format_report(
      symbolizer : Symbolizer? = nil,
      sort_by : SortBy = SortBy::TotalTime,
    ) : String
      rows = report(symbolizer: symbolizer, sort_by: sort_by)
      return "No profiling data recorded." if rows.empty?

      include_gas = rows.any? { |r| r.total_gas > 0_u64 }
      headers = ["Function", "Calls", "Total", "Avg", "Min", "Max"]
      headers << "Gas" if include_gas

      formatted = rows.map do |r|
        cols = [
          printable(r.name),
          r.calls.to_s,
          format_duration(r.total_time),
          format_duration(r.avg_time),
          format_duration(r.min_time),
          format_duration(r.max_time),
        ]
        cols << r.total_gas.to_s if include_gas
        cols
      end

      widths = headers.map_with_index do |h, idx|
        max_w = h.size
        formatted.each do |row|
          w = row[idx].size
          max_w = w if w > max_w
        end
        max_w
      end

      String.build do |io|
        write_table_row(io, headers, widths)
        io << '\n'
        widths.each_with_index do |w, idx|
          io << "  " if idx > 0
          w.times { io << '-' }
        end
        formatted.each do |row|
          io << '\n'
          write_table_row(io, row, widths)
        end
      end
    end

    # Exports recorded profiling data in the Speedscope JSON profile format
    # (`https://www.speedscope.app/file-format-schema.json`).
    #
    # Each profiled function is emitted as a frame and weighted sample using
    # its accumulated duration in nanoseconds.
    #
    # - *symbolizer*: Optional `Symbolizer` used to resolve function names.
    # - *name*: Profile name embedded in the Speedscope JSON (default `"awsm-profile"`).
    # - Returns: A valid Speedscope JSON string.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # profiler.record(0_u32, 2.milliseconds)
    # json = profiler.to_speedscope_json
    # json.includes?("speedscope") # => true
    # ```
    def to_speedscope_json(
      symbolizer : Symbolizer? = nil,
      name : String = "awsm-profile",
    ) : String
      rows = report(symbolizer: symbolizer, sort_by: SortBy::TotalTime)
      end_value = rows.sum(0_u64) { |r| r.total_time.total_nanoseconds.to_u64 }

      JSON.build do |json|
        json.object do
          json.field "$schema", "https://www.speedscope.app/file-format-schema.json"
          json.field "version", "0.0.1"
          json.field "name", name
          json.field "exporter", "awsm-debug"
          json.field "shared" do
            json.object do
              json.field "frames" do
                json.array do
                  rows.each do |r|
                    json.object do
                      json.field "name", r.name
                    end
                  end
                end
              end
            end
          end
          json.field "profiles" do
            json.array do
              json.object do
                json.field "type", "sampled"
                json.field "name", name
                json.field "unit", "nanoseconds"
                json.field "startValue", 0
                json.field "endValue", end_value
                json.field "samples" do
                  json.array do
                    rows.each_index do |idx|
                      json.array { json.number(idx) }
                    end
                  end
                end
                json.field "weights" do
                  json.array do
                    rows.each do |r|
                      json.number(r.total_time.total_nanoseconds.to_u64)
                    end
                  end
                end
              end
            end
          end
        end
      end
    end

    # Clears all recorded profiling metrics.
    #
    # - Returns: `nil`.
    #
    # ```
    # profiler = Awsm::Debug::Profiler.new
    # profiler.record(0_u32, 1.millisecond)
    # profiler.reset
    # profiler.report.empty? # => true
    # ```
    def reset : Nil
      @lock.write { @entries.clear }
    end

    private def fetch_or_create_entry(func_index : UInt32) : AtomicEntry
      if entry = @lock.read { @entries[func_index]? }
        return entry
      end
      @lock.write do
        @entries[func_index] ||= AtomicEntry.new
      end
    end

    private def printable(name : String) : String
      text = String.build do |io|
        name.each_char.first(MAX_NAME + 1).each { |char| io << (char.printable? ? char : char.unicode_escape) }
      end
      text.size > MAX_NAME ? "#{text[0, MAX_NAME - 1]}…" : text
    end

    private def format_duration(span : Time::Span) : String
      nanos = span.total_nanoseconds
      if nanos >= 1_000_000_000.0
        sprintf("%.3fs", span.total_seconds)
      elsif nanos >= 1_000_000.0
        sprintf("%.3fms", span.total_milliseconds)
      elsif nanos >= 1_000.0
        sprintf("%.3fus", span.total_microseconds)
      else
        "#{nanos.to_u64}ns"
      end
    end

    private def write_table_row(io : IO, cols : Array(String), widths : Array(Int32)) : Nil
      cols.each_with_index do |col, idx|
        io << "  " if idx > 0
        if idx == 0
          io << col.ljust(widths[idx])
        else
          io << col.rjust(widths[idx])
        end
      end
    end
  end
end
