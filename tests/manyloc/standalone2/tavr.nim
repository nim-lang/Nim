# bug #16404

proc printf(frmt: cstring) {.varargs, header: "<stdio.h>", cdecl.}

var x = 0
inc x
printf("hi %ld\n", x+4777)

proc add(y: int) {.noinline.} =
  x += y

proc tryInStandalone() =
  # a try with an except branch needs the exception procs of embedded.nim
  try:
    add(1)
  except:
    x = 0

tryInStandalone()
