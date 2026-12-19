discard """
  matrix: "--mm:refc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject"
  output: '''
@[1]
@[1]
@[2]
1 7
2 7
3 9
1 7 1
2 7
7 1
42
'''
"""

# bug #26767: a call in a nested object constructor of a `ref` constructor
# used a stack temporary of the full (huge) field type.
# bug #26907: the type of a constructor that a template produced (`G[int]`)
# was mistaken for a call, so a huge field got a stack temporary.
# bug #26909: a call that may raise made every field value, including the
# copy of a huge array, go to a stack temporary; only the call needs one.
# bugs #26915, #26916, #26917: the alias analysis mistook a constructor's type
# (`G[int]`) or a field name for a read, a local whose address was taken for
# a part of what a parameter points to, and a `seq[byte]` for a buffer that
# can hold a `B`. Under ARC/ORC a parameter was not read after `=destroy`.
# `r[] = f(x)` with a fresh `r = new G` and `x: var byte` must not copy the
# call result through a stack temporary either.
# `--reportLargeStackObjects` turns any such temporary into a compile error.

type
  Big = object
    data: array[16 * 1024 * 1024, byte]
    s: seq[int]
  Inner = object
    big: Big
  Outer = object
    inner: Inner

proc f(x = 1): Big = result.s = @[x]

let r = (ref Outer)(inner: Inner(big: f()))
echo r.inner.big.s

proc main() =
  let x = (ref Outer)(inner: Inner(big: f()))
  echo x.inner.big.s
  try:
    let y = (ref Outer)(inner: Inner(big: f(2)))
    echo y.inner.big.s
  except ValueError:
    discard

main()

block: # bugs #26907, #26909
  type
    A = object
      data: array[16 * 1024 * 1024, byte]
    G[T] = object
      x: T
    B = object
      data: array[16 * 1024 * 1024, byte]
      g: G[int]
    C = object
      data: array[16 * 1024 * 1024, byte]
      x: int

  template mk(): G[int] = G[int](x: 1)

  proc f(a: A, b: var B) =
    b = B(data: a.data, g: mk())

  func g(x: int): int = x + 1

  proc f(a: A, c: var C, x: int) =
    c = C(data: a.data, x: g(x))

  func h(x: int): int =
    if x < 0: raise newException(ValueError, "negative")
    x + 1

  proc f2(a: A, c: var C, x: int) =
    c = C(data: a.data, x: h(x))

  let
    a = new A
    b = new B
    c = new C
  a.data[0] = 7
  f(a[], b[])
  echo b.g.x, " ", b.data[0]
  f(a[], c[], 1)
  echo c.x, " ", c.data[0]

  a.data[0] = 9
  f2(a[], c[], 2)
  echo c.x, " ", c.data[0]

block: # bugs #26915, #26916, #26917
  type
    A = object
      data: array[16 * 1024 * 1024, byte]
    G[T] = object
      x: T
    H = object
      s: seq[byte]
    L = object
      x, y: int
    B = object
      data: array[16 * 1024 * 1024, byte]
      g: G[int]
      h: H
      l: L
      s: seq[byte]

  func touch(l: var L) = l.y = 2

  proc f1(a: A, b: var B) =
    b = B(data: a.data, g: G[int](x: 1), h: H(s: @[1'u8]))

  proc f2(a: A, b: var B) =
    var l = L(x: 1)
    l.touch()
    b = B(data: a.data, l: l)

  proc f3(a: A, b: var B) =
    var s = @[1'u8]
    b = B(data: a.data, s: s)

  let
    a = new A
    b = new B
  a.data[0] = 7
  f1(a[], b[])
  echo b.g.x, " ", b.data[0], " ", b.h.s[0]
  f2(a[], b[])
  echo b.l.y, " ", b.data[0]
  f3(a[], b[])
  echo b.data[0], " ", b.s[0]

block: # a call result assigned to a fresh `ref` needs no stack temporary,
       # even when the call reads a `var` parameter
  type G = array[1 shl 24, byte]
  func f(x: byte): G = result[0] = x + 1
  proc c(x: var byte) =
    let r = new G
    r[] = f(x)
    echo r[0]
  var b: byte = 41
  c(b)
