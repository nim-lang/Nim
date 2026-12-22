discard """
  matrix: "--mm:refc; --mm:orc"
"""

import std/varints
import std/assertions

# xxx doesn't work with js: tvarints.nim(18, 14) `wrLen == rdLen`  [AssertionDefect]

block:
  var dest: array[50, byte]
  var got: uint64

  for test in [0xFFFF_FFFF_FFFFF_FFFFu64, 77u64, 0u64, 10_000_000u64, uint64(high(int64)),
              uint64(high(int32)), uint64(high(int32)), uint64(high(int64))]:
    let wrLen = writeVu64(dest, test)
    let rdLen = readVu64(dest, got)
    doAssert wrLen == rdLen
    doAssert got == test

  for test in 0u64..300u64:
    let wrLen = writeVu64(dest, test)
    let rdLen = readVu64(dest, got)
    doAssert wrLen == rdLen
    doAssert got == test

  # check this also works for floats:
  for test in [0.0, 0.1, 2.0, +Inf, NegInf]:
    let t = cast[uint64](test)
    let wrLenB = writeVu64(dest, t)
    let rdLenB = readVu64(dest, got)
    doAssert wrLenB == rdLenB
    doAssert cast[float64](got) == test

block:
  var hugeIntArray: array[9, byte]
  var readedInt: uint64

  template chk(a) =
    let b = cast[uint64](a)
    doAssert writeVu64(hugeIntArray, b) == readVu64(hugeIntArray, readedInt)
    doAssert readedInt == b

  chk 0
  chk uint64.high
  chk int64.high
  chk int32.high
  chk int16.high
  chk int16.high
  chk int8.high
  chk 0.0
  chk -0.0
  chk 0.1
  chk Inf
  chk NegInf
  chk NaN
  chk 3.1415926535897932384626433

block:
  template chk(a) =
    let b = cast[uint64](a)
    doAssert encodeZigzag(decodeZigzag(b)) == b
  chk 0
  chk uint32.high
  chk int32.high
  chk int16.high
  chk int8.high
  chk 0.0
  chk 0.1
  chk 0.9555555555555555555555501
  chk Inf
  chk 3.1415926535897932384626433
  chk 2.71828182845904523536028747

block: # round trip around the largest value of every encoded length and at every bit position
  # the reader gets exactly the bytes that were written, nothing more
  const largestOfLen = [240'u64, 2287, 67823, 16777215, 0xFFFFFFFF'u64, 0xFF_FFFFFFFF'u64,
    0xFFFF_FFFFFFFF'u64, 0xFFFFFF_FFFFFFFF'u64, uint64.high] # for the lengths 1 .. maxVarIntLen
  var buf: array[maxVarIntLen, byte]
  var got: uint64
  template roundTrip(v: uint64) =
    let n = writeVu64(buf, v)
    doAssert n in 1 .. maxVarIntLen
    doAssert readVu64(buf.toOpenArray(0, n - 1), got) == n
    doAssert got == v
  for largest in largestOfLen:
    roundTrip largest - 1
    roundTrip largest
    if largest != uint64.high: roundTrip largest + 1
  for bit in 0 .. 63:
    let p = 1'u64 shl bit
    roundTrip p
    roundTrip p - 1
    roundTrip p + 1
    roundTrip 0x0123456789ABCDEF'u64 shr bit
    roundTrip 0xFEDCBA9876543210'u64 shr bit

block: # the reader ignores the bytes after the varint
  for v in [0'u64, 240, 241, 2287, 2288, 67823, 67824, 16777215, 16777216, 0xFFFFFFFF'u64,
      0x100000000'u64, 0xFF_FFFFFFFF'u64, 0x100_00000000'u64, 0xFFFF_FFFFFFFF'u64,
      0x1_0000_00000000'u64, 0xFFFFFF_FFFFFFFF'u64, 0x1_00_0000_00000000'u64, uint64.high]:
    var buf: array[maxVarIntLen + 3, byte]
    for i in 0 ..< buf.len: buf[i] = 0xA5
    let n = writeVu64(buf, v)
    var got: uint64
    doAssert readVu64(buf, got) == n
    doAssert got == v

block: # the length depends only on the value, not on what the buffer held before
  for v in [300'u64, 70000, 20000000, 5000000000'u64, 300000000000'u64, 70000000000000'u64,
      20000000000000000'u64, 0x1_00_0000_00000000'u64]:
    var zeros, ones: array[maxVarIntLen, byte]
    for i in 0 ..< ones.len: ones[i] = 0xFF
    let n = writeVu64(zeros, v)
    doAssert writeVu64(ones, v) == n
    doAssert zeros[0 ..< n] == ones[0 ..< n]
