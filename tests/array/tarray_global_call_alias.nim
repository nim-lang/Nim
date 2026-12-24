discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var a = [7, 13]
proc readFirst(): int {.noinline.} = a[0]
proc score(delta: int): int {.noinline.} = readFirst() + delta
a = [9, readFirst()]
doAssert a == [9, 7]
a = [7, 13]
proc run() =
  a = [9, score(2)]
  doAssert a == [9, 9]
run()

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
b = [first(), second(), third()]
doAssert b == [9, 7, 13]
doAssert trace == "abc"

func twice(x: int): int {.noinline.} = x * 2
a = [9, twice(4)]
doAssert a == [9, 8]

proc pureByInference(x: int): int {.noinline.} = x + 1
a = [9, pureByInference(4)]
doAssert a == [9, 5]

proc unrelated(): int {.noinline.} = a[0]
b = [1, unrelated(), 3]
doAssert b == [1, 9, 3]
