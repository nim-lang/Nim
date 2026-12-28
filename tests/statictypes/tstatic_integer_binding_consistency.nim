discard """
  targets: "c cpp js"
"""

type Tag[N: static[int]] = object

proc next[N: static[int]](a: Tag[N], b: Tag[N + 1]): int = N
proc prev[N: static[int]](a: Tag[N + 1], b: Tag[N]): int = N

doAssert next(Tag[7](), Tag[8]()) == 7
doAssert prev(Tag[8](), Tag[7]()) == 7
doAssert next[7](Tag[7](), Tag[8]()) == 7

static:
  doAssert not compiles(next(Tag[7](), Tag[9]()))
  doAssert not compiles(prev(Tag[9](), Tag[7]()))
  doAssert not compiles(next[7](Tag[7](), Tag[9]()))

proc choose[N: static[int]](x: Tag[N], y: Tag[N + 1]): string = "one"
proc choose[N: static[int]](x: Tag[N], y: Tag[N + 2]): string = "two"

doAssert choose(Tag[7](), Tag[8]()) == "one"
doAssert choose(Tag[7](), Tag[9]()) == "two"
doAssert choose(Tag[4](), Tag[5]()) == "one"

# Forward evaluation of a known value must not depend on the representative
# chosen by the inverse equation when the operation is not injective.
proc half[N: static[int]](x: Tag[N], y: Tag[N div 2]): int = N
proc shift[N: static[int]](x: Tag[N], y: Tag[ashr(N, 1)]): int = N
proc nested[N: static[int]](x: Tag[N], y: Tag[(N + 2) div 3]): int = N
doAssert half(Tag[7](), Tag[3]()) == 7
doAssert half(Tag[-7](), Tag[-3]()) == -7
doAssert half(Tag[1](), Tag[0]()) == 1
doAssert shift(Tag[7](), Tag[3]()) == 7
doAssert shift(Tag[-7](), Tag[-4]()) == -7
doAssert nested(Tag[8](), Tag[3]()) == 8
doAssert nested[8](Tag[8](), Tag[3]()) == 8

when not defined(nimOldShiftRight):
  proc shiftDefault[N: static[int]](x: Tag[N], y: Tag[N shr 1]): int = N
  doAssert shiftDefault(Tag[7](), Tag[3]()) == 7
  doAssert shiftDefault(Tag[-7](), Tag[-4]()) == -7
