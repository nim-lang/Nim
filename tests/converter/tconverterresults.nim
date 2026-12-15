# Reuse a concrete result type across overloads, and bind a generic result
# independently at each call site.
type
  Box[T] = object
    value: T
  Name = distinct string
  Label = distinct string

converter unwrap(x: Name): string = string(x)
converter unwrap(x: Label): string = string(x)
converter unwrap[T](x: Box[T]): T = x.value

let
  name: string = Name("name")
  number: int = Box[int](value: 42)
  label: string = Label("label")
  flag: bool = Box[bool](value: true)

doAssert name == "name"
doAssert number == 42
doAssert label == "label"
doAssert flag
doAssert not compiles(block:
  let bad: int = Box[bool](value: true))
