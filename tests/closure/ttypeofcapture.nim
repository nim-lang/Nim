discard """
  matrix: "--mm:refc; --mm:orc"
  output: '''5'''
"""

# A `typeof` is not evaluated, so `g` does not capture `a`, which would be
# an error for an openArray. Only in a generic does lambda lifting get to see
# the `typeof`.

proc f[T](a: openArray[T]): int =
  proc g(): int = int(cast[typeof(a[0])](5))
  g()

echo f([1])
