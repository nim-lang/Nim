discard """
  matrix: "--mm:refc; --mm:orc; --mm:arc"
  output: "ok"
"""

# bug #26712: in-place construction must not expose partial writes of the
# destination or let a constructor value read the half written destination.

type
  H = object
    a, b: int
  S = object
    s: string
    t: seq[int]
proc m(): int = raise new IOError
proc ms(): string = raise new IOError

proc main() =
  # local in try
  var o = H(b: 1)
  try:
    o = H(a: 5, b: m())
  except IOError: discard
  doAssert o == H(b: 1), $o
  var a = [1, 2]
  try:
    a = [7, m()]
  except IOError: discard
  doAssert a == [1, 2], $a
  var t = (1, 2)
  try:
    t = (7, m())
  except IOError: discard
  doAssert t == (1, 2), $t
  t = (t[1], t[0])
  doAssert t == (2, 1)
  # managed fields
  var s = S(s: "x", t: @[1])
  try:
    s = S(t: @[9], s: ms())
  except IOError: discard
  doAssert s.s == "x" and s.t == @[1], $s
  var q = @[1, 2]
  try:
    q = @[7, m()]
  except IOError: discard
  doAssert q == @[1, 2], $q
  var sa = ["a", "b"]
  sa = [sa[1], sa[0]]
  doAssert sa == ["b", "a"]
  try:
    sa = ["z", ms()]
  except IOError: discard
  doAssert sa == ["b", "a"], $sa

var gs = S(s: "x", t: @[1])
proc rd(): string = gs.s & "!"
gs = S(t: @[2], s: rd())
doAssert gs.s == "x!", $gs
var gt = (1, 2)
proc rt(): int = gt[0]
gt = (5, rt())
doAssert gt == (5, 1), $gt
var ga = [1, 2]
proc ra(): int = ga[0]
ga = [5, ra()]
doAssert ga == [5, 1], $ga
main()
static:
  main()

block: # the original report
  type H = object
    a, b: int
  var o = H(b: 1)
  proc g(): int = o.b
  o = H(b: g())
  doAssert o == H(b: 1)
  o = H()
  try:
    o = H(a: 1, b: m())
  except IOError:
    discard
  doAssert o == H()
  var a = [1, 2]
  a = [a[1], a[0]]
  doAssert a == [2, 1]
  a = [0, 0]
  try:
    a = [1, m()]
  except IOError:
    discard
  doAssert a == [0, 0]

block: # bug #26909: only the values that can call or raise are evaluated
       # before the destination; a plain read that is then evaluated after
       # them must still see the value from before a call that writes
  type Obj = object
    x, y, z: int
  var counter = 1
  proc bump(): int =
    inc counter
    counter
  proc mutate(o: var Obj): int =
    o.x = 100
    2
  proc test() =
    var o = Obj(x: 1)
    var dest: Obj
    dest = Obj(x: o.x, y: mutate(o), z: 1)
    doAssert dest == Obj(x: 1, y: 2, z: 1), $dest
    var c = Obj()
    c = Obj(x: counter + 1, y: bump() + 1)
    doAssert c == Obj(x: 2, y: 3), $c
    try:
      c = Obj(x: 5, y: (if c.x > 0: raise newException(ValueError, "x") else: 1))
    except ValueError:
      discard
    doAssert c == Obj(x: 2, y: 3), $c
  test()

block: # bugs #26916, #26917: what still aliases
  type
    O = object
      x: int
      s: seq[O]
    L = object
      x, y: int
  proc test() =
    # the destination is inside the buffer of the seq that is read
    var s = @[O(x: 1)]
    let p = addr s[0]
    p[] = O(x: 2, s: s)
    doAssert s[0].x == 2 and s[0].s.len == 1 and s[0].s[0].x == 1
    # a pointer to a local whose address was taken
    var l = L(x: 1, y: 2)
    let q = addr l
    q[] = L(x: l.y, y: l.x)
    doAssert l == L(x: 2, y: 1), $l
  test()

echo "ok"
