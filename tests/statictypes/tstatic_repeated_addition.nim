discard """
  targets: "c cpp js"
"""
type Tag[N: static[int]] = object

proc twice[N: static[int]](a: Tag[N+N]): int = N
proc plain[N: static[int]](a: Tag[2*N]): int = N
proc match[N: static[int]](a: Tag[N+N], b: Tag[N]): int = N
proc cancel[N: static[int]](a: Tag[N-N]): int = N
proc mixed[N,M: static[int]](a: Tag[N+M]): int = N+M

doAssert twice(Tag[14]()) == plain(Tag[14]())
doAssert twice(Tag[-14]()) == -7
doAssert twice(Tag[0]()) == 0
doAssert match(Tag[14](), Tag[7]()) == 7
static:
  doAssert not compiles(twice(Tag[13]()))
  doAssert not compiles(match(Tag[14](), Tag[8]()))
  doAssert not compiles(cancel(Tag[0]()))
  doAssert not compiles(mixed(Tag[14]()))

type Twice[N: static[int]] = Tag[N+N]
proc fromAlias[N: static[int]](a: Twice[N]): int = N
proc fromArray[N: static[int]](a: array[N+N, int]): int = N
proc offset[N: static[int]](a: Tag[N+N+1]): int = N

doAssert fromAlias(Tag[14]()) == 7
doAssert fromArray(default(array[14,int])) == 7
doAssert offset(Tag[15]()) == 7
