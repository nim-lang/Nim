type
  Res* = object
    p*: ptr int
  Holder* = object   # built before Res has hooks
    r*: Res

var duped* = 0

proc `=destroy`*(x: Res) =
  if x.p != nil: dealloc(x.p)

proc `=wasMoved`*(x: var Res) = x.p = nil

proc `=dup`*(s: Res): Res =
  inc duped
  if s.p != nil:
    result.p = cast[ptr int](alloc(sizeof(int)))
    result.p[] = s.p[]

proc `=copy`*(d: var Res; s: Res) =
  if d.p == s.p: return
  `=destroy`(d)
  `=wasMoved`(d)
  d = `=dup`(s)

proc newRes*(v: int): Res =
  result.p = cast[ptr int](alloc(sizeof(int)))
  result.p[] = v
