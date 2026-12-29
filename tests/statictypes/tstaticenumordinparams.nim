discard """
  targets: "c cpp js"
"""

type
  Step = enum first, middle, last
  Tag[N: static[Step]] = object
  Index[I: static[int]] = object

proc accept[N: static[Step]](a: Tag[N], b: Index[ord(N)]): int = ord(N)

doAssert accept[middle](Tag[middle](), Index[1]()) == 1
doAssert accept(Tag[middle](), Index[1]()) == 1

doAssert accept[first](Tag[first](), Index[0]()) == 0
doAssert accept[last](Tag[last](), Index[2]()) == 2
static:
  doAssert not compiles(accept[middle](Tag[middle](), Index[2]()))
  doAssert not compiles(block:
    proc invalid[S: static[string]](a: Index[ord(S)]) = discard
    invalid["x"](Index[1]())
  )

proc choose[N: static[Step]](a: Tag[N], b: Index[ord(N)]): string = "generic"
proc choose(a: Tag[middle], b: Index[1]): string = "concrete"
doAssert choose(Tag[middle](), Index[1]()) == "concrete"
