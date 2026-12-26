discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var dest = [7, 13]
var other = [2, 4]
var scalar = 4
proc readOther(i: int): int {.noinline.} = other[0] + i
proc readScalar(i: int): int {.noinline.} = scalar + i
dest = [9, readOther(2)]
doAssert dest == [9, 4]
dest = [9, readScalar(2)]
doAssert dest == [9, 6]

proc readDest(): int {.noinline.} = dest[0]
dest = [7, 13]
dest = [9, readDest()]
doAssert dest == [9, 7]
proc indirect(): int {.noinline.} = readDest() + 2
dest = [7, 13]
dest = [9, indirect()]
doAssert dest == [9, 9]

type State = object
  a: array[2, int]
  b: int
var state = State(a: [7, 13], b: 4)
proc readState(): int {.noinline.} = state.a[0] + state.b
state.a = [9, readState()]
doAssert state.a == [9, 11]
