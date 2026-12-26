discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var a = [7, 13]
func one(): int {.nimcall.} = 1
func two(): int {.nimcall.} = 2
var f: proc(): int {.nimcall, noSideEffect.} = one
var readers: array[2, proc(): int {.nimcall, noSideEffect.}] = [one, two]
a = [9, f()]
doAssert a == [9, 1]
f = two
a = [9, f()]
doAssert a == [9, 2]
a = [9, readers[0]()]
doAssert a == [9, 1]
