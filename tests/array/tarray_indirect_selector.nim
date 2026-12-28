discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

type Getter = proc(): int {.nimcall, noSideEffect.}
var a = [7, 13]
var trace = ""
func one(): int {.nimcall.} = 1
func two(): int {.nimcall.} = 2
var readers: array[2, Getter] = [one, two]
proc select(): int {.noinline.} =
  trace.add 's'
  if a[0] == 7: 0 else: 1
a = [9, readers[select()]()]
doAssert a == [9, 1]
doAssert trace == "s"
