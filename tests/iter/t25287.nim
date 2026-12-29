discard """
  matrix: "--mm:orc; --mm:refc"
  ccodecheck: "\\i !@('tyArray' [a-zA-Z0-9_]* \\s+ 'colontmp')"
  output: '''
5
5
'''
"""

# bug #25287: a field of a heap object passed to an inline iterator was copied
# into a temporary on the stack because the pointer to it is a call
type
  K = object
    case h: bool
    of false, true: v: array[131072, int]
  L = object
    case h: bool
    of false, true: r: int
    v: array[131072, int]

proc newK(): ref K =
  result = new K
  result.v[131071] = 5

proc newL(): ref L =
  result = new L
  result.v[131071] = 5

iterator u(x: array[131072, int]): int = yield x[131071]

for x in u(newK()[].v): echo x
for x in u(newL()[].v): echo x
