include "../tcmdline.nims"

var found = false
for i in 1..paramCount():
  if paramStr(i) == "-d:foo": found = true
doAssert found
