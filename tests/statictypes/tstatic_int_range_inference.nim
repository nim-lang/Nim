discard """
  targets: "c cpp js"
"""
type
  Tag[N: static[int]] = object
  PositiveTag[N: static[Positive]] = object
  NaturalTag[N: static[Natural]] = object
  Small = range[2..10]
  SmallTag[N: static[Small]] = object
  Alias[N: static[int]] = Tag[N]

proc pos[N: static[Positive]](x: Tag[N]): int = int(N)
proc natural[N: static[Natural]](x: Tag[N]): int = int(N)
proc small[N: static[Small]](x: Tag[N]): int = int(N)
proc posTyped[N: static[Positive]](x: PositiveTag[N]): int = int(N)
proc natTyped[N: static[Natural]](x: NaturalTag[N]): int = int(N)
proc smallTyped[N: static[Small]](x: SmallTag[N]): int = int(N)
proc aliased[N: static[Positive]](x: Alias[N]): int = int(N)
proc same[N: static[Positive]](x,y: Tag[N]): int = int(N)
proc kind[N: static[Positive]](x: Tag[N]): string = $typeof(N)

doAssert pos(Tag[7]()) == 7
doAssert natural(Tag[0]()) == 0
doAssert small(Tag[2]()) == 2
doAssert small(Tag[10]()) == 10
doAssert posTyped(PositiveTag[7]()) == 7
doAssert natTyped(NaturalTag[0]()) == 0
doAssert smallTyped(SmallTag[7]()) == 7
doAssert aliased(Alias[7]()) == 7
doAssert same(Tag[7](), Tag[7]()) == 7
doAssert kind(Tag[7]()) == kind[7](Tag[7]())

static:
  doAssert not compiles(pos(Tag[0]()))
  doAssert not compiles(natural(Tag[-1]()))
  doAssert not compiles(small(Tag[1]()))
  doAssert not compiles(small(Tag[11]()))
  doAssert not compiles(same(Tag[7](),Tag[8]()))

proc choose[N: static[int]](x: Tag[N]): string = "int"
proc choose[N: static[Positive]](x: Tag[N]): string = "positive"
doAssert choose(Tag[7]()) == "int"
doAssert choose(Tag[0]()) == "int"

proc exact[N: static[Positive]](x: Tag[N]): string = "generic"
proc exact(x: Tag[7]): string = "exact"
doAssert exact(Tag[7]()) == "exact"
