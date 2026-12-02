discard """
  joinable: false
"""
# The precompiled config is named after its project, and the name goes into a
# file name and into a shell command that redirects the producer's output. A
# project whose name starts with non-ASCII letters must not get a name that is
# cut in the middle of a UTF-8 sequence: such a file name is not valid for the
# shell (macOS `sh`: "Illegal byte sequence").
import std/[assertions, os, osproc, strutils, tempfiles, unicode]
const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_precompiled_unicode_", "")
try:
  let cache = dir / "nc"
  # three letters of two bytes each: a name cut after three bytes ends inside one
  let project = dir / "ååå.nim"
  writeFile(project, "echo 1\n")
  let (output, code) = execCmdEx(quoteShellCommand(@[nim, "check", "--hints:off",
    "--skipUserCfg", "--precompiledConfig:on", "--nimcache:" & cache, project]))
  doAssert code == 0, output
  var found = 0
  for file in walkFiles(cache / "ic_config_*"):
    inc found
    let name = extractFilename(file)
    doAssert validateUtf8(name) == -1, "not valid UTF-8: " & name.escape
  doAssert found > 0, "no precompiled config was written"
finally:
  removeDir(dir)
