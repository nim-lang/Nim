discard """
  output: '''
1 1
1 1
1 2
1 1
2 1
1 2
2 1
1 1
pointer
'''
"""

type
  R[n: static int] = array[n, int]
  M[n: static int, T] = array[n, T]

block: # issue #27081, issue #27082
  proc f[n](v: varargs[R[n]]) = echo n, " ", v.len
  f([[0]])
  f([0])
  f([0], [1])
  f(v = [[0]])
  f([1, 2])
  doAssert not compiles(f([0], [1, 2]))
  doAssert not compiles(f())

block:
  proc f[n: static int; T](v: varargs[M[n, T]]) = echo n, " ", v.len
  f(["a"], ["b"])
  f([["a", "b"]])

block:
  proc f[n](v: openArray[R[n]]) = echo n, " ", v.len
  f([[0]])

block: # a container that cannot be typed fails the match
  proc f[T](v: varargs[ptr T]) = echo "varargs"
  proc f(v: pointer) = echo "pointer"
  f(nil)
