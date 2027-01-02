discard """
  cmd: "nim check --hints:off $options $file"
  matrix: "--mm:refc; --mm:orc; --backend:js"
  action: reject
  nimoutFull: true
  nimout: '''
tchecklowering.nim(128, 5) Error: conversion from int literal(5) to range 0..2(int) is invalid
tchecklowering.nim(123, 9) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; routine: tchecklowering
tchecklowering.nim(124, 14) Error: '=dup' is not available for type <Foo>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; routine: tchecklowering
tchecklowering.nim(74, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(75, 16); routine: useAll
tchecklowering.nim(40, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(41, 16); routine: inProc
tchecklowering.nim(47, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(48, 16); routine: inGeneric
tchecklowering.nim(47, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(48, 16); routine: inGeneric
tchecklowering.nim(54, 13) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(55, 18); routine: inner
tchecklowering.nim(61, 13) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(62, 18); routine: :anonymous
tchecklowering.nim(68, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of 't'; another read is done here: tchecklowering.nim(69, 16); routine: inMethod
tchecklowering.nim(80, 11) Error: '=copy' is not available for type <Foo>; requires a copy because it's not the last read of ':envP.t'; routine: closureIter
tchecklowering.nim(81, 16) Error: '=dup' is not available for type <Foo>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of ':envP.t'; routine: closureIter
tchecklowering.nim(88, 10) Error: illegal capture 'x' because 'inner' has the calling convention: <inline>
'''
"""

# `nim check` lowers the routines of the module the way `nim c` does, so it
# reports what `transf` (lambda lifting) and `injectdestructors` report: every
# routine below but `unused` is used, so `nim c` reports each of these errors too.
type
  Foo = object
    x: int

proc `=destroy`(f: var Foo) = f.x = 0
proc `=copy`(a: var Foo; b: Foo) {.error.}
proc `=sink`(a: var Foo; b: Foo) = a.x = b.x

proc mk(x: int): Foo = Foo(x: x)
proc take2(a, b: sink Foo) = echo a.x, " ", b.x

# Given a copy of a value whose type has an erroring `=copy` in a plain proc.
proc inProc() =
  let t = mk(1)
  let b = t
  take2(mk(2), t)

# Given the same copy in a generic proc that is instantiated for two types, the
# one instance used twice is reported once, each instance once.
proc inGeneric[T](x: T) =
  let t = mk(1)
  let b = t
  take2(mk(2), t)

# Given the copy in a proc nested in a proc, in a lambda and in a method.
proc nested() =
  proc inner() =
    let t = mk(1)
    let b = t
    take2(mk(2), t)
  inner()

proc withLambda() =
  let f = proc () =
    let t = mk(1)
    let b = t
    take2(mk(2), t)
  f()

type Base = ref object of RootObj
method inMethod(b: Base) {.base.} =
  let t = mk(1)
  let b = t
  take2(mk(2), t)

# Given the copy in the body of an inline and of a closure iterator.
iterator inlineIter(): int =
  let t = mk(1)
  let b = t
  take2(mk(2), t)
  yield 1

iterator closureIter(): int {.closure.} =
  let t = mk(1)
  let b = t
  take2(mk(2), t)
  yield 1

# Given a nested proc that captures a local although it is `inline`.
proc captures() =
  var x = 0
  proc inner() {.inline.} =
    echo x
  inner()

# Given a routine that copies nothing that is not allowed, it is not reported.
proc fine() =
  let t = mk(1)
  let b = t
  take2(mk(2), b)

# Given a routine that nothing refers to, `nim c` does not generate it, so
# `nim check` does not lower it and reports nothing for it.
proc unused() =
  let t = mk(1)
  let b = t
  take2(mk(2), t)

proc useAll() =
  let keep = mk(0) # a routine that does not mention `Foo` is not always lowered with destructors
  discard keep.x
  fine()
  inProc()
  inGeneric(1)
  inGeneric("s")
  inGeneric(1)
  nested()
  withLambda()
  inMethod(Base())
  for i in inlineIter(): discard i
  for i in closureIter(): discard i
  captures()

useAll()

# Given the copy at the top level of the module.
let t = mk(1)
let b = t
take2(mk(2), t)

# Given a constant index outside the bounds of an array (the example of #9906).
var arr: array[3, int]
arr[5] = 1