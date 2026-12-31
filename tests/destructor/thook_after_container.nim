discard """
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# a hook declared after the types that contain its type applies to them too
# (#26814)

import std/typetraits

var log: seq[string] = @[]

block setLen:
  type
    Handle = object
      id: int
    Holder = object
      handle: Handle

  proc `=destroy`(x: Handle) =
    if x.id != 0: {.cast(raises: []).}: log.add "destroy " & $x.id

  static: doAssert not supportsCopyMem(Holder)

  proc shrink =
    var s = @[Holder(handle: Handle(id: 1)), Holder(handle: Handle(id: 2))]
    s.setLen(1)
    log.add "after setLen"

  when defined(gcDestructors):
    # `setLen` does not destroy the elements it removes for --mm:refc
    log.setLen 0
    shrink()
    doAssert log == @["destroy 2", "after setLen", "destroy 1"], $log

block nestedObject:
  type
    Outer = object
      inner: Inner
    Inner = object
      c: Copied
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Outer)

  proc copy =
    let a = Outer(inner: Inner(c: Copied(x: 1)))
    var b = a
    b.inner.c.x += 1
    doAssert (a.inner.c.x, b.inner.c.x) == (1, 102)
  copy()

block tuples:
  type
    Pair = tuple[c: Copied]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Pair)

  proc copy =
    let a: Pair = (c: Copied(x: 1))
    var b = a
    b.c.x += 1
    doAssert (a.c.x, b.c.x) == (1, 102)
  copy()

block arrays:
  type
    Arr = array[2, Copied]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Arr)

  proc copy =
    let a: Arr = [Copied(x: 1), Copied(x: 2)]
    var b = a
    b[1].x += 1
    doAssert (a[1].x, b[1].x) == (2, 103)
  copy()

block seqs:
  type
    InSeq = object
      s: seq[Copied]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(InSeq)

  proc copy =
    let a = InSeq(s: @[Copied(x: 1)])
    var b = a
    b.s[0].x += 1
    doAssert (a.s[0].x, b.s[0].x) == (1, 102)
  copy()

block variants:
  type
    Variant = object
      case k: bool
      of true: c: Copied
      of false: i: int
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Variant)

  proc copy =
    let a = Variant(k: true, c: Copied(x: 1))
    var b = a
    b.c.x += 1
    doAssert (a.c.x, b.c.x) == (1, 102)
  copy()

block genericContainer:
  type
    Box[T] = object
      t: T
    InBox = object
      b: Box[Copied]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(InBox)

  proc copy =
    let a = InBox(b: Box[Copied](t: Copied(x: 1)))
    var b = a
    b.b.t.x += 1
    doAssert (a.b.t.x, b.b.t.x) == (1, 102)
  copy()

block inheritance:
  type
    Base = object of RootObj
      x: int
    Derived = object of Base
      y: int

  proc `=copy`(a: var Base; b: Base) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Derived)

  proc copy =
    let a = Derived(x: 1, y: 5)
    var b = a
    b.y += 1
    doAssert (a.x, b.x, b.y) == (1, 101, 6)
  copy()

block nestedSeqs:
  type
    Nested = object
      s: seq[seq[Copied]]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Nested)

  proc copy =
    let a = Nested(s: @[@[Copied(x: 1)], @[Copied(x: 2), Copied(x: 3)]])
    var b = a
    doAssert (a.s[1][1].x, b.s[1][1].x) == (3, 103)
  copy()

block nestedArrays:
  type
    Nested = array[2, array[2, Copied]]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Nested)

  proc copy =
    let a: Nested = [[Copied(x: 1), Copied(x: 2)], [Copied(x: 3), Copied(x: 4)]]
    var b = a
    doAssert (a[1][1].x, b[1][1].x) == (4, 104)
  copy()

block mixedContainers:
  type
    Inner = object
      a: array[2, tuple[n: int, s: seq[Copied]]]
    Mixed = object
      s: seq[tuple[i: Inner]]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(Mixed)

  proc copy =
    let a = Mixed(s: @[(i: Inner(a: [(n: 0, s: @[]), (n: 1, s: @[Copied(x: 1)])]))])
    var b = a
    doAssert (a.s[0].i.a[1].s[0].x, b.s[0].i.a[1].s[0].x) == (1, 101)
  copy()

block distincts:
  type
    Dist = distinct Copied
    DistOfDist = distinct Dist
    HasDist = object
      s: seq[DistOfDist]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(HasDist)

  proc copy =
    let a = HasDist(s: @[DistOfDist(Dist(Copied(x: 1)))])
    var b = a
    doAssert (Copied(Dist(a.s[0])).x, Copied(Dist(b.s[0])).x) == (1, 101)
  copy()

block distinctSeq:
  type
    Dist = distinct seq[Copied]
    HasDist = object
      d: Dist
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(HasDist)

  proc copy =
    let a = HasDist(d: Dist(@[Copied(x: 1)]))
    var b = a
    doAssert ((seq[Copied])(a.d)[0].x, (seq[Copied])(b.d)[0].x) == (1, 101)
  copy()

block distinctHook:
  # the distinct type itself has the hook
  type
    HasDist = object
      s: seq[Dist]
    Dist = distinct int

  proc `=copy`(a: var Dist; b: Dist) = int(a) = int(b) + 100

  static: doAssert not supportsCopyMem(HasDist)

  proc copy =
    let a = HasDist(s: @[Dist(1)])
    var b = a
    doAssert (int(a.s[0]), int(b.s[0])) == (1, 101)
  copy()

block nestedGenericContainers:
  type
    A[T] = object
      a: T
    B[T] = object
      b: A[T]
    C[T] = object
      c: B[T]
    HasC = object
      c: C[Copied]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(HasC)

  proc copy =
    let a = HasC(c: C[Copied](c: B[Copied](b: A[Copied](a: Copied(x: 1)))))
    var b = a
    doAssert (a.c.c.b.a.x, b.c.c.b.a.x) == (1, 101)
  copy()

block genericOfContainers:
  type
    Box[T] = object
      t: T
    HasBox = object
      b: Box[seq[Box[array[2, Copied]]]]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(HasBox)

  proc copy =
    let a = HasBox(b: Box[seq[Box[array[2, Copied]]]](
      t: @[Box[array[2, Copied]](t: [Copied(x: 1), Copied(x: 2)])]))
    var b = a
    doAssert (a.b.t[0].t[1].x, b.b.t[0].t[1].x) == (2, 102)
  copy()

block staticParam:
  type
    Fixed[N: static int; T] = object
      a: array[N, T]
    HasFixed = object
      f: Fixed[2, Copied]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static: doAssert not supportsCopyMem(HasFixed)

  proc copy =
    let a = HasFixed(f: Fixed[2, Copied](a: [Copied(x: 1), Copied(x: 2)]))
    var b = a
    doAssert (a.f.a[1].x, b.f.a[1].x) == (2, 102)
  copy()

block staticWhen:
  # only one of the instances contains the type
  type
    Maybe[B: static bool] = object
      when B:
        c: Copied
      else:
        i: int
    With = object
      m: Maybe[true]
    Without = object
      m: Maybe[false]
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100

  static:
    doAssert not supportsCopyMem(With)
    doAssert supportsCopyMem(Without)

  proc copy =
    let a = With(m: Maybe[true](c: Copied(x: 1)))
    var b = a
    doAssert (a.m.c.x, b.m.c.x) == (1, 101)
  copy()

block noHooks:
  type Plain = object
    a: array[2, tuple[x: int, y: float]]

  static: doAssert supportsCopyMem(Plain)

block recursiveType:
  # a type that contains itself via a seq
  var alive = 0
  type
    Counted = object
      x: int
    DNode = distinct Node
    Node = object
      kids: seq[Node]
      pairs: seq[(int, Node)]
      dists: seq[DNode]
      c: Counted

  proc `=destroy`(c: Counted) =
    if c.x != 0: dec alive
  proc `=copy`(a: var Counted; b: Counted) =
    `=destroy`(a)
    a.x = b.x
    if b.x != 0: inc alive

  proc newNode(kids: sink seq[Node] = @[]): Node =
    inc alive
    Node(c: Counted(x: 1), kids: kids)

  proc use =
    var a = newNode(@[newNode(), newNode(@[newNode()])])
    a.pairs.add (1, newNode())
    a.dists.add DNode(newNode())
    var b = a
    doAssert b.kids[1].kids[0].c.x == 1
    doAssert alive >= 6
  use()
  doAssert alive == 0, $alive
