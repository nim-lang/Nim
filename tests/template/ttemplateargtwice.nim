discard """
  output: '''
3
aaaa
2
0
5
is
7
7
3
2
7
7
'''
"""

# A template puts a copy of its argument in every place that uses the parameter.
# The locals an argument declares belong to one copy: the C compiler used to
# reject the second declaration.

block: # each use evaluates the argument with locals of its own
  var made = 0
  template mk(): int =
    let d = (inc made; made)
    d
  template twice(e: int): int = e + e
  template cat(e: string): string = e & e
  template mkStr(): string =
    var s: string
    s.add "aa"
    s
  template count(): int =
    var r: int
    inc r
    r
  proc main() =
    echo twice(mk())
    echo cat(mkStr())
    echo twice(count())
  main()

block: # #24023
  template value(): uint =
    var res: uint
    res
  template double(x: uint): untyped =
    x + x
  proc main() =
    echo double(value())
  main()

block: # #15637
  proc id(data: int): int = data
  template addObject(s: int): untyped =
    discard s
    s
  proc slice() =
    let obj = addObject(id((var intval = 5; intval)))
    echo obj
  slice()

block: # #24987
  proc w(_: int): bool = discard
  proc b() =
    template m(c: int) =
      if w(c): discard w(c)
    m((; let _ = 0; if true: 0 else: 0))
  b()

block: # the first use is in a `when`
  template mk(): int =
    let m = 7
    m
  template whenIs(e: int) =
    when e is int: echo "is"
    echo e
    echo e
  proc main() = whenIs(mk())
  main()

block: # every copy is destroyed once
  type D = object
    id: int
  var made, gone = 0
  proc `=destroy`(x: D) =
    if x.id != 0: inc gone
  proc newD(): D =
    inc made
    D(id: made)
  template mk(): int =
    let d = newD()
    d.id
  template twice(e: int): int = e + e
  proc main() = echo twice(mk())
  main()
  when defined(gcDestructors): doAssert gone == made
  echo made

block: # both copies are statements of one scope
  template mk(): int =
    let m = 4
    m
  template twice(e: int) =
    discard e
    discard e
  proc main() = twice(mk())
  main()

block: # the first use is folded away, and the name is used after the template
  template mk(): int =
    let m {.inject.} = 7
    m
  template whenIs(e: int) =
    when e is int: echo e
  proc main() =
    whenIs(mk())
    echo m
  main()
