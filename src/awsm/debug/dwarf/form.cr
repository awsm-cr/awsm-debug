# :nodoc:
module Awsm::Debug::Dwarf
  # Encodings of attribute values.
  enum Form : UInt16
    Addr          = 0x01
    Block2        = 0x03
    Block4        = 0x04
    Data2         = 0x05
    Data4         = 0x06
    Data8         = 0x07
    String        = 0x08
    Block         = 0x09
    Block1        = 0x0a
    Data1         = 0x0b
    Flag          = 0x0c
    Sdata         = 0x0d
    Strp          = 0x0e
    Udata         = 0x0f
    RefAddr       = 0x10
    Ref1          = 0x11
    Ref2          = 0x12
    Ref4          = 0x13
    Ref8          = 0x14
    RefUdata      = 0x15
    Indirect      = 0x16
    SecOffset     = 0x17
    Exprloc       = 0x18
    FlagPresent   = 0x19
    Strx          = 0x1a
    Addrx         = 0x1b
    RefSup4       = 0x1c
    StrpSup       = 0x1d
    Data16        = 0x1e
    LineStrp      = 0x1f
    RefSig8       = 0x20
    ImplicitConst = 0x21
    Loclistx      = 0x22
    Rnglistx      = 0x23
    RefSup8       = 0x24
    Strx1         = 0x25
    Strx2         = 0x26
    Strx3         = 0x27
    Strx4         = 0x28
    Addrx1        = 0x29
    Addrx2        = 0x2a
    Addrx3        = 0x2b
    Addrx4        = 0x2c
  end

  # An attribute value as stored. What *number* means depends on the form; for
  # inline strings it is the position in the section.
  record Value, form : Form, number : UInt64 do
    # Reads a value, and moves *cursor* behind it.
    def self.read(cursor : Cursor*, form : Form, address_size : UInt8, constant : Int64 = 0_i64) : Value
      input = cursor.value
      if form.indirect?
        form = Form.from_value?(input.uleb) || raise Malformed.new("Unknown form")
        raise Malformed.new("Unsupported form") if form.indirect? || form.implicit_const?
      end
      number = case form
               in .addr?                                                        then input.unsigned(address_size)
               in .data1?, .flag?, .ref1?, .strx1?, .addrx1?                    then input.unsigned(1)
               in .data2?, .ref2?, .strx2?, .addrx2?                            then input.unsigned(2)
               in .strx3?, .addrx3?                                             then input.unsigned(3)
               in .data4?, .ref4?, .ref_sup4?, .strx4?, .addrx4?                then input.unsigned(4)
               in .data8?, .ref8?, .ref_sig8?, .ref_sup8?                       then input.unsigned(8)
               in .udata?, .ref_udata?, .strx?, .addrx?, .loclistx?, .rnglistx? then input.uleb
               in .strp?, .line_strp?, .strp_sup?, .sec_offset?, .ref_addr?     then input.offset
               in .sdata?                                                       then input.sleb.to_u64!
               in .flag_present?                                                then 1_u64
               in .implicit_const?                                              then constant.to_u64!
               in .data16?                                                      then skip(pointerof(input), 16)
               in .block1?                                                      then skip(pointerof(input), input.unsigned(1))
               in .block2?                                                      then skip(pointerof(input), input.unsigned(2))
               in .block4?                                                      then skip(pointerof(input), input.unsigned(4))
               in .block?, .exprloc?                                            then skip(pointerof(input), input.uleb)
               in .string?
                 input.position.to_u64.tap { input.string }
               in .indirect? then raise Malformed.new("Unsupported form")
               end
      cursor.value = input
      new(form, number)
    end

    private def self.skip(cursor : Cursor*, size : Int) : UInt64
      cursor.value.take(size)
      0_u64
    end
  end
end
