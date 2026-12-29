# bug #26920: a local symbol shadowing a `mixin` crashed the compiler

type RlpBuf = object

template len(_: type RlpBuf, v: auto): int = 3

block:
  template vvv(x: auto) =
    mixin len
    let len = RlpBuf.len(x)
    let s = newSeq[byte](len)
    doAssert s.len == 3

  var v: int
  vvv(v)

type Foo = object
proc len(f: Foo): int = 42

block:
  template t1(x: untyped): int =
    mixin len
    let a = len(x)
    var len = a + 1
    inc len
    len
  doAssert t1(Foo()) == 44

block:
  template t2(x: untyped): int =
    mixin len
    var r = 0
    block:
      let len = 5
      r = len
    r + len(x)
  doAssert t2(Foo()) == 47

block:
  proc g1[T](x: T): int =
    mixin len
    let len = RlpBuf.len(x)
    let s = newSeq[byte](len)
    s.len
  doAssert g1(1) == 3

block:
  proc g2[T](x: T): int =
    mixin len
    let a = len(x)
    var len = a + 1
    inc len
    len
  doAssert g2(Foo()) == 44

block:
  proc g3[T](x: T): int =
    mixin len
    var r = 0
    block:
      let len = 5
      r = len
    r + len(x)
  doAssert g3(Foo()) == 47
