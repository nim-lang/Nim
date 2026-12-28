discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

type
  Inner = object
    a: array[2, int]
  Outer = object
    inner: Inner

var state = Inner(a: [7, 13])
proc readFirst(): int {.noinline.} = state.a[0]
state.a = [9, readFirst()]
doAssert state.a == [9, 7]

var outer = Outer(inner: Inner(a: [7, 13]))
proc readNested(): int {.noinline.} = outer.inner.a[0]
outer.inner.a = [9, readNested() + 1]
doAssert outer.inner.a == [9, 8]

func twice(x: int): int {.noinline.} = x * 2
state.a = [9, twice(4) + 1]
doAssert state.a == [9, 9]
proc run() =
  var local = Inner(a: [7, 13])
  local.a = [9, readFirst() + 1]
  doAssert local.a == [9, 10]
run()
