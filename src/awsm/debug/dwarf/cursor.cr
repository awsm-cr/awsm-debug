# :nodoc:
module Awsm::Debug::Dwarf
  # Raised inside of this module for data that cannot be understood. Never
  # leaves it: bad debug information is treated like none.
  class Malformed < Awsm::Error::Base
  end

  # Limits the work spent on debug information.
  #
  # DWARF lets many small entries refer to the same large table, so work is not
  # otherwise bounded by the size of the input.
  class Budget
    def initialize(@left : Int64)
    end

    # Raises `Malformed` once the budget is used up.
    def spend(amount : Int) : Nil
      @left -= amount
      raise Malformed.new("Debug information takes too much work") if @left < 0
    end
  end

  # Reads the primitive values of DWARF.
  struct Cursor
    getter position : Int32

    # Whether section offsets have eight bytes instead of four.
    property? wide : Bool

    def initialize(@bytes : Bytes, position : Int = 0, @wide : Bool = false)
      raise Malformed.new("Offset out of bounds") unless 0 <= position <= @bytes.size
      @position = position.to_i32
    end

    def eof? : Bool
      @position >= @bytes.size
    end

    # Number of bytes left.
    def size : Int32
      @bytes.size - @position
    end

    def take(count : Int) : Bytes
      raise Malformed.new("Unexpected end") unless 0 <= count <= size
      bytes = @bytes[@position, count]
      @position += count.to_i32
      bytes
    end

    def u8 : UInt8
      take(1)[0]
    end

    # Reads an integer of *size* bytes.
    def unsigned(size : Int) : UInt64
      raise Malformed.new("Unsupported size") if size > 8
      take(size).reverse_each.reduce(0_u64) { |value, byte| value << 8 | byte }
    end

    # Reads an offset into a section.
    def offset : UInt64
      unsigned(wide? ? 8 : 4)
    end

    # Reads the length of a unit, and with it the size of its offsets. Returns
    # a cursor over the unit, and leaves this one behind it.
    def unit : Cursor
      length = unsigned(4)
      @wide = length == 0xffff_ffff
      length = unsigned(8) if wide?
      start = @position
      take(length)
      Cursor.new(@bytes[0, @position], start, wide?)
    end

    def uleb : UInt64
      value = 0_u64
      shift = 0
      loop do
        byte = u8
        value |= (byte & 0x7f).to_u64 << shift if shift < 64
        shift += 7
        return value if byte < 0x80
      end
    end

    def sleb : Int64
      value = 0_i64
      shift = 0
      loop do
        byte = u8
        value |= (byte & 0x7f).to_i64! << shift if shift < 64
        shift += 7
        next if byte >= 0x80
        value |= -1_i64 << shift if byte & 0x40 != 0 && shift < 64
        return value
      end
    end

    # Reads a string that ends with a zero byte.
    def string : Bytes
      size = @bytes[@position..].index(0_u8) || raise Malformed.new("Unexpected end")
      take(size + 1)[0, size]
    end
  end
end
