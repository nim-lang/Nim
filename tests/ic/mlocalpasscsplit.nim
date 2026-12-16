{.localPassC: "-DFOO=42".}
let foo {.importc: "FOO", nodecl.}: cint
proc first*(): cint = 1
proc getFoo*(): cint = foo
# more readers of FOO: a proc's C file is picked by a hash of its name, which
# depends on the module's path, so one reader may stay in the first file
proc getFoo2*(): cint = foo + 2
proc getFoo3*(): cint = foo + 3
proc getFoo4*(): cint = foo + 4
