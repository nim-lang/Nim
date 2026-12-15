discard """
  output: '''@[1] @["a"] @["local"]
3 d
done'''
"""

# IC: a routine whose check fails inside `compiles` is not emitted, though it
# is serialized as the owner of a type declared or used in it.

import mcompileslocaltype

proc id[T](x: T) = discard
proc run(f: proc(x: int)) = f(1)

template reject(code) =
  doAssert(not compiles(code))

# a generic instance for a type local to the anonymous proc
discard compiles((proc() =
  type L = object
  id(L())
  1.nope()
))

static:
  doAssert not compiles((proc() =
    type L = int
    id(L(1))
    nope()
  ))

# the hooks lifted for a type local to the anonymous proc
reject((proc() =
  type L = object
    s: string
  proc f(x: L): L = x
  discard f(L())
  1.nope()
))

# a type instance of a type local to the anonymous proc
reject((proc() =
  type L = object
    s: string
  var x: seq[L]
  x.add L()
  1.nope()
))

# a generic of another module, with a local type of its own
reject((proc() =
  type L = object
    s: string
  discard mk(L())
  1.nope()
))

# a type local to a routine of the program keeps its hooks
proc local(): string =
  type Q = object
    s: seq[string]
  let q = Q(s: @["local"])
  $q.s

echo mk(1), " ", mk("a"), " ", local()

# a named proc, used in the probe
reject:
  proc p() =
    type L = object
    id(L())
    discard nope
  p()

# a `type mismatch`, which ends the probe at once
proc takesInt(x: int) = discard
reject((proc() =
  type L = object
  id(L())
  takesInt("x")
))

# a lambda with an `auto` parameter, checked again at its call site
reject(run(proc(x: auto) =
  var s: seq[(int32, char)]
  s.add (x.int32, 'a')
  x.nope()))

# the hooks of `seq[(int8, char, float32)]` are lifted in the probe, owned by
# the anonymous proc, and used again after it
discard compiles((proc() =
  var s: seq[(int8, char, float32)]
  s.add (1'i8, 'a', 1'f32)
  1.nope()
))
var t: seq[(int8, char, float32)]
t.add (2'i8, 'b', 2'f32)
var u = t
u.add (3'i8, 'c', 3'f32)
u.add (4'i8, 'd', 4'f32)
echo u.len, " ", u[^1][1]
echo "done"
