discard """
  matrix: "--hints:off --mm:orc; --hints:off --mm:refc; --hints:off --mm:orc --exceptions:setjmp --backend:c"
  nimout: '''
tobservablestores.nim(34, 5) Warning: observable stores to 'big' [ObservableStores]
tobservablestores.nim(45, 7) Warning: observable stores to 'big' [ObservableStores]
'''
  nimoutFull: true
  output: "3 1 1"
"""

# bug #27194: the `try/finally` that is injected to destroy a local is not a
# reason to warn

{.push warning[ObservableStores]: on.}

type Big = object
  a: array[20, int]

proc mk(i: int): Big =
  if i > 1000: raise newException(ValueError, "too big")
  result = Big()
  result.a[0] = i

proc withDestructor(i: int): int =
  let big = mk(i)
  var s = $i
  s.add "x"
  result = big.a[0] + s.len

proc userTry(i: int): int =
  var big = Big()
  try:
    # `big` is used after the `try`, so this one is observable:
    big = mk(i)
  except ValueError:
    discard
  result = big.a[0]

proc userTryWithDestructor(i: int): int =
  var big = Big()
  try:
    for j in 0..0:
      var s = $i
      s.add "x"
      big = mk(i + s.len - 2)
  except ValueError:
    discard
  result = big.a[0]

echo withDestructor(1), " ", userTry(1), " ", userTryWithDestructor(1)

{.pop.}
