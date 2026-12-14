discard """
  targets: "c js"
  matrix: "--jsbigint64:on; --jsbigint64:off"
"""

# `cast` between floats and integers reinterprets the bits, on JS as on C (#22326).

import std/formatfloat

block float64_to_integer_bits:
  # every value here fits in 53 bits or is a multiple of a power of two, so it is
  # exact on JS even when 64-bit integers are Numbers (--jsbigint64:off)
  doAssert cast[int64](1.5) == 0x3FF8000000000000'i64
  doAssert cast[uint64](-0.0) == 0x8000000000000000'u64
  doAssert cast[int64](0.0) == 0
  doAssert cast[int32](cast[float32](0x3FC00000'u32)) == 0x3FC00000'i32

block integer_bits_to_float64:
  doAssert cast[float](0x4059000000000000'i64) == 100.0
  doAssert cast[float64](0x3FF8000000000000'u64) == 1.5
  doAssert $cast[float](0x8000000000000000'u64) == "-0.0"

block float32_and_32_bit_integers:
  doAssert cast[uint32](1.5'f32) == 0x3FC00000'u32
  doAssert cast[int32](-2.0'f32) == cast[int32](0xC0000000'u32)
  doAssert cast[float32](0x3FC00000'u32) == 1.5'f32
  doAssert cast[float32](0x40490000'i32) == 3.140625'f32

block small_integers_and_nan:
  doAssert cast[uint16](cast[float32](0x00004000'u32)) == 0x4000'u16
  let nan = cast[float](0x7FF8000000000000'u64)
  doAssert nan != nan

when not defined(js) or compileOption("jsbigint64"):
  # dragonbox computes with 64-bit integers, which are inexact Numbers on JS
  # without --jsbigint64
  block stdlib_float_printing_reads_the_bits:
    # dragonbox and schubfach read the float's bits with `cast`
    var buf: array[65, char]
    var n = writeFloatToBufferRoundtrip(buf, 1.5)
    doAssert buf[0 ..< n] == @['1', '.', '5']
    n = writeFloatToBufferRoundtrip(buf, 0.1)
    doAssert buf[0 ..< n] == @['0', '.', '1']
    n = writeFloatToBufferRoundtrip(buf, 1.5'f32)
    doAssert buf[0 ..< n] == @['1', '.', '5']
