discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var a = [7, 13]
proc readFirst(): int {.noinline.} = a[0]
func plusOne(x: int): int {.noinline.} = x + 1
a = [9, readFirst() + 1]
doAssert a == [9, 8]
a = [7, 13]
a = [9, plusOne(readFirst())]
doAssert a == [9, 8]

var b = [7, 13, 17]
var trace = ""
proc first(): int {.noinline.} =
  trace.add 'a'
  9
proc second(): int {.noinline.} =
  trace.add 'b'
  b[0]
proc third(): int {.noinline.} =
  trace.add 'c'
  b[1]
b = [first(), second() + 1, third() + 2]
doAssert b == [9, 8, 15]
doAssert trace == "abc"
