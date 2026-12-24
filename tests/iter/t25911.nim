discard """
  targets: "c cpp js"
  matrix: "--mm:orc; --mm:refc"
"""

# bug #25911
# unpacking a `lent` or `var` tuple in a `for` loop must not change the return
# type of the iterator for the loops that follow

block: # the original report
  iterator y(a: array[1, (string, int)]): (int, lent (string, int)) = yield (0, a[0])
  for _, (_, _) in y([("", 0)]): discard
  for r in [[("", 0)]]:
    for _, _ in y(r): discard

# the C++ backend mishandles the unpacked `lent` and `var` variables themselves,
# also for a single loop
when not defined(cpp):
  block: # `lent`
    iterator y(a: (string, int)): (int, lent (string, int)) = yield (3, a)
    var res: seq[int] = @[]
    for i, (s, n) in y(("x", 7)): res.add i + n
    for r in [("q", 8)]:
      for i, v in y(r): res.add i + v[1]
    for i, (s, n) in y(("z", 9)): res.add i + n
    doAssert res == @[10, 11, 12]

  block: # `var`
    iterator m(s: var seq[(int, int)]): (int, var (int, int)) =
      for i in 0..<s.len: yield (i, s[i])
    var s = @[(1, 2), (3, 4)]
    for i, (x, y) in m(s): y += 10
    for i, (x, y) in m(s): x += 100
    doAssert s == @[(101, 12), (103, 14)]
