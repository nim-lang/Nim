discard """
  targets: "c cpp js"
"""

type
  Step = enum first, middle, last
  Tag[N: static[Step]] = object

proc next[N: static[Step]](a: Tag[N], b: Tag[succ(N)]): Step = N
proc reverse[N: static[Step]](b: Tag[succ(N)], a: Tag[N]): Step = N
proc advance[N: static[Step]](a: Tag[N], b: Tag[succ(N, 2)]): Step = N

doAssert next(Tag[first](), Tag[middle]()) == first
doAssert next(Tag[middle](), Tag[last]()) == middle
doAssert reverse(Tag[middle](), Tag[first]()) == first
doAssert advance(Tag[first](), Tag[last]()) == first

static:
  doAssert not compiles(next(Tag[first](), Tag[last]()))
  doAssert not compiles(next(Tag[middle](), Tag[first]()))
  doAssert not compiles(next(Tag[last](), Tag[last]()))
  doAssert not compiles(reverse(Tag[last](), Tag[first]()))
  doAssert not compiles(reverse(Tag[first](), Tag[first]()))
  doAssert not compiles(advance(Tag[first](), Tag[middle]()))

proc choose[N: static[Step]](a: Tag[N], b: Tag[succ(N)]): string = "generic"
proc choose(a: Tag[first], b: Tag[middle]): string = "concrete"
doAssert choose(Tag[first](), Tag[middle]()) == "concrete"
