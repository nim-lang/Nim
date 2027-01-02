type
  Foo* = object
    x*: int

proc `=destroy`*(f: var Foo) = f.x = 0
proc `=copy`*(a: var Foo; b: Foo) {.error.}
proc `=sink`*(a: var Foo; b: Foo) = a.x = b.x

proc mk*(x: int): Foo = Foo(x: x)
proc take2*(a, b: sink Foo) = echo a.x, " ", b.x

proc inProc*() =
  let t = mk(1)
  let b = t
  take2(mk(2), t)

proc inGeneric*[T](x: T) =
  let t = mk(1)
  let b = t
  take2(mk(2), t)
