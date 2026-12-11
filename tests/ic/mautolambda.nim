proc apply(f: proc (x: int): int): int = f(20)

proc mapSeq[T, U](s: seq[T]; f: proc (x: T): U): seq[U] =
  result = newSeq[U](s.len)
  for i in 0 ..< s.len: result[i] = f(s[i])

# An `auto` param lambda is resolved at its call site (`semInferredLambda`).
proc viaAuto*(): int =
  apply(proc (x: auto): auto = x * 2)

proc viaAutoDo*(k: int): int =
  apply do (x: auto) -> auto:
    x + k

# The same inside a generic that the importing module instantiates.
proc viaGeneric*[T](s: seq[T]): seq[T] =
  mapSeq(s, proc (x: auto): auto = x + 1)
