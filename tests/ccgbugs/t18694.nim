discard """
  matrix: "--nimcache:tests/ccgbugs/nimcache18694 --cincludes:nimcache18694 --header:m18694"
  targets: "c cpp"
"""

# bug #18694
# The generated header declares `foo` with a pointer to `Foobar`, so it has to
# include the header that defines `Foobar`, also when the parameter is
# passed by reference and the type is only forward declared.
type
  Foobar {.header: "t18694_foo.h", importc, byref.} = object

proc foo(f: Foobar) {.exportc.} =
  discard

when defined(cpp):
  {.compile: "m18694_cpp.cpp".}
else:
  {.compile: "m18694.c".}
