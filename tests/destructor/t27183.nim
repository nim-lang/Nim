discard """
  targets: "c cpp"
  matrix: "--mm:arc; --mm:orc; --mm:refc"
  errormsg: "cannot move a derived object into a base object by value"
"""

type
  Base {.inheritable.} = object
  Derived = object of Base

proc `=destroy`(value: var Derived) =
  debugEcho "derived"

proc receive(value: sink Base) =
  discard

receive(Derived())
