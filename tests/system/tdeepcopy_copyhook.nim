discard """
  matrix: "--mm:refc; --mm:arc --deepcopy:on; --mm:orc --deepcopy:on"
  output: "ok"
"""

type
  A = object
    p: ptr int

proc `=destroy`(x: A) =
  if x.p != nil:
    dealloc(x.p)

proc `=copy`(d: var A, s: A) =
  if d.p != s.p:
    `=destroy`(d)
    d.p = nil
    if s.p != nil:
      d.p = create(int)
      d.p[] = s.p[]

proc newA(value: int): A =
  result.p = create(int)
  result.p[] = value

type
  Container = object
    inner: A

  Base = object of RootObj
    p: ptr int

proc `=destroy`(x: Base) =
  if x.p != nil:
    dealloc(x.p)

proc `=copy`(d: var Base, s: Base) =
  if d.p != s.p:
    `=destroy`(d)
    d.p = nil
    if s.p != nil:
      d.p = create(int)
      d.p[] = s.p[]

proc main() =
  block:
    var a = newA(13)
    var b: A
    deepCopy(b, a)
    doAssert a.p != b.p
    doAssert b.p[] == 13

    let c = deepCopy(a)
    doAssert a.p != c.p
    doAssert c.p[] == 13

  block:
    var x: Container
    x.inner.p = create(int)
    x.inner.p[] = 21
    var y: Container
    deepCopy(y, x)
    doAssert x.inner.p != y.inner.p
    doAssert y.inner.p[] == 21

  block:
    var x = new A
    x.p = create(int)
    x.p[] = 31
    var y: ref A
    deepCopy(y, x)
    doAssert y != nil
    doAssert x != y
    doAssert x.p != y.p
    doAssert y.p[] == 31

  block:
    var x = new Base
    x.p = create(int)
    x.p[] = 41
    var y: ref Base
    deepCopy(y, x)
    doAssert y != nil
    doAssert x != y
    doAssert x.p != y.p
    doAssert y.p[] == 41
    let asRoot: ref RootObj = y
    doAssert asRoot of Base

main()
echo "ok"
