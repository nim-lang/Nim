discard """
  cmd: "nim check --hints:off $file"
  action: "reject"
  errormsg: "illegal recursion in type 'G'"
"""

# bug #27066: `sizeof` computes the size of the instance, which finds the
# recursion but does not report it

type G[T] = object
  a: G[T]

proc f(x: G[int]) =
  var y = x
  discard y
  echo sizeof(G[int])
