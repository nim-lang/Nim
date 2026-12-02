discard """
  joinable: false
"""
# What a config script reads while it is evaluated is an input of the
# precompiled config (`--precompiledConfig:on`): when the input changes, the
# next run must see the changed result. An input that cannot be asked again
# (running a command, writing a file) must never be served from the artifact.
import std/[assertions, envvars, os, osproc, strutils, tempfiles, times]
const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_precompiled_inputs_", "")
let proj = dir / "proj"
let cache = dir / "nc"
let binary = dir / "prog".addFileExt(ExeExt)
proc slashed(path: string): string = path.replace("\\", "/")
# `echo` is a built-in of cmd, not a program: the commands below run it through cmd on Windows
const echo7 = when defined(windows): "cmd.exe /d /c echo 7" else: "echo 7"
var failures: seq[string] = @[]
proc build(name, expected: string) =
  let args = @[nim, "c", "--hints:off", "--warnings:off", "--skipUserCfg",
    "--precompiledConfig:on", "--nimcache:" & cache, "--out:" & binary,
    proj / "main.nim"]
  let compiled = execCmdEx(quoteShellCommand(args))
  doAssert compiled.exitCode == 0, compiled.output
  let executed = execCmdEx(quoteShell(binary))
  doAssert executed.exitCode == 0, executed.output
  if executed.output.strip != expected:
    failures.add name & ": expected " & expected & ", got " & executed.output.strip
proc artifactTime(): Time =
  var found: seq[string] = @[]
  for file in walkFiles(cache / "ic_config_*.cfg.nif"): found.add file
  doAssert found.len == 1, $found
  getLastModificationTime(found[0])
proc config(text: string) =
  writeFile(proj / "config.nims", text)
  # the artifact is stamped with the producer's start; keep the edit after it
  sleep 1100
proc inputChanges(name, configText: string; first, second: string) =
  ## the config turns the text of `data.txt` into -d:cfgValue
  config configText
  writeFile(proj / "data.txt", first)
  build(name, first)
  writeFile(proj / "data.txt", second)
  build(name & " after a change", second)
proc volatileConfig(name, configText: string) =
  config configText
  build(name, "7")
  let made = artifactTime()
  build(name, "7")
  if artifactTime() == made:
    failures.add name & ": a config that cannot be replayed was reused"
try:
  createDir(proj)
  writeFile(proj / "main.nim", """
const cfgValue {.intdefine.} = 0
echo cfgValue
""")
  let data = slashed(proj / "data.txt")
  const head = "import std/strutils\n"
  # readFile / readLines: the text of the file is an input
  inputChanges "readFile", head & "switch(\"define\", \"cfgValue=\" & readFile(\"" & data & "\").strip)\n", "1", "2"
  inputChanges "readLines", head & "switch(\"define\", \"cfgValue=\" & readLines(\"" & data & "\", 1)[0].strip)\n", "3", "4"
  # staticRead / slurp, relative to the config file
  inputChanges "staticRead", head & "const v = staticRead(\"data.txt\")\nswitch(\"define\", \"cfgValue=\" & v.strip)\n", "5", "6"
  inputChanges "slurp", head & "const v = slurp(\"data.txt\")\nswitch(\"define\", \"cfgValue=\" & v.strip)\n", "7", "8"
  # a script the config includes
  writeFile(proj / "extra.nims", "switch(\"define\", \"cfgValue=1\")\n")
  config "include \"extra.nims\"\n"
  build("include", "1")
  writeFile(proj / "extra.nims", "switch(\"define\", \"cfgValue=2\")\n")
  build("include after a change", "2")
  # the same questions through std/os and std/envvars, whose procs are not the
  # ones NimScript brings with it
  let flag = slashed(dir / "flag.txt")
  config "import std/os\nswitch(\"define\", \"cfgValue=\" & (if fileExists(\"" & flag & "\"): \"1\" else: \"2\"))\n"
  build("std/os fileExists", "2")
  writeFile(flag, "x")
  build("std/os fileExists after a change", "1")
  config "import std/os\nswitch(\"define\", \"cfgValue=\" & getEnv(\"NIM_TPCI_VALUE\", \"3\"))\n"
  build("std/envvars getEnv", "3")
  putEnv("NIM_TPCI_VALUE", "4")
  build("std/envvars getEnv after a change", "4")
  delEnv("NIM_TPCI_VALUE")
  # std/staticos: existence of a file or directory, and listings
  let sflag = slashed(dir / "sflag")
  config "import std/staticos\nswitch(\"define\", \"cfgValue=\" & (if staticFileExists(\"" & sflag & "\"): \"1\" else: \"2\"))\n"
  build("staticFileExists", "2")
  writeFile(sflag, "x")
  build("staticFileExists after a change", "1")
  config "import std/staticos\nswitch(\"define\", \"cfgValue=\" & (if staticDirExists(\"" & slashed(dir / "sdir") & "\"): \"1\" else: \"2\"))\n"
  build("staticDirExists", "2")
  createDir(dir / "sdir")
  build("staticDirExists after a change", "1")
  # a command's output cannot be asked again: never reuse the artifact
  volatileConfig "gorge", head & "switch(\"define\", \"cfgValue=\" & gorge(\"" & echo7 & "\").strip)\n"
  volatileConfig "staticExec", head & "switch(\"define\", \"cfgValue=\" & staticExec(\"" & echo7 & "\").strip)\n"
  volatileConfig "gorgeEx", head & "switch(\"define\", \"cfgValue=\" & gorgeEx(\"" & echo7 & "\").output.strip)\n"
  volatileConfig "staticWalkDir", "import std/staticos\nconst n = staticWalkDir(\"" & slashed(dir) & "\", true).len\nswitch(\"define\", \"cfgValue=7\")\ndiscard n\n"
  volatileConfig "envPairs", "import std/envvars\nvar n = 0\nfor k, v in envPairs(): inc n\nswitch(\"define\", \"cfgValue=7\")\ndiscard n\n"
  # a file the config writes
  volatileConfig "writeFile", "writeFile(\"" & slashed(dir / "out.txt") & "\", \"x\")\nswitch(\"define\", \"cfgValue=7\")\n"
  doAssert failures.len == 0, failures.join("\n")
finally:
  removeDir(dir)
