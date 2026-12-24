discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var a = [7, 13]
var trace = ""
proc first(): int {.noinline.} =
  trace.add 'a'
  9
proc readA(): int {.nimcall.} =
  trace.add 'b'
  a[0]
proc readOther(): int {.nimcall.} =
  trace.add 'c'
  19
var f: proc(): int {.nimcall.} = readA
a = [first(), f()]
doAssert a == [9, 7]
doAssert trace == "ab"
a = [7, 13]
trace = ""
f = readOther
a = [first(), f()]
doAssert a == [9, 19]
doAssert trace == "ac"
