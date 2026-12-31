type
  Fut*[T] = ref object
    v*: int

template mk*(): untyped = Fut[int]

type
  Alias* = mk()
