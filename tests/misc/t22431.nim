discard """
  matrix: "--mm:refc; --mm:orc"
"""

# bug #22431: `sizeof`/`alignof` still work on concrete types and inside
# generic code, where the type is only known after instantiation

block: # non concrete types are rejected without crashing
  type Foo[A, B] = object
    a: A
    b: B
  doAssert not compiles(sizeof([]))
  doAssert not compiles(sizeof(Foo))
  doAssert not compiles(alignof(Foo))
  doAssert not compiles(sizeof(SomeInteger))
  doAssert not compiles(sizeof(set))
  doAssert compiles(sizeof(Foo[int8, int32]))

block: # concrete types
  type Pair[A, B] = object
    a: A
    b: B
  doAssert sizeof(Pair[int8, int32]) == 8
  doAssert alignof(Pair[int8, int32]) == 4
  doAssert offsetof(Pair[int8, int32], b) == 4
  doAssert sizeof(array[0..2, int16]) == 6
  doAssert sizeof(set[char]) == 32
  doAssert sizeof(@[]) == sizeof(seq[int])
  doAssert sizeof(seq) == sizeof(seq[int])
  doAssert sizeof(ptr SomeInteger) == sizeof(pointer)
  doAssert sizeof(static int) == sizeof(int)

block: # generic procs
  proc f[T](x: T): int = sizeof(T)
  proc g[T](x: T): int = alignof(x)
  proc h(x: SomeInteger): int = sizeof(SomeInteger) + sizeof(x)
  proc p(T: typedesc): int = sizeof(T)
  proc w[T](): int =
    when sizeof(T) > 4: 1 else: 0
  proc nested[T](): int =
    type Inner = object
      a: T
      b: int8
    sizeof(Inner)
  proc sig[T](x: array[sizeof(T), int]): int = x.len
  doAssert f(1'i32) == 4
  doAssert g(1'i16) == 2
  doAssert h(1'u8) == 2
  doAssert p(int16) == 2
  doAssert w[int64]() == 1
  doAssert w[int8]() == 0
  doAssert nested[int32]() == 8
  doAssert sig[int16]([1, 2]) == 2

block: # generic object bodies
  type
    Buf[T] = object
      data: array[sizeof(T), byte]
    Bits[T] = object
      data: array[sizeof(set[T]), byte]
    Elems[I] = object
      data: array[sizeof(array[I, int16]), byte]
  doAssert sizeof(Buf[int64]) == 8
  doAssert sizeof(Bits[range[0..20]]) == 4
  doAssert sizeof(Elems[range[0..4]]) == 10

block: # concepts
  type C = concept x
    sizeof(x) == 2
  proc cc(x: C): int = sizeof(x)
  doAssert cc(1'i16) == 2

block: # templates
  template tsz(T: typedesc): int = sizeof(T)
  template vsz(x: typed): int = sizeof(x)
  doAssert tsz(int16) == 2
  doAssert vsz(1'i8) == 1
