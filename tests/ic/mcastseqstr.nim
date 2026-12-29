type Meters* = distinct float

proc values*(d: seq[Meters]): seq[float] =
  cast[seq[float]](d)
