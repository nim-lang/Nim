discard """
  targets: "c cpp js"
  output: '''
is
3
true
3
true
3
3
3
ab3
ab3
ab3
ab3
'''
"""

# A template argument that declares a local is put into the template body once
# per use. The C backend declared that local once per use, and a C block may
# declare a name only once.

template mk(): int =
  let m = 3
  m

template mkStr(): string =
  let m = "ab" & $3
  m

template whenIs(e: int) =
  when e is int: echo "is"
  echo e

template sizeOfThenUse(e: int) =
  echo sizeof(e) > 0
  echo e

template isThenUse(e: int) =
  echo(e is int)
  echo e

template twice(e: int) =
  echo e
  echo e

template strTwice(e: string) =
  echo e
  echo e

proc main() =
  whenIs(mk())
  sizeOfThenUse(mk())
  isThenUse(mk())
  twice(mk())
  for i in 0..1: strTwice(mkStr())

main()
