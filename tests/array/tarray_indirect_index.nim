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
var readers: array[2, proc(): int {.nimcall.}] = [readA, readOther]
var choice = 0
a = [first(), readers[choice]()]
doAssert a == [9, 7]
doAssert trace == "ab"
a = [7, 13]
trace = ""
choice = 1
a = [first(), readers[choice]()]
doAssert a == [9, 19]
doAssert trace == "ac"
