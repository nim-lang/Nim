discard """
  targets: "c cpp"
  matrix: "--mm:orc; --mm:refc"
  output: '''
{"fn":"some","args":[]}
("div", "#post", ...)
("a", ...)
("a", ...)
[("a", ...)]
("b", ...)
'''
"""

# bug #21599, bug #17838
# `[]` and `@[]` whose element type nothing determines, inside a tuple that is
# passed to a generic parameter

import std/json

proc `%`*[T: tuple](o: T): JsonNode =
  result = newJObject()
  for k, v in o.fieldPairs: result[k] = %v

echo $(%((fn: "some", args: [])))

echo ("div", "#post", [])

proc f[T](x: T) = echo x

f(("a", []))
f(("a", @[]))
f([("a", [])])

let s = $("b", [])
echo s

# the VM accepted this before, keep it so
static:
  f(("c", @[]))
