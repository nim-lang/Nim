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

block noHooks:
  type Plain = object
    a: array[2, tuple[x: int, y: float]]

  static: doAssert supportsCopyMem(Plain)

block genericHook:
  # the instances of a generic can be older than its hook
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
