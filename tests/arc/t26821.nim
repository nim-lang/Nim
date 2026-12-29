discard """
  matrix: "--mm:orc; --mm:arc"
  output: "ok"
"""

# bug #26821: the value of a generic proc with an early return was copied
# into `result` instead of moved when its return type had been used before.

type Box[T] = object
  x: T

proc g(): Box[seq[int]] = discard  # the type exists before `f` is instantiated

var inner: pointer

proc f[T](v: T, early: bool): Box[seq[T]] =
  if early: return Box[seq[T]]()
  let s = @[v, v]
  inner = s[0].addr
  Box[seq[T]](x: s)

let r = f(1, false)
doAssert r.x[0].addr == inner, "result was deep-copied instead of moved"
doAssert f(1, true).x.len == 0
echo "ok"
