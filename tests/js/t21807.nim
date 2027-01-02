discard """
  action: run
  targets: "js"
"""

type Test = ref object
  value: int

var x: ref Test
new x
doAssert x != nil
doAssert x[] == nil

new x[]
doAssert x[] != nil
doAssert x[].value == 0

# the non-object case from the report keeps working
var y: ref ref int
new y
doAssert y != nil
doAssert y[] == nil
