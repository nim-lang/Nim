discard """
  valgrind: true
  cmd: "nim $target -d:useMalloc $options $file"
  matrix: "--mm:orc; --mm:arc; --mm:refc"
  output: "exit proc ran"
  disabled: "freebsd"
  disabled: "osx"
  disabled: "openbsd"
  disabled: "windows"
  disabled: "32bit"
"""

# bug #23309: the closure seq of std/exitprocs was destroyed at the end of the
# main module but read again by the atexit handler
import std/exitprocs

proc exitProc() = echo "exit proc ran"
addExitProc(exitProc)
