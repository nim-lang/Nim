discard """
  matrix: "--mm:refc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject"
  output: '''
1 7 1
2 7
7 1
'''
"""

# bugs #26915, #26916, #26917: the alias analysis mistook a constructor's type
# (`G[int]`) or a field name for a read, a local whose address was taken for
# a part of what a parameter points to, and a `seq[byte]` for a buffer that
# can hold a `B`. `--reportLargeStackObjects` turns any such temporary into a
# compile error. Only refc: under ARC/ORC `B` has hooks and its field values
# are evaluated into temporaries before `=destroy(b)` (#26870 was reverted).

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
