discard """
  matrix: "--mm:orc; --mm:refc"
  output: '''
0
3
3
'''
"""

# bug #18188: a case object field passed to an inline iterator was copied into
# a (here: 4 MB big) temporary on the stack
type
  A = array[4200000, byte]
  B = enum
    c,
    d
  E = object
    case f: B
    of c: g: A
    of d: h: A

var tmp = new E

iterator foo(j: A): int = yield j.len - 4200000

iterator bar(k: A): int =
  {.noSideEffect.}:
    try: yield int(k[4199999])
    except: discard

for x in foo(tmp[].g): echo x
tmp.g[4199999] = 3
for x in bar(tmp[].g): echo x

proc main =
  let t = new E
  t.g[4199999] = 3
  for x in bar(t[].g): echo x

main()
