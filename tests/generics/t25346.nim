discard """
  output: '''
seq[char]
set[char]
seq[int]
ptr UncheckedArray[int]
'''
"""

# issue #25346: `Foo[char]` is `seq[char]` in one instantiation
# and `set[char]` in the other

type
  Foo[T] = seq[T] or set[T]
  FooAlias[T] = Foo[T]
  Bar[T] = seq[T] or ptr UncheckedArray[T]
  NotSeq[T] = not seq[T]
  Box[T] = object
    val: T

proc foo[T](x: Foo[T]) = echo typeof(x)
foo(@['a', 'b'])
foo({'a', 'b'})

proc bar[T](x: Bar[T]): T =
  echo typeof(x)
  x[0]
var x = @[1, 2]
doAssert bar(x) == 1
doAssert bar(cast[ptr UncheckedArray[int]](addr x[0])) == 1

block: # alias of the type class
  proc count[T](x: FooAlias[T]): int =
    for c in x: inc result
  doAssert count(@['a', 'b']) == 2
  doAssert count({'a', 'b', 'c'}) == 3

block: # passed on to another generic
  proc inner[T](x: Foo[T]): int =
    for c in x: inc result
  proc outer[T](x: Foo[T]): int = inner(x)
  doAssert outer(@['a', 'b']) == 2
  doAssert outer({'a', 'b', 'c'}) == 3

block: # nested in other types
  proc viaBox[T](x: Box[Foo[T]]): int = x.val.len
  doAssert viaBox(Box[seq[char]](val: @['a'])) == 1
  doAssert viaBox(Box[set[char]](val: {'a', 'b'})) == 2

  proc viaPtr[T](x: ptr Foo[T]): int = x[].len
  var s = @['a']
  var t = {'a', 'b'}
  doAssert viaPtr(addr s) == 1
  doAssert viaPtr(addr t) == 2

block: # return type
  proc id[T](x: Foo[T]): Foo[T] = x
  doAssert id(@['a']) == @['a']
  doAssert id({'b'}) == {'b'}

block: # `not`
  proc show[T](a: T, x: NotSeq[T]): string = $x
  doAssert show(1, 2) == "2"
  doAssert show(1, "s") == "s"
