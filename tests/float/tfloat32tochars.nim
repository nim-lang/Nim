discard """
  targets: "c"
"""

# float32ToChars must write only inside the buffer it is given, also for 0, inf and nan.
import std/private/schubfach

proc check(v: float32; expected: string; forceTrailingDotZero = false) =
  var big: array[96, char]
  for c in big.mitems:
    c = '#'
  let n = float32ToChars(big.toOpenArray(16, 79), v, forceTrailingDotZero)
  doAssert n == expected.len
  var actual = ""
  for i in 16 ..< 16 + n:
    actual.add big[i]
  doAssert actual == expected
  for i in 0 ..< 16:
    doAssert big[i] == '#'
  for i in 80 ..< 96:
    doAssert big[i] == '#'

check(0.0'f32, "0")
check(-0.0'f32, "-0")
check(0.0'f32, "0.0", true)
check(-0.0'f32, "-0.0", true)
check(Inf.float32, "inf")
check(-Inf.float32, "-inf")
check(NaN.float32, "nan")

doAssert $0.0'f32 == "0.0"
doAssert $(-0.0'f32) == "-0.0"
doAssert $Inf.float32 == "inf"
doAssert $(-Inf.float32) == "-inf"
doAssert $NaN.float32 == "nan"
