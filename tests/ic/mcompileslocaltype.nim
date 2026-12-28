proc mk*[T](x: T): string =
  type L = object
    s: seq[T]
  let l = L(s: @[x])
  result = $l.s
