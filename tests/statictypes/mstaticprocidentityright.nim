import mstaticprocidentityshared

proc step(x: int): int = x + 2

let
  named* = Holder[(step,)]()
  anonymous* = Holder[(proc(x: int): int = x + 4,)]()
  generic* = Holder[(offset[6],)]()
  shared* = Holder[(sharedStep,)]()
