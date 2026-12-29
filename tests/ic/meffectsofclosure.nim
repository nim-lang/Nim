type MyTag* = object of RootEffect

proc tagged(x: int) {.tags: [MyTag].} = discard

proc apply(op: proc (x: int) {.closure.}) {.effectsOf: op.} = op(1)

proc foo*() =
  let k = 3
  apply do (x: int):
    tagged(x + k)

proc raising(x: int) =
  if x > 5: raise newException(ValueError, "too big")

proc bar*(k: int) =
  apply do (x: int):
    raising(x + k)
