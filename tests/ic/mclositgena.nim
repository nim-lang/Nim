type R* = object
  x: int

proc get*(T: typedesc[R]): int =
  let r = R(x: 1)
  iterator it(): int {.closure.} =
    yield cast[typeof(r.x)](0)
  let i = it
  i()

proc mk*(): int = R.get()
