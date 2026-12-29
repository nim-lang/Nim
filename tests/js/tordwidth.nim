discard """
  targets: "js"
  matrix: "--jsbigint64:on; --jsbigint64:off"
"""

# bug #27173
proc checkOrd[T](x: T; expected: int) =
  var a: array[1, int]
  var s = @[0]
  a[0] = ord(x)
  s[0] = ord(x)
  doAssert ord(x) == expected
  doAssert a[0] == s[0]

checkOrd(high(uint32), -1)
checkOrd(0x8000_0000'u32, low(int))
checkOrd(high(uint), -1)
checkOrd(0x1_0000_0005'i64, 5)
checkOrd(0x1_ffff_ffff'u64, -1)

type Wide = enum first, last = 0xffff_ffff'i64
checkOrd(last, -1)

when compileOption("jsbigint64"):
  checkOrd(high(uint64), -1)
  checkOrd(low(int64) + 11, 11)
