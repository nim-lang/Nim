import std/os

proc findNodeJs*(): string {.inline.} =
  ## Find NodeJS executable and return it as a string.
  ## Returns "" if NodeJS is not found.
  result = findExe("nodejs")
  if result.len == 0:
    result = findExe("node")
