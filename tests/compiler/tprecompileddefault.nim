discard """
  joinable: false
"""
# The precompiled config is what `nim c` and `nim check` use when nothing says
# otherwise (`--precompiledConfig:off` is the way out), and it is invisible to
# the user except for the time it saves: commands that have no project to
# precompile, or that rewrite the config (`nim e`, `--eval`, stdin, `dump`),
# show what the plain load shows, and so do many first runs at the same time.
import std/[assertions, os, osproc, streams, strutils, tempfiles]
const nim = getCurrentCompilerExe()
let dir = createTempDir("nim_precompiled_default_", "")
let proj = dir / "proj"
type Run = tuple[stdout, stderr: string, code: int]
proc run(args: seq[string]; input = ""; cwd = proj): Run =
  let errFile = dir / "stderr.txt"
  removeFile errFile
  var cmd = quoteShellCommand(@[nim] & args) & " 2>" & quoteShell(errFile)
  when defined(windows):
    # no shell on this path (CreateProcess): without `cmd` the redirection
    # would be an argument of nim
    cmd = "cmd.exe /d /s /c \"" & cmd & "\""
  let (output, code) = execCmdEx(cmd, workingDir = cwd, input = input,
                                 options = {poUsePath})
  result = (output, (if fileExists(errFile): readFile(errFile) else: ""), code)
proc both(args: seq[string]; input = ""; cwd = proj): tuple[off, on: Run] =
  ## the same command with the plain config load and with the precompiled one;
  ## each gets a nimcache of its own so that neither sees the other's artifact
  let common = @["--hints:off", "--skipUserCfg"]
  result.off = run(common & @["--precompiledConfig:off", "--nimcache:" & dir / "nc-off"] & args, input, cwd)
  result.on = run(common & @["--precompiledConfig:on", "--nimcache:" & dir / "nc-on"] & args, input, cwd)
proc same(name: string; r: tuple[off, on: Run]) =
  doAssert r.on == r.off, name & ": --precompiledConfig:on differs from off\n" &
    "off: " & $r.off & "\non:  " & $r.on
proc config(text: string) = writeFile(proj / "config.nims", text)
proc artifacts(cache: string): int =
  for file in walkFiles(cache / "ic_config_*.cfg.nif"): inc result
try:
  createDir(proj)
  writeFile(proj / "main.nim", "echo \"main\"\n")
  writeFile(proj / "script.nims", "echo \"script\"\n")

  # the default: no switch, and an artifact appears; `off` leaves none
  config "switch(\"define\", \"cfgValue=1\")\n"
  let check = @["check", "--hints:off", "--skipUserCfg", "main.nim"]
  doAssert run(@["--nimcache:" & dir / "nc-default"] & check).code == 0
  doAssert artifacts(dir / "nc-default") == 1, "the precompiled config is not the default"
  doAssert run(@["--precompiledConfig:off", "--nimcache:" & dir / "nc-opt-out"] & check).code == 0
  doAssert artifacts(dir / "nc-opt-out") == 0, "--precompiledConfig:off still wrote an artifact"

  # commands that have no project to precompile
  config "echo \"config-echo\"\n"
  same "--version", both(@["--version"])
  same "dump", both(@["dump", "main.nim"])
  same "nim e", both(@["e", "script.nims"])
  same "--eval", both(@["--eval:echo 7"])
  same "stdin", both(@["e", "-"], input = "echo 8\n")
  createDir(dir / "empty")
  writeFile(dir / "empty" / "main.nim", "echo \"main\"\n")
  same "no config", both(@["check", "main.nim"], cwd = dir / "empty")
  # the plain load of `nim c` runs the config for the compiler and again for the
  # process it spawns, so a config that prints shows it twice; the precompiled
  # config is evaluated once, and shows it once
  let compiled = both(@["c", "--out:" & dir / "prog", "main.nim"])
  doAssert compiled.on.code == 0 and compiled.on.stderr == compiled.off.stderr, $compiled
  doAssert compiled.on.stdout.count("config-echo") == 1, compiled.on.stdout
  config "switch(\"define\", \"cfgValue=1\")\n"
  same "compile", both(@["c", "--out:" & dir / "prog", "main.nim"])

  # `--ic:on` from a config file: the driver the config asks for, not the
  # precompiled config of an ordinary command, must be the one that runs
  config "switch(\"define\", \"cfgValue=1\")\n"
  writeFile(proj / "nim.cfg", "--ic:on\n")
  same "ic from nim.cfg", both(@["c", "--out:" & dir / "prog-ic", "main.nim"])
  removeFile(proj / "nim.cfg")

  # eight first runs at once, all with the same nimcache
  config "switch(\"define\", \"cfgValue=2\")\n"
  var commands: seq[string] = @[]
  for i in 0 ..< 8:
    commands.add quoteShellCommand(@[nim, "check", "--hints:off", "--skipUserCfg",
      "--nimcache:" & dir / "nc-parallel", proj / "main.nim"])
  var outputs = newSeq[string](commands.len)
  proc collect(idx: int; p: Process) = outputs[idx] = p.outputStream.readAll()
  doAssert execProcesses(commands, {poStdErrToStdOut, poUsePath}, 8,
                         afterRunEvent = collect) == 0, outputs.join("\n")
  for o in outputs: doAssert o == "", o
  doAssert artifacts(dir / "nc-parallel") == 1
finally:
  removeDir(dir)
