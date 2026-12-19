discard """
  matrix: "--mm:arc; --mm:orc; --mm:refc"
  output: '''
false
false
false
false
false
'''
"""

# bug #26886
type
  Base = object of RootObj
  Sub = object of Base
  Holder = object
    a: array[1, Base]

proc main =
  var a: array[1, Base]
  echo a[0] of Sub
  let b = default(array[1, Base])
  echo b[0] of Sub
  let c = default(tuple[b: Base])
  echo c.b of Sub
  var d: tuple[b: Base]
  echo d.b of Sub
  var h = Holder(a: default(array[1, Base]))
  echo h.a[0] of Sub

main()
