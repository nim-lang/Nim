discard """
  targets: "c cpp js"
"""

type Tag[N: static[bool]] = object

proc opposite[N: static[bool]](a: Tag[N], b: Tag[not N]): bool = N
proc reverse[N: static[bool]](b: Tag[not N], a: Tag[N]): bool = N

doAssert opposite(Tag[true](), Tag[false]())
doAssert not opposite(Tag[false](), Tag[true]())
doAssert reverse[true](Tag[false](), Tag[true]())

static:
  doAssert not compiles(opposite(Tag[true](), Tag[true]()))
  doAssert not compiles(opposite(Tag[false](), Tag[false]()))

proc choose[N: static[bool]](a: Tag[N], b: Tag[not N]): string = "generic"
proc choose(a: Tag[true], b: Tag[false]): string = "concrete"
doAssert choose(Tag[true](), Tag[false]()) == "concrete"
