discard """
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# like thook_after_container, but the late hook is the one of a generic: its
# instances are older than the hook

import std/typetraits

var log: seq[string] = @[]

proc destroyed[T](x: T) =
  if x != default(T): {.cast(raises: []).}: log.add $x

block genericHook:
  type
    Gen[T] = object
      x: T
    HasGen = object
      g: Gen[int]
      s: seq[Gen[string]]

  proc `=destroy`[T](g: Gen[T]) =
    {.cast(raises: []).}: log.add "destroy " & $g.x

  static: doAssert not supportsCopyMem(HasGen)

  proc use =
    let h = HasGen(g: Gen[int](x: 1), s: @[Gen[string](x: "a")])
    log.add $h.g.x & $h.s.len

  log.setLen 0
  use()
  doAssert log == @["11", "destroy a", "destroy 1"], $log

block nestedGenerics:
  type
    Gen[T] = object
      x: T
    B[T] = object
      b: Gen[T]
    C[T] = object
      c: B[T]
    HasC = object
      c: C[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasC)

  proc copy =
    let a = HasC(c: C[int](c: B[int](b: Gen[int](x: 1))))
    var b = a
    doAssert (a.c.c.b.x, b.c.c.b.x) == (1, 101)

  log.setLen 0
  copy()
  doAssert log == @["101", "1"], $log

block middleGeneric:
  # the generic with the hook is in the middle
  type
    A[T] = object
      a: T
    Gen[T] = object
      x: A[T]
    C[T] = object
      c: Gen[T]
    HasC = object
      c: C[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x.a = b.x.a + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x.a

  static: doAssert not supportsCopyMem(HasC)

  proc copy =
    let a = HasC(c: C[int](c: Gen[int](x: A[int](a: 1))))
    var b = a
    doAssert (a.c.c.x.a, b.c.c.x.a) == (1, 101)

  log.setLen 0
  copy()
  doAssert log == @["101", "1"], $log

block sameGenericNested:
  type
    Gen[T] = object
      x: int
      t: T
    HasGen = object
      g: Gen[Gen[Gen[int]]]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) =
    a.x = b.x + 100
    a.t = b.t

  static: doAssert not supportsCopyMem(HasGen)

  proc copy =
    let a = HasGen(g: Gen[Gen[Gen[int]]](x: 1,
      t: Gen[Gen[int]](x: 2, t: Gen[int](x: 3))))
    var b = a
    doAssert ((a.g.x, a.g.t.x, a.g.t.t.x), (b.g.x, b.g.t.x, b.g.t.t.x)) == ((1, 2, 3), (101, 102, 103))
  copy()

block nestedSeqs:
  type
    Gen[T] = object
      x: T
    Nested = object
      s: seq[seq[Gen[int]]]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(Nested)

  proc copy =
    let a = Nested(s: @[@[Gen[int](x: 1)], @[Gen[int](x: 2)]])
    var b = a
    doAssert (a.s[1][0].x, b.s[1][0].x) == (2, 102)

  log.setLen 0
  copy()
  doAssert log == @["101", "102", "1", "2"], $log

block twoParams:
  type
    Gen[A, B] = object
      x: A
      y: B
    HasGen = object
      g: Gen[int, Gen[int, float]]

  proc `=copy`[A, B](a: var Gen[A, B]; b: Gen[A, B]) =
    a.x = b.x + 100
    a.y = b.y

  static: doAssert not supportsCopyMem(HasGen)

  proc copy =
    let a = HasGen(g: Gen[int, Gen[int, float]](x: 1, y: Gen[int, float](x: 2)))
    var b = a
    doAssert ((a.g.x, a.g.y.x), (b.g.x, b.g.y.x)) == ((1, 2), (101, 102))
  copy()

block staticParam:
  type
    Gen[N: static int] = object
      x: array[N, int]
    HasGen = object
      g2: Gen[2]
      g3: Gen[3]

  proc `=copy`[N](a: var Gen[N]; b: Gen[N]) =
    for i in 0..<N: a.x[i] = b.x[i] + 100 * N
  proc `=destroy`[N](g: Gen[N]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasGen)

  proc copy =
    let a = HasGen(g2: Gen[2](x: [1, 2]), g3: Gen[3](x: [3, 4, 5]))
    var b = a
    doAssert ((a.g2.x, a.g3.x), (b.g2.x, b.g3.x)) == (([1, 2], [3, 4, 5]), ([201, 202], [303, 304, 305]))

  log.setLen 0
  copy()
  doAssert log == @["[303, 304, 305]", "[201, 202]", "[3, 4, 5]", "[1, 2]"], $log

block nestedStaticParams:
  type
    Gen[N: static int; T] = object
      n: int
      x: array[N, T]
    Box[N: static int] = object
      g: Gen[N, Gen[2, int]]
    HasBox = object
      b: Box[1]

  proc `=copy`[N, T](a: var Gen[N, T]; b: Gen[N, T]) =
    a.n = b.n + 100 * N
    a.x = b.x

  static: doAssert not supportsCopyMem(HasBox)

  proc copy =
    let a = HasBox(b: Box[1](g: Gen[1, Gen[2, int]](n: 1, x: [Gen[2, int](n: 2)])))
    var b = a
    doAssert ((a.b.g.n, a.b.g.x[0].n), (b.b.g.n, b.b.g.x[0].n)) == ((1, 2), (101, 202))
  copy()

block distinctOfGeneric:
  type
    Gen[T] = object
      x: T
    Dist[T] = distinct Gen[T]
    HasDist = object
      d: Dist[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasDist)

  proc copy =
    let a = HasDist(d: Dist[int](Gen[int](x: 1)))
    var b = a
    doAssert (Gen[int](a.d).x, Gen[int](b.d).x) == (1, 101)

  log.setLen 0
  copy()
  doAssert log == @["101", "1"], $log

block genericDistinct:
  # the distinct type itself has the hook
  type
    Gen[T] = distinct int
    HasGen = object
      g: Gen[string]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = int(a) = int(b) + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed int(g)

  static: doAssert not supportsCopyMem(HasGen)

  proc copy =
    let a = HasGen(g: Gen[string](1))
    var b = a
    doAssert (int(a.g), int(b.g)) == (1, 101)

  log.setLen 0
  copy()
  doAssert log == @["101", "1"], $log

block aliases:
  type
    Gen[T] = object
      x: T
    Alias = Gen[int]
    AliasG[T] = Gen[T]
    AliasSeq[T] = seq[AliasG[T]]
    HasAlias = object
      a: Alias
      s: AliasSeq[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasAlias)

  proc copy =
    let a = HasAlias(a: Gen[int](x: 1), s: @[Gen[int](x: 2)])
    var b = a
    doAssert ((a.a.x, a.s[0].x), (b.a.x, b.s[0].x)) == ((1, 2), (101, 102))

  log.setLen 0
  copy()
  doAssert log == @["102", "101", "2", "1"], $log

block tuples:
  type
    Gen[T] = object
      x: T
    Tup[T] = tuple[g: Gen[T], n: int]
    HasTup = object
      a: Tup[int]
      b: (Gen[int], int)

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasTup)

  proc copy =
    let a = HasTup(a: (g: Gen[int](x: 1), n: 0), b: (Gen[int](x: 2), 0))
    var b = a
    doAssert ((a.a.g.x, a.b[0].x), (b.a.g.x, b.b[0].x)) == ((1, 2), (101, 102))

  log.setLen 0
  copy()
  doAssert log == @["102", "101", "2", "1"], $log

block variants:
  type
    Gen[T] = object
      x: T
    Variant[T] = object
      case k: bool
      of true: g: Gen[T]
      of false: i: int
    HasVariant = object
      v: Variant[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasVariant)

  proc copy =
    let a = HasVariant(v: Variant[int](k: true, g: Gen[int](x: 1)))
    var b = a
    doAssert (a.v.g.x, b.v.g.x) == (1, 101)

  log.setLen 0
  copy()
  doAssert log == @["101", "1"], $log

block inheritance:
  type
    Gen[T] = object of RootObj
      x: T
    Mid[T] = object of Gen[T]
    Derived = object of Mid[int]
      y: int

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(Derived)

  proc copy =
    let a = Derived(x: 1, y: 5)
    var b = a
    doAssert ((a.x, a.y), (b.x, b.y)) == ((1, 5), (101, 5))

  log.setLen 0
  copy()
  doAssert log == @["101", "1"], $log

block recursiveGeneric:
  type
    Gen[T] = object
      x: T
    Tree[T] = object
      kids: seq[Tree[T]]
      g: Gen[T]
    HasTree = object
      t: Tree[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  static: doAssert not supportsCopyMem(HasTree)

  proc copy =
    let a = HasTree(t: Tree[int](g: Gen[int](x: 1),
      kids: @[Tree[int](g: Gen[int](x: 2))]))
    var b = a
    doAssert ((a.t.g.x, a.t.kids[0].g.x), (b.t.g.x, b.t.kids[0].g.x)) == ((1, 2), (101, 102))

  log.setLen 0
  copy()
  doAssert log == @["101", "102", "1", "2"], $log

block newerContainer:
  # a container that is newer than the hook, but its instance of `Gen` is not
  type
    Gen[T] = object
      x: T
    First = object
      g: Gen[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  type
    After = object
      g: Gen[int]
      s: seq[First]

  static: doAssert not supportsCopyMem(After)

  proc copy =
    let a = After(g: Gen[int](x: 1), s: @[First(g: Gen[int](x: 2))])
    var b = a
    doAssert ((a.g.x, a.s[0].g.x), (b.g.x, b.s[0].g.x)) == ((1, 2), (101, 102))

  log.setLen 0
  copy()
  doAssert log == @["102", "101", "2", "1"], $log
