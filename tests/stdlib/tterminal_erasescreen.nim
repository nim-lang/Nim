discard """
  disabled: "windows"
"""

# bug #25100

import std/[terminal, assertions, syncio, os, tempfiles]

let (f, path) = createTempFile("nim_erasescreen", ".txt")
f.eraseScreen()
f.close()
doAssert readFile(path) == "\e[2J\e[1;1f"
removeFile(path)
