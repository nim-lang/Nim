discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c cpp"
"""

import std/[parseutils, sequtils, sugar, formatfloat]
import std/assertions

proc test() =
  let input = "$test{}  $this is ${an{  example}}  "
  let expected = @[(ikVar, "test"), (ikStr, "{}  "), (ikVar, "this"),
                    (ikStr, " is "), (ikExpr, "an{  example}"), (ikStr, "  ")]
  doAssert toSeq(interpolatedFragments(input)) == expected

  var value = 0
  discard parseHex("0x38", value)
  doAssert value == 56

  value = -1
  doAssert(parseSaturatedNatural("848", value) == 3)
  doAssert value == 848

  value = -1
  discard parseSaturatedNatural("84899999999999999999324234243143142342135435342532453", value)
  doAssert value == high(int)

  value = -1
  discard parseSaturatedNatural("9223372036854775808", value)
  doAssert value == high(int)

  value = -1
  discard parseSaturatedNatural("9223372036854775807", value)
  doAssert value == high(int)

  value = -1
  discard parseSaturatedNatural("18446744073709551616", value)
  doAssert value == high(int)

  value = -1
  discard parseSaturatedNatural("18446744073709551615", value)
  doAssert value == high(int)

  value = -1
  doAssert(parseSaturatedNatural("1_000_000", value) == 9)
  doAssert value == 1_000_000

  var i64Value: int64 = 0'i64
  discard parseBiggestInt("9223372036854775807", i64Value)
  doAssert i64Value == 9223372036854775807

  block:
    var f: float = 0.0
    let res = collect:
      for x in ["9.123456789012345+","11.123456789012345+","9.123456789012345-","8.123456789012345+","9.12345678901234-","9.123456789012345"]:
        (parseFloat(x, f, 0), $f)
    doAssert res == @[(17, "9.123456789012344"), (18, "11.123456789012344"),
                      (17, "9.123456789012344"), (17, "8.123456789012344"),
                      (16, "9.12345678901234"), (17, "9.123456789012344")]

test()
static: test()

block: # parseBin: underscores, start offset, maxLen and input without a binary digit
  var value = 99
  let prefix = ['0', 'b']
  doAssert parseBin(prefix.toOpenArray(0, 0), value) == 1
  doAssert value == 0
  value = 99
  doAssert parseBin("0b10_01x", value) == 7
  doAssert value == 9
  value = 99
  doAssert parseBin("prefix101tail", value, 6) == 3
  doAssert value == 5
  doAssert parseBin("10101", value, maxLen = 3) == 3
  doAssert value == 5
  value = 99
  doAssert parseBin("2", value) == 0
  doAssert value == 99

block: # parseOct: openArray slice, 0o prefix, maxLen and input without an octal digit
  var value = 99
  let prefix = ['0', 'o']
  doAssert parseOct(prefix.toOpenArray(0, 0), value) == 1
  doAssert value == 0
  value = 99
  doAssert parseOct("0o17x", value) == 4
  doAssert value == 15
  doAssert parseOct("765", value, maxLen = 2) == 2
  doAssert value == 0o76
  value = 99
  doAssert parseOct("8", value) == 0
  doAssert value == 99

block: # parseHex: openArray slice, the # prefix and mixed letter case
  var value = 0
  let prefix = ['0', 'x']
  var parsed = 99
  doAssert parseHex(prefix.toOpenArray(0, 0), parsed) == 1
  doAssert parsed == 0
  doAssert parseHex("#aBc!", value) == 4
  doAssert value == 0xABC

block: # parseIdent: returned length and string, openArray slices, a missing start character
  var ident = "unchanged"
  doAssert parseIdent("_name9", ident) == 6
  doAssert ident == "_name9"
  let chars = ['a', 'b', 'c']
  doAssert parseIdent(chars.toOpenArray(0, 1), ident) == 2
  doAssert ident == "ab"
  let adjacentChar = ['a']
  doAssert parseIdent(adjacentChar.toOpenArray(0, -1), ident) == 0
  doAssert ident == "ab"
  doAssert parseIdent(adjacentChar.toOpenArray(0, -1)) == ""
  doAssert parseIdent("9name") == ""
  doAssert parseIdent("_name9!", ident) == 6
  doAssert ident == "_name9"
  doAssert parseIdent("9name", ident) == 0
  doAssert ident == "_name9"
  doAssert parseIdent("a") == "a"
  doAssert parseIdent("ab!") == "ab"
  doAssert parseIdent("a", ident) == 1
  doAssert ident == "a"

block: # parseChar on a string: default and explicit start positions
  var c = 'z'
  doAssert parseChar("abc", c) == 1
  doAssert c == 'a'
  doAssert parseChar("abc", c, 2) == 1
  doAssert c == 'c'
  doAssert parseChar("q", c) == 1
  doAssert c == 'q'

block: # parseChar on an empty slice leaves the output unchanged
  var empty: seq[char]
  var c = 'x'
  doAssert parseChar(empty, c) == 0
  doAssert c == 'x'

block: # skipIgnoreCase and skip: partial token, short input and openArray slices
  doAssert skipIgnoreCase("cApital", "CAP") == 3
  doAssert skipIgnoreCase("cApital", "cat") == 0
  doAssert skipIgnoreCase("x", "A") == 0
  doAssert skipIgnoreCase("", "a") == 0
  let input = ['A', 'B', 'C']
  let token = ['A', 'B', 'C']
  doAssert skip(input.toOpenArray(0, 1), token.toOpenArray(0, 1)) == 2
  doAssert skipIgnoreCase(input.toOpenArray(0, 1), token.toOpenArray(0, 1)) == 2

block: # skipWhitespace, skipUntil, skipWhile, parseUntil and parseWhile return the consumed length
  doAssert skipWhitespace(" \tA") == 2
  let blanks = [' ', ' ', ' ']
  doAssert skipWhitespace(blanks.toOpenArray(0, 1)) == 2
  doAssert skip("abc", "ab") == 2
  doAssert skip("abc", "bc", 1) == 2
  doAssert skipUntil("abc,def", {','}) == 3
  doAssert skipUntil("abc,def", ',') == 3
  doAssert skipWhile("111x", {'0'..'9'}) == 3
  let prefix = ['a', 'b']
  doAssert skipUntil(prefix.toOpenArray(0, 0), {','}) == 1
  doAssert skipUntil(prefix.toOpenArray(0, 0), ',') == 1
  let digits = ['1', '2', '3']
  doAssert skipWhile(digits.toOpenArray(0, 1), {'0'..'9'}) == 2
  var token = "old"
  doAssert parseUntil("abc,def", token, {','}) == 3
  doAssert token == "abc"
  doAssert parseUntil("abc,def", token, ',') == 3
  doAssert token == "abc"
  doAssert parseUntil("abc::def", token, "::") == 3
  doAssert token == "abc"
  doAssert parseWhile("123x", token, {'0'..'9'}) == 3
  doAssert token == "123"
  let input = ['a', 'b', 'c']
  doAssert parseUntil(input.toOpenArray(0, 1), token, ',') == 2
  doAssert token == "ab"
  doAssert parseUntil(input.toOpenArray(0, 1), token, {','}) == 2
  doAssert token == "ab"
  let partialDelimiter = ['a', ':', ':']
  doAssert parseUntil(partialDelimiter.toOpenArray(0, 1), token, "::") == 2
  doAssert token == "a:"
  doAssert parseWhile(digits.toOpenArray(0, 1), token, {'0'..'9'}) == 2
  doAssert token == "12"
  doAssert skipUntil("abc", {'x'}) == 3
  doAssert skipUntil("abc", 'x') == 3
  doAssert skipUntil("abc", {'a'}) == 0
  doAssert skipUntil("abc", 'a') == 0
  doAssert skipWhile("abc", {'x'}) == 0
  doAssert parseUntil("abc", token, {'x'}) == 3
  doAssert token == "abc"
  doAssert parseUntil("abc", token, 'x') == 3
  doAssert token == "abc"
  doAssert parseUntil("abc", token, 'a') == 0
  doAssert token == ""
  doAssert parseWhile("abc", token, {'x'}) == 0
  doAssert token == ""

block: # captureBetween: unterminated capture, default second delimiter, delimiter at index 0
  doAssert captureBetween("x<one>y", '<', '>') == "one"
  doAssert captureBetween("x<one", '<', '>') == "one"
  doAssert captureBetween("x<one>y", '<') == "one>y"
  doAssert captureBetween("<one>", '<', '>') == "one"
  doAssert captureBetween("x<one\x01tail", '<') == "one\x01tail"

block: # parseUInt and parseBiggestUInt: signs, zero, nonnumeric input and overflow
  var value = 23'u
  doAssert parseUInt("+12_3tail", value) == 5
  doAssert value == 123
  value = 23
  doAssert parseUInt("0", value) == 1
  doAssert value == 0
  value = 23
  doAssert parseUInt("x", value) == 0
  doAssert value == 23
  value = 23
  doAssertRaises(ValueError):
    discard parseUInt("-1", value)
  doAssert value == 23
  var biggestValue = 23.BiggestUInt
  doAssert parseBiggestUInt("0", biggestValue) == 1
  doAssert biggestValue == 0
  biggestValue = 23
  doAssert parseBiggestUInt("+", biggestValue) == 0
  doAssert biggestValue == 23
  doAssert parseBiggestUInt("-", biggestValue) == 0
  doAssert biggestValue == 23
  doAssert parseBiggestUInt("", biggestValue) == 0
  doAssert biggestValue == 23
  doAssertRaises(ValueError):
    discard parseBiggestUInt("99999999999999999999", biggestValue)
  doAssert biggestValue == 23

block: # interpolatedFragments: escaped dollars, variables and braced expressions in short inputs
  doAssert toSeq(interpolatedFragments("$$$name")) ==
    @[(ikDollar, "$"), (ikVar, "name")]
  doAssertRaises(ValueError):
    discard toSeq(interpolatedFragments("$"))
  doAssert toSeq(interpolatedFragments("$$")) == @[(ikDollar, "$")]
  doAssert toSeq(interpolatedFragments("$x")) == @[(ikVar, "x")]
  doAssert toSeq(interpolatedFragments("${x}")) == @[(ikExpr, "x")]
  doAssert toSeq(interpolatedFragments("${{x}y}")) == @[(ikExpr, "{x}y")]
  doAssertRaises(ValueError):
    discard toSeq(interpolatedFragments("${"))

block: # parseBiggestInt and parseInt: signs, nonnumeric input and overflow
  var value: BiggestInt = 7
  doAssert parseBiggestInt("+12_3", value) == 5
  doAssert value == 123
  doAssert parseBiggestInt("x", value) == 0
  doAssert value == 123
  value = 7
  doAssertRaises(ValueError):
    discard parseBiggestInt("9223372036854775808", value)
  doAssert value == 7
  var small = 0
  doAssert parseInt("-45", small) == 3
  doAssert small == -45
  doAssert parseInt("x", small) == 0
  doAssert small == -45

block: # parseBiggestUInt accepts its maximum and rejects the next value
  var value = 7.BiggestUInt
  doAssert parseBiggestUInt("18446744073709551615", value) == 20
  doAssert value == BiggestUInt.high
  value = 7
  doAssertRaises(ValueError):
    discard parseBiggestUInt("18446744073709551616", value)
  doAssert value == 7

block: # parseSaturatedNatural: a sign, nonnumeric input and a large value
  var value = 77
  doAssert parseSaturatedNatural("+1_234", value) == 6
  doAssert value == 1234
  doAssert parseSaturatedNatural("x", value) == 0
  doAssert value == 1234
  when sizeof(int) == 8:
    doAssert parseSaturatedNatural("8500000000000000000", value) == 19
    doAssert value == 8500000000000000000

block: # parseSize: zero and binary units
  var size = -1'i64
  doAssert parseSize("0k", size) == 2
  doAssert size == 0
  doAssert parseSize("2 kib", size) == 5
  doAssert size == 2048
  doAssert parseSize("2k", size, alwaysBin = true) == 2
  doAssert size == 2048

block: # interpolatedFragments: nested expressions, an empty input and malformed forms
  doAssert toSeq(interpolatedFragments("text${a{b}c}$$$name_2")) ==
    @[(ikStr, "text"), (ikExpr, "a{b}c"), (ikDollar, "$"), (ikVar, "name_2")]
  doAssert toSeq(interpolatedFragments("")) == @[]
  doAssertRaises(ValueError):
    discard toSeq(interpolatedFragments("$9"))
  doAssertRaises(ValueError):
    discard toSeq(interpolatedFragments("${missing"))

block: # parseFloat: start offset and parsed length
  var value = 0.0
  doAssert parseFloat("32.57", value) == 5
  doAssert value == 32.57
  doAssert parseFloat("prefix45.5", value, 6) == 4
  doAssert value == 45.5

block:  # With this included, static: test() crashes the compiler (from a
        # VM problem with parseSize calling parseFloat).
  var sz: int64
  template checkParseSize(s, expectLen, expectVal) =
    if (let got = parseSize(s, sz); got != expectLen):
      raise newException(IOError, "got len " & $got & " != " & $expectLen)
    if sz != expectVal:
      raise newException(IOError, "got sz " & $sz & " != " & $expectVal)
  #              STRING    LEN SZ
  # Good, complete parses
  checkParseSize "1  b"   , 4, 1
  checkParseSize "1  B"   , 4, 1
  checkParseSize "1k"     , 2, 1000
  checkParseSize "1 kib"  , 5, 1024
  checkParseSize "1 ki"   , 4, 1024
  checkParseSize "1mi"    , 3, 1048576
  checkParseSize "1 mi"   , 4, 1048576
  checkParseSize "1 mib"  , 5, 1048576
  checkParseSize "1 Mib"  , 5, 1048576
  checkParseSize "1 MiB"  , 5, 1048576
  checkParseSize "1.23GiB", 7, 1320702444 # 1320702443.52 rounded
  checkParseSize "0.001k" , 6, 1
  checkParseSize "0.0004k", 7, 0
  checkParseSize "0.0006k", 7, 1
  # Incomplete parses
  checkParseSize "1  "    , 1, 1          # Trailing white IGNORED
  checkParseSize "1  B "  , 4, 1          # Trailing white IGNORED
  checkParseSize "1  B/s" , 4, 1          # Trailing junk IGNORED
  checkParseSize "1 kX"   , 3, 1000
  checkParseSize "1 kiX"  , 4, 1024
  checkParseSize "1j"     , 1, 1          # Unknown prefix IGNORED
  checkParseSize "1 jib"  , 2, 1          # Unknown prefix post space
  checkParseSize "1  ji"  , 3, 1
  # Bad parses; `sz` should stay last good|incomplete value
  checkParseSize "-1b"    , 0, 1          # Negative numbers
  checkParseSize "abc"    , 0, 1          # Non-numeric
  checkParseSize " 12"    , 0, 1          # Leading white
  # Value Edge cases
  checkParseSize "9223372036854775807", 19, int64.high

block: # bug #23936
  func parsePyFloat(
      a: openArray[char],  # here must be openArray instead of string to reproduce this bug
      res: var BiggestFloat): int =
    result = parseFloat(a, res)

  static:
    var f = 0.0
    doAssert "1.0".parsePyFloat(f) == 3
    doAssert f == 1.0

block: # huge exponents must not overflow the exponent accumulator
  proc check(s: string, expected: BiggestFloat) =
    var f = 1234.0
    doAssert parseBiggestFloat(s, f) == s.len, s
    doAssert f == expected, s & " -> " & $f

  proc testHugeExponents() =
    check "1e18446744073709551617", Inf    # 2^64 + 1
    check "-1e18446744073709551617", -Inf
    check "1e-18446744073709551617", 0.0
    check "5e18446744073709551616", Inf    # 2^64
    check "1e9223372036854775808", Inf     # 2^63
    check "1e-9223372036854775808", 0.0
    check "1e4294967297", Inf              # 2^32 + 1
    check "1e99999999999999999999999", Inf
    check "0e99999999999999999999999", 0.0
    check "1e0000000000000000000000002", 100.0

  testHugeExponents()
  static: testHugeExponents()

block: # an exponent sign at the very end must not read past the input
  proc testTruncatedExponent() =
    for src in ["1e+5", "1e-5", "1E+5"]:
      var f = 0.0
      doAssert parseBiggestFloat(src.toOpenArray(0, 2), f) == 0, src
      doAssert parseBiggestFloat(src[0..2], f) == 0, src
      doAssert parseBiggestFloat(src, f) == 4, src

  testTruncatedExponent()
  static: testTruncatedExponent()

block: # digits that do not fit the slow path's buffer must not change the value
  proc check(s: string, expected: BiggestFloat) =
    var f = 1234.0
    doAssert parseBiggestFloat(s, f) == s.len, s
    doAssert f == expected, s & " -> " & $f

  proc zeros(n: int): string =
    result = newString(n)
    for c in result.mitems: c = '0'

  proc testLongMantissa() =
    check "1." & zeros(494), 1.0
    check "1." & zeros(495), 1.0
    check "-1." & zeros(600), -1.0
    check "1." & zeros(1000), 1.0
    check "1" & zeros(600) & "e-500", 1e100
    check "1" & zeros(600) & "e-900", 1e-300
    check "0." & zeros(600) & "1e400", 1e-201 # leading zeros are free
    check zeros(600) & "7", 7.0
    check "1" & zeros(350), Inf
    check "1" & zeros(900) & "e-1000", 1e-100
    check "18446744073709551616e1000", Inf # 2^64 wraps the integer to 0
    check "1." & zeros(600) & "e1", 10.0

  testLongMantissa()
  static: testLongMantissa()

block: # a decimal point without any digit is not a number
  proc testLoneDecimalPoint() =
    for src in [".", "-.", "+.", ".e5", "-.e5", "._", "._0", ".x"]:
      var f = 1234.0
      doAssert parseBiggestFloat(src, f) == 0, src
      doAssert f == 1234.0, src
    for (src, expected) in [(".0", 0.0), ("-.00", -0.0), ("0.", 0.0),
                            (".00e3", 0.0)]:
      var f = 1234.0
      doAssert parseBiggestFloat(src, f) == src.len, src
      doAssert f == expected, src

  testLoneDecimalPoint()
  static: testLoneDecimalPoint()
