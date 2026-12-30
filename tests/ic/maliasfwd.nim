type
  Alias* = Res   # built while `Res` is still a forward type
  Res* = object
    s*: seq[int]
