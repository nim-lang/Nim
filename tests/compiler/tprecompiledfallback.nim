discard """
  joinable: false
"""
# A config that changes the process it runs in (`putEnv`, `cd`) is loaded by the
# process that compiles, not replayed from the artifact: what it set is seen by
# compile-time code, as with `--precompiledConfig:off`.
import std/[assertions, os, osproc, streams, strutils, tempfiles]
const nim = getCurrentCompilerExe()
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

  # a config that changes the process (`putEnv`, `cd`) has to run in the process
  # that compiles: what it set is seen by compile-time code
  config "putEnv(\"NIM_TPCF_VALUE\", \"7\")\n"
  writeFile(proj / "env.nim", "import std/envvars\nconst v = getEnv(\"NIM_TPCF_VALUE\")\necho v\n")
  let changed = both(@["c", "-r", "--out:" & dir / "prog-env", "env.nim"])
  same "putEnv", changed
  doAssert changed.on.stdout.strip == "7", $changed
finally:
  removeDir(dir)
