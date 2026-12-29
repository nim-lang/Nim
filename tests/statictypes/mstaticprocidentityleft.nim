import mstaticprocidentityshared

proc step(x: int): int = x + 1

let
  named* = Holder[(step,)]()
  anonymous* = Holder[(proc(x: int): int = x + 3,)]()
  generic* = Holder[(offset[5],)]()
  shared* = Holder[(sharedStep,)]()
