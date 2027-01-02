type S* = object
  a*: int
var st* {.threadvar.}: S
proc bump*(): string =
  inc st.a
  "v0 " & $st.a
