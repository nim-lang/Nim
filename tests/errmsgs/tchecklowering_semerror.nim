discard """
  cmd: "nim check --hints:off $file"
  action: reject
  nimoutFull: true
  nimout: '''
tchecklowering_semerror.nim(26, 16) Error: type mismatch: got <string> but expected 'int'
'''
"""

type
  Foo = object
    x: int

proc `=destroy`(f: var Foo) = f.x = 0
proc `=copy`(a: var Foo; b: Foo) {.error.}
proc `=sink`(a: var Foo; b: Foo) = a.x = b.x

proc mk(x: int): Foo = Foo(x: x)
proc take2(a, b: sink Foo) = echo a.x, " ", b.x

# Given a sem error in one routine and a copy that `nim c` reports only while it
# lowers another, when the module is checked, then only the sem error is
# reported: `nim c` does not lower anything after a sem error either.
proc broken() =
  let t = mk(1)
  let x: int = "not an int"
  discard x

proc inProc() =
  let t = mk(1)
  let b = t
  take2(mk(2), t)

broken()
inProc()
