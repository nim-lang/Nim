type
  Meters* = distinct float
  Track* = ref object of RootObj

# A method is generated with its module, before anything lifts the hooks of
# `seq[Meters]` with a sem context.
method values*(t: Track; d: seq[Meters]): seq[float] {.base.} =
  cast[seq[float]](d)
