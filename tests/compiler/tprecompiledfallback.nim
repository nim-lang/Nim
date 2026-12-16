discard """
  joinable: false
"""
# `--precompiledConfig:on` must be invisible to the user except for the time it
# saves: what the plain config load (`--precompiledConfig:off`) shows for a
# failing config or a config with side effects, it shows too: same stdout, same
# stderr, same exit code, and a config that prints does so once per run.
import std/[assertions, os, osproc, streams, strutils, tempfiles]
const nim = getCurrentCompilerExe()
# `exec` of a command shows nothing on a pipe on Windows, with or without the
# precompiled config, so the command is only part of the test elsewhere
const execLine = when defined(windows): "" else: "exec \"echo exec-marker\"\n"
let dir = createTempDir("nim_precompiled_fallback_", "")
let proj = dir / "proj"
type Run = tuple[stdout, stderr: string, code: int]
proc run(args: seq[string]; cwd = proj): Run =
  ## no shell: the two streams are read from the pipes of the child
  let p = startProcess(nim, workingDir = cwd, args = args, options = {poUsePath})
  result.stdout = p.outputStream.readAll()
  result.stderr = p.errorStream.readAll()
  result.code = p.waitForExit()
  p.close()
proc both(args: seq[string]; cwd = proj): tuple[off, on: Run] =
  ## the same command with the plain config load and with the precompiled one;
  ## each gets a nimcache of its own so that neither sees the other's artifact
  let common = @["--hints:off", "--skipUserCfg"]
  result.off = run(common & @["--precompiledConfig:off", "--nimcache:" & dir / "nc-off"] & args, cwd)
  result.on = run(common & @["--precompiledConfig:on", "--nimcache:" & dir / "nc-on"] & args, cwd)
proc same(name: string; r: tuple[off, on: Run]) =
  doAssert r.on == r.off, name & ": --precompiledConfig:on differs from off\n" &
    "off: " & $r.off & "\non:  " & $r.on
proc config(text: string) = writeFile(proj / "config.nims", text)
try:
  createDir(proj)
  writeFile(proj / "main.nim", "echo \"main\"\n")

  # a config that prints, runs a command and then fails: the error, its
  # position and the exit code are the plain load's, and what the config did
  # happens once, in the same order
  config "echo \"config-echo\"\n" & execLine & "raise newException(ValueError, \"config failed\")\n"
  let failing = both(@["c", "--out:" & dir / "prog", "main.nim"])
  same "failing config", failing
  doAssert failing.on.code != 0, failing.on.stderr
  doAssert failing.on.stdout.count("config-echo") == 1, failing.on.stdout
  when not defined(windows):
    doAssert failing.on.stdout.count("exec-marker") == 1, failing.on.stdout
    doAssert failing.on.stdout.find("config-echo") < failing.on.stdout.find("exec-marker")
  let raiseLine = when defined(windows): 2 else: 3
  doAssert "config.nims(" & $raiseLine & ", 1) Error: unhandled exception: config failed [ValueError]" in failing.on.stderr, failing.on.stderr
  doAssert "failed to produce precompiled config" notin failing.on.stderr

  # a config that prints and succeeds: the print is seen on every run, on its
  # stream, and only once, not only on the run that produced the artifact
  config "echo \"config-echo\"\n"
  for i in 1..3:
    let r = run(@["check", "--hints:off", "--skipUserCfg", "--precompiledConfig:on",
                  "--nimcache:" & dir / "nc-print", "main.nim"])
    doAssert r.code == 0, r.stderr
    doAssert r.stdout.count("config-echo") == 1, "run " & $i & ": " & r.stdout
    doAssert "config-echo" notin r.stderr, "run " & $i & ": " & r.stderr

  # a config that changes the process (`putEnv`, `cd`) has to run in the process
  # that compiles: what it set is seen by compile-time code
  config "putEnv(\"NIM_TPCF_VALUE\", \"7\")\n"
  writeFile(proj / "env.nim", "import std/envvars\nconst v = getEnv(\"NIM_TPCF_VALUE\")\necho v\n")
  let changed = both(@["c", "-r", "--out:" & dir / "prog-env", "env.nim"])
  same "putEnv", changed
  doAssert changed.on.stdout.strip == "7", $changed

  # ... and one that also prints shows it once in every run, as the plain load
  # does: in the first run the producer has shown it already
  config "echo \"config-echo\"\nputEnv(\"NIM_TPCF_VALUE\", \"8\")\n"
  for i in 1..3:
    let r = run(@["check", "--hints:off", "--skipUserCfg", "--precompiledConfig:on",
                  "--nimcache:" & dir / "nc-print-env", "main.nim"])
    doAssert r.code == 0, r.stderr
    doAssert r.stdout.count("config-echo") == 1, "run " & $i & ": " & r.stdout
  # `nim c` loads the config in its codegen child too: as many times as the plain load
  config "echo \"config-echo\"\nputEnv(\"NIM_TPCF_VALUE\", \"9\")\n"
  let printedC = both(@["c", "--out:" & dir / "prog-print-env", "main.nim"])
  doAssert printedC.on.stdout.count("config-echo") == printedC.off.stdout.count("config-echo"), $printedC

  # a nimcache that cannot be written: the compiler reports it as it reports C
  # files it cannot write there, and stops, instead of crashing
  when defined(posix):
    let ro = dir / "nc-ro"
    createDir(ro)
    setFilePermissions(ro, {fpUserRead, fpUserExec})
    var writable = true
    try: writeFile(ro / "probe", "")
    except IOError: writable = false
    if not writable: # root writes anyway; nothing to test then
      config "switch(\"define\", \"tpcfReadOnly\")\n"
      let r = run(@["check", "--hints:off", "--skipUserCfg", "--precompiledConfig:on",
                    "--nimcache:" & ro, "main.nim"])
      doAssert r.code != 0, $r
      doAssert "Error: cannot open '" & ro in r.stderr, $r
      doAssert "unhandled exception" notin r.stderr, $r
    setFilePermissions(ro, {fpUserRead, fpUserWrite, fpUserExec})
finally:
  removeDir(dir)
