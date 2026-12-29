discard """
  cmd: "nim check --hints:off $file"
  action: "reject"
"""

# bugs #22431 and #23789: `sizeof`/`alignof` of a type without a concrete
# layout crashed the compiler in the C backend

type
  Foo[A, B] = object
    a: A
    b: B
  Bar[T] = object
    x: T
  BarAlias[T] = Bar[T]
  Number = SomeInteger
  C = concept x
    x.foo

discard sizeof([]) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'array[0..-1, empty]']#
discard [].sizeof #[tt.Error
          ^ cannot evaluate 'sizeof' of a non concrete type: 'array[0..-1, empty]']#
discard sizeof(([], 1)) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: '(array[0..-1, empty], int)']#
discard sizeof(Foo) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'Foo']#
discard alignof(Foo) #[tt.Error
               ^ cannot evaluate 'alignof' of a non concrete type: 'Foo']#
discard Foo.sizeof #[tt.Error
           ^ cannot evaluate 'sizeof' of a non concrete type: 'Foo']#
discard system.sizeof(Bar) #[tt.Error
                     ^ cannot evaluate 'sizeof' of a non concrete type: 'Bar']#
discard sizeof(BarAlias) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'BarAlias']#
discard sizeof(SomeInteger) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'SomeInteger']#
discard sizeof(Number) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'Number']#
discard sizeof(C) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'C']#
discard sizeof(proc) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'proc']#
discard sizeof(tuple) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'tuple']#
discard sizeof(set) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'set']#
discard sizeof(array) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'array']#
discard sizeof(openArray) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'openArray']#
discard sizeof(range) #[tt.Error
              ^ cannot evaluate 'sizeof' of a non concrete type: 'range']#
const x = sizeof(Foo) #[tt.Error
                ^ cannot evaluate 'sizeof' of a non concrete type: 'Foo']#
