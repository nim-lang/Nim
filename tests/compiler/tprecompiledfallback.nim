discard """
  joinable: false
"""
# `--precompiledConfig:on` must be invisible to the user except for the time
# it saves: whatever the plain config load (`--precompiledConfig:off`) shows
# for a failing config, a config with side effects, an unwritable nimcache or a
# command that has no project to precompile, it shows too: same stdout, same
# stderr, same exit code.
import std/[assertions, os, osproc, strutils, tempfiles]
const nim = getCurrentCompilerExe()
# `echo` is a built-in of cmd, not a program: the config runs it through cmd on Windows
const execEcho = when defined(windows): "cmd.exe /d /c echo exec-marker" else: "echo exec-marker"
let dir = createTempDir("nim_precompiled_fallback_", "")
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
try:
  createDir(proj)
  writeFile(proj / "main.nim", "echo \"main\"\n")
  writeFile(proj / "script.nims", "echo \"script\"\n")

  # a config that prints, runs a command and then fails: the error, its
  # position and the exit code are the plain load's, and what the config did
  # happens once, in the same order
  config "echo \"config-echo\"\nexec \"" & execEcho & "\"\nraise newException(ValueError, \"config failed\")\n"
  let failing = both(@["c", "--out:" & dir / "prog", "main.nim"])
  same "failing config", failing
  doAssert failing.on.code != 0, failing.on.stderr
  doAssert failing.on.stdout.count("config-echo") == 1, failing.on.stdout
  doAssert failing.on.stdout.count("exec-marker") == 1, failing.on.stdout
  doAssert failing.on.stdout.find("config-echo") < failing.on.stdout.find("exec-marker")
  doAssert "config.nims(3, 1) Error: unhandled exception: config failed [ValueError]" in failing.on.stderr, failing.on.stderr
  doAssert "failed to produce precompiled config" notin failing.on.stderr

  # a config that prints and succeeds: the print is seen on every run, not only
  # on the one that produced the artifact
  config "echo \"config-echo\"\n"
  for i in 1..2:
    let r = run(@["check", "--hints:off", "--skipUserCfg", "--precompiledConfig:on",
                  "--nimcache:" & dir / "nc-print", "main.nim"])
    doAssert r.code == 0, r.stderr
    doAssert r.stdout.count("config-echo") == 1, "run " & $i & ": " & r.stdout

  # a config that changes the process (`putEnv`, `cd`) has to run in the process
  # that compiles: what it set is seen by compile-time code
  config "putEnv(\"NIM_TPCF_VALUE\", \"7\")\n"
  writeFile(proj / "env.nim", "import std/envvars\nconst v = getEnv(\"NIM_TPCF_VALUE\")\necho v\n")
  let changed = both(@["c", "-r", "--out:" & dir / "prog-env", "env.nim"])
  same "putEnv", changed
  doAssert changed.on.stdout.strip == "7", $changed

  # a nimcache that cannot be created: `nim check` writes nothing there, so the
  # precompiled config must not be what makes it fail. The load is the plain
  # one, and the user is told why the artifact was not used.
  config "switch(\"define\", \"cfgValue=1\")\n"
  writeFile(dir / "blocker", "a file where a directory is needed")
  let blocked = @["--hints:on", "--hint:SuccessX:off", "--skipUserCfg", "--nimcache:" & dir / "blocker" / "sub",
                  "check", "main.nim"]
  let plain = run(@["--precompiledConfig:off"] & blocked)
  let asked = run(@["--precompiledConfig:on"] & blocked)
  doAssert plain.code == 0, plain.stderr
  doAssert asked.code == 0, asked.stdout & asked.stderr
  doAssert "precompiled config" in asked.stdout & asked.stderr, asked.stdout & asked.stderr
  proc withoutNote(s: string): string =
    var kept: seq[string] = @[]
    for line in s.splitLines:
      if "precompiled config" notin line: kept.add line
    kept.join("\n")
  doAssert withoutNote(asked.stdout) == plain.stdout, asked.stdout
  doAssert withoutNote(asked.stderr) == plain.stderr, asked.stderr

finally:
  removeDir(dir)
