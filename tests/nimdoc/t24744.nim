discard """
cmd: "nim jsondoc --hints:off $file"
action: "compile"
joinable: false
"""

# bug #24744: `jsondoc` raised an IndexDefect for the implicit generic
# parameter of a bare `ref` (or `ptr`) type class
proc test*(x: ref): auto = ""
proc test2*(x: ptr): auto = ""
