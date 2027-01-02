discard """
  matrix: "--mm:orc; --mm:arc; --mm:refc"
  output: '''
b
ab
xyz
'''
"""

{.experimental: "views".}

# bug #27120: the string was prepared for a mutation although a loop variable
# over a constant is immutable

const s = ["ab"]

for k in s: discard k.toOpenArray(0, 0)

for k in s:
  let v = k.toOpenArray(1, 1)
  echo v[0]
  echo k

proc first(x: var string) =
  # a mutable string is still copied before the write
  var v = x.toOpenArray(0, 0)
  v[0] = 'x'

var m = "ayz"
first m
echo m
