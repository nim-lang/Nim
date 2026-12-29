discard """
  description: '''IC refc: a capturing closure that is captured itself is stored in the env'''
  output: '''1
2
3'''
"""

# `--mm:refc` is in `trefcclosurecapture_temp.nim.cfg`. The store to the env went
# through a lifted `=sink` with an empty body, so the closure stayed nil.

proc anonymous(): int =
  let k = 1
  let cb = proc(): int = k
  proc g(): int = cb()
  g()

proc named(): int =
  let k = 2
  proc f(): int = k
  let cb = f
  proc g(): int = cb()
  g()

proc acrossYield(): int =
  let k = 3
  iterator it(): int {.closure.} =
    let cb = proc(): int = k
    yield 0
    yield cb()
  let i = it
  discard i()
  i()

echo anonymous()
echo named()
echo acrossYield()
