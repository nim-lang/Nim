#
#
#           The Nim Compiler
#        (c) Copyright 2026 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Precompiled config for the incremental compiler (`nim ic`).
##
## `nim ic` builds the program by spawning one `nim m` child per module (or
## strongly-connected import group) plus a final `nim nifc`. Each child is a
## full Nim process, so each would normally re-read the whole `nim.cfg` chain
## *and* re-run `config.nims` through the VM — work that is identical for every
## child and, because of the VM run, far from free. With ~85 modules in the
## compiler itself that config work is paid ~85 times during `koch bootic`.
##
## The fix mirrors Nimony's `.cfg.nif`: the driver parses config once, records
## the net effect, and the children replay it. Every config-file switch funnels
## through `processSwitch(..., passPP, ...)` (`nimconf.parseAssignment` and the
## `switch()` callback in `scriptconfig`), so the recorded sequence of those
## switches, replayed in order, reproduces an identical `ConfigRef` without any
## file read or VM run. The one config side effect that does not go through
## `processSwitch` is `cppDefine` (it mutates `conf.cppDefines` directly), so the
## resolved set is serialised alongside.
##
## Path-search switches are deliberately excluded from the recording (see
## `commands.processSwitch`): their resolved result already lives in
## `conf.searchPaths`, which the driver forwards to every child as absolute
## `--path` arguments; replaying their raw, config-dir-relative arguments here
## would misresolve.

import options, commands, lineinfos, pathutils, msgs
from icmodnames import moduleSuffix
import std/[algorithm, os, sets, osproc, times, streams, syncio, strutils, strtabs]
import "../dist/nimony/src/lib" / [nifbuilder, nifcoreparse]
import ../dist/checksums/src/checksums/sha1

const
  IcConfigVersion* = "6"
    ## Artifact format version. Bump on any layout change here so a child built
    ## by an older compiler rejects a stale artifact and falls back to normal
    ## config loading instead of replaying a format it cannot parse.

proc fileHash(path: string): string =
  ## The text of a config file, as far as a later run can tell whether it changed.
  try: result = $secureHashFile(path)
  except IOError, OSError: result = ""

proc writeIcConfig*(conf: ConfigRef; outfile: string) =
  ## Serialise the resolved config (the config-file switches recorded during
  ## `loadConfigs`, the resolved `cppDefines`/`searchPaths`, the nimcache dir, and
  ## the list of config *source* files for staleness detection) into `outfile`.
  var b = nifbuilder.open(outfile, writeMode = OnlyIfChanged)
  b.withTree "stmts":
    b.withTree "meta":
      b.addStrLit IcConfigVersion
    b.withTree "sources":
      # Every config file read while loading (nim.cfg chain + config.nims), so a
      # later run can decide via mtimes whether this artifact is still current
      # (see `sourcesChanged`).
      for f in conf.configFiles:
        b.addStrLit f.string
        b.addStrLit fileHash(f.string)
    b.withTree "nimcache":
      # Resolved build nimcache. Recorded (unlike the path-search switches) so the
      # driver, which replays this artifact instead of parsing `nim.cfg`, still
      # learns a `--nimcache:` set inside `nim.cfg` and builds in the right place.
      b.addStrLit conf.nimcacheDir.string
    b.withTree "cppdefines":
      # HashSet iteration order is unspecified; sort so the artifact is
      # byte-stable across runs (nifmake keys rebuilds off content changes).
      var defs: seq[string] = @[]
      for d in conf.cppDefines: defs.add d
      sort defs
      for d in defs: b.addStrLit d
    b.withTree "searchpaths":
      # The resolved (absolute) search paths. Path-search *switches* are skipped
      # below because their raw arguments are config-dir-relative; the net effect
      # lives here instead, so a replayer with no `--path` command-line arguments
      # (the `nim ic` driver itself) still resolves imports. `nim m`/`nim nifc`
      # children also receive these as forwarded `--path` args; the dedup on
      # replay makes the overlap harmless.
      for p in conf.searchPaths:
        b.addStrLit p.string
    b.withTree "lazypaths":
      # Same for the nimble package directories (`nimblepath` in `nim.cfg`):
      # `findModule` falls back to them after `searchPaths`, so without them the
      # driver cannot resolve `import libcurl` from ~/.nimble/pkgs2.
      for p in conf.lazyPaths:
        b.addStrLit p.string
    b.withTree "nimblepaths":
      for p in conf.nimblePaths:
        b.addStrLit p.string
    b.withTree "patches":
      # `patchFile` in NimScript (`conf.moduleOverrides`) is not a switch either.
      var keys: seq[string] = @[]
      for k, _ in pairs(conf.moduleOverrides): keys.add k
      sort keys
      for k in keys:
        b.addTree "pf"
        b.addStrLit k
        b.addStrLit conf.moduleOverrides[k]
        b.endTree()
    b.withTree "probes":
      # Inputs the config files and NimScript looked at besides their own text
      # (is there a `config.nims` in that directory? what does `getEnv "X"`
      # return?). A later run re-checks them in `sourcesChanged`.
      for pr in conf.icConfigProbes:
        b.addTree "pr"
        b.addStrLit pr.kind
        b.addStrLit pr.key
        b.addStrLit (if pr.kind == "hash": fileHash(pr.key) else: pr.val)
        b.endTree()
    b.withTree "switches":
      for sw in conf.icConfigSwitches:
        b.addTree "sw"
        b.addStrLit sw.switch
        b.addStrLit sw.arg
        b.endTree()
  b.close()

proc applyIcConfig*(conf: ConfigRef; infile: string): bool =
  ## Replay the precompiled config into `conf`. Returns false (and applies
  ## nothing meaningful) when the artifact is missing or written by a compiler
  ## with an incompatible format version, so the caller can fall back to reading
  ## the config files normally.
  if not fileExists(infile): return false
  var pool = newPool()
  var tags = newTagPool()
  let
    stmtsTag = tags.registerTag("stmts")
    metaTag = tags.registerTag("meta")
    sourcesTag = tags.registerTag("sources")
    nimcacheTag = tags.registerTag("nimcache")
    cppTag = tags.registerTag("cppdefines")
    pathsTag = tags.registerTag("searchpaths")
    lazyTag = tags.registerTag("lazypaths")
    nimbleTag = tags.registerTag("nimblepaths")
    switchesTag = tags.registerTag("switches")
    swTag = tags.registerTag("sw")
    patchesTag = tags.registerTag("patches")
    pfTag = tags.registerTag("pf")
  var buf = parseFromFile(infile, 1000, pool, tags)
  var c = beginRead(buf)
  if c.kind != TagLit or c.cursorTagId != stmtsTag:
    endRead(c)
    return false
  var version = ""
  var sawMeta = false
  let info = unknownLineInfo
  c.loopInto:
    if c.kind == TagLit:
      if c.cursorTagId == metaTag:
        sawMeta = true
        c.loopInto:
          if c.kind == StrLit:
            version = strVal(c)
            inc c
          else:
            skip c
      elif c.cursorTagId == nimcacheTag:
        c.loopInto:
          if c.kind == StrLit:
            let nc = strVal(c)
            # Only when nimcache was not already pinned on the command line: a
            # `--nimcache:` argument the driver/child was launched with must win
            # over whatever `nim.cfg` recorded into the artifact.
            if nc.len > 0 and conf.nimcacheDir.isEmpty:
              conf.nimcacheDir = AbsoluteDir(nc)
            inc c
          else:
            skip c
      elif c.cursorTagId == sourcesTag:
        # The files the producer read. A replay reads none of them, but
        # `conf.configFiles` is part of the build state (`extccomp`) and of
        # the `Hint: used config file` output, which must not depend on
        # whether the config came from the artifact.
        var idx = 0
        c.loopInto:
          if c.kind == StrLit:
            # path, hash, path, hash ...
            if idx mod 2 == 0: conf.configFiles.add AbsoluteFile(strVal(c))
            inc idx
            inc c
          else:
            skip c
      elif c.cursorTagId == patchesTag:
        c.loopInto:
          if c.kind == TagLit and c.cursorTagId == pfTag:
            var parts: seq[string] = @[]
            c.loopInto:
              if c.kind == StrLit:
                parts.add strVal(c)
                inc c
              else:
                skip c
            if parts.len == 2: conf.moduleOverrides[parts[0]] = parts[1]
          else:
            skip c
      elif c.cursorTagId == cppTag:
        c.loopInto:
          if c.kind == StrLit:
            cppDefine(conf, strVal(c))
            inc c
          else:
            skip c
      elif c.cursorTagId == pathsTag:
        c.loopInto:
          if c.kind == StrLit:
            # Append preserving the serialised order (which already reflects the
            # driver's addPath insert-at-front sequence), deduping against any
            # path a child already received via a forwarded `--path` argument.
            let d = AbsoluteDir(strVal(c))
            if not conf.searchPaths.contains(d): conf.searchPaths.add d
            inc c
          else:
            skip c
      elif c.cursorTagId == lazyTag or c.cursorTagId == nimbleTag:
        let isLazy = c.cursorTagId == lazyTag
        c.loopInto:
          if c.kind == StrLit:
            let d = AbsoluteDir(strVal(c))
            if isLazy:
              if not conf.lazyPaths.contains(d): conf.lazyPaths.add d
            elif not conf.nimblePaths.contains(d): conf.nimblePaths.add d
            inc c
          else:
            skip c
      elif c.cursorTagId == switchesTag:
        c.loopInto:
          if c.kind == TagLit and c.cursorTagId == swTag:
            var sw = ""
            var arg = ""
            var idx = 0
            c.loopInto:
              if c.kind == StrLit:
                if idx == 0: sw = strVal(c)
                else: arg = strVal(c)
                inc idx
                inc c
              else:
                skip c
            processSwitch(sw, arg, passPP, info, conf)
          else:
            skip c
      else:
        skip c
    else:
      skip c
  endRead(c)
  result = sawMeta and version == IcConfigVersion

proc probeChanged(kind, key, val: string): bool =
  ## Re-ask a recorded probe; true when the answer is not the recorded one.
  case kind
  of "file": result = (if fileExists(key): "1" else: "0") != val
  of "dir": result = (if dirExists(key): "1" else: "0") != val
  of "env": result = (if existsEnv(key): getEnv(key) else: EnvAbsent) != val
  of "hash": result = fileHash(key) != val
  else: result = true # "volatile" and anything unknown: cannot be vouched for

proc checkArtifact(configFile: string; changesProcess: var bool): bool =
  ## True when the precompiled config at `configFile` is missing, malformed,
  ## written by an incompatible version, or any recorded config *source* file is
  ## newer than it (or has vanished) — i.e. the artifact must be regenerated.
  ## Mirrors nifler's `sourcesChanged`: the source list lives inside the artifact
  ## so this needs no out-of-band knowledge of which `nim.cfg`s were read.
  ## `changesProcess` is set when the config script changed the process
  ## ("process" probe: working directory, environment), which a replay cannot
  ## do for the process that replays it.
  if not fileExists(configFile): return true
  let modtime = getLastModificationTime(configFile)
  var pool = newPool()
  var tags = newTagPool()
  let
    stmtsTag = tags.registerTag("stmts")
    metaTag = tags.registerTag("meta")
    sourcesTag = tags.registerTag("sources")
    probesTag = tags.registerTag("probes")
    prTag = tags.registerTag("pr")
  var buf = parseFromFile(configFile, 1000, pool, tags)
  var c = beginRead(buf)
  if c.kind != TagLit or c.cursorTagId != stmtsTag:
    endRead(c)
    return true
  var version = ""
  var depsChanged = false
  c.loopInto:
    if c.kind == TagLit and c.cursorTagId == metaTag:
      c.loopInto:
        if c.kind == StrLit:
          version = strVal(c)
          inc c
        else:
          skip c
    elif c.kind == TagLit and c.cursorTagId == probesTag:
      c.loopInto:
        if c.kind == TagLit and c.cursorTagId == prTag:
          var parts: seq[string] = @[]
          c.loopInto:
            if c.kind == StrLit:
              parts.add strVal(c)
              inc c
            else:
              skip c
          if parts.len == 3:
            if parts[0] == "process": changesProcess = true
            if probeChanged(parts[0], parts[1], parts[2]):
              depsChanged = true
        else:
          skip c
    elif c.kind == TagLit and c.cursorTagId == sourcesTag:
      var idx = 0
      var dep = ""
      c.loopInto:
        if c.kind == StrLit:
          if idx mod 2 == 0:
            dep = strVal(c)
            # newer than the artifact: edited while it was being made, or since
            if not fileExists(dep) or getLastModificationTime(dep) >= modtime:
              depsChanged = true
          elif fileHash(dep) != strVal(c):
            # a different text under an older (or equal) time stamp: `cp -p`,
            # `tar x`, `git checkout` of an older revision
            depsChanged = true
          inc idx
          inc c
        else:
          skip c
    else:
      skip c
  endRead(c)
  result = depsChanged or version != IcConfigVersion

proc sourcesChanged*(configFile: string): bool =
  var changesProcess = false
  result = checkArtifact(configFile, changesProcess)

proc produceIcConfig*(conf: ConfigRef) =
  ## The `cmdIcConfig` command. By the time it runs, the normal pipeline has
  ## already fully parsed the `nim.cfg` chain and run `config.nims`, so the
  ## resolved config is sitting in `conf`; just serialise it to `--o`.
  let outPath = conf.icConfigOut
  if outPath.len == 0:
    rawMessage(conf, errGenerated, "icconfig: missing output path (--icConfigOut)")
    return
  createDir(parentDir(outPath))
  writeIcConfig(conf, outPath)

proc nimcacheProblem(cacheDir: string): string =
  ## Why the artifact cannot live in `cacheDir`, or "" when it can. Probed
  ## up front: a producer that dies on a read-only cache would be
  ## indistinguishable from one that died on a config error.
  result = ""
  try:
    createDir(cacheDir)
    let probe = cacheDir / ("write-probe." & $getCurrentProcessId())
    writeFile(probe, "")
    removeFile(probe)
  except OSError, IOError:
    result = "the nimcache '" & cacheDir & "' cannot be written: " &
      getCurrentExceptionMsg().replace('\n', ' ')

proc readIfThere(path: string): string =
  result = if fileExists(path): readFile(path) else: ""
  removeFile(path)

proc runProducer(args: seq[string]; stem: string): tuple[code: int, stdout, stderr: string] =
  ## Run this compiler as the config producer of a non-IC command, keeping its
  ## stdout and stderr apart: what the config printed or failed with is given
  ## back to the user on the stream it was written to.
  let outFile = stem & ".out"
  let errFile = stem & ".err"
  let command = quoteShellCommand(@[getAppFilename()] & args)
  when defined(windows):
    # `execCmd` hands the line to CreateProcess, without a shell: a `>` would
    # reach the producer as a program argument ("arguments can only be given
    # if the '--run' option is selected"). `cmd /s` strips only the outer
    # quotes, so the quoted paths inside survive.
    proc target(file: string): string = "\"" & file.replace('/', '\\') & "\""
    let code = execCmd("cmd.exe /d /s /c \"" & command & " >" & target(outFile) &
      " 2>" & target(errFile) & "\"")
  else:
    let code = execCmd(command & " >" & quoteShell(outFile) & " 2>" & quoteShell(errFile))
  result = (code, readIfThere(outFile), readIfThere(errFile))

proc wantsPrecompiledConfig*(conf: ConfigRef): bool =
  ## Whether this process, the one the user started, loads its config through
  ## the precompiled artifact instead of evaluating it. Only the compile and
  ## check commands of a project file: the other commands either have nothing to
  ## precompile (`--version`, `dump`) or run or rewrite the config themselves
  ## (`nim e`, `--eval`, standard input, a `.nims` project), where the producer
  ## would run it and the real run would then not.
  conf.precompiledConfig and conf.icConfigOut.len == 0 and
    conf.icPreparsedConfig.len == 0 and
    conf.cmd in {cmdCompileToC, cmdCompileToCpp, cmdCompileToOC, cmdCompileToJS,
                 cmdCheck} and
    conf.projectName.len > 0 and not conf.projectIsStdin and
    not conf.projectIsCmd and not conf.projectFull.string.endsWith(".nims")

proc ensureIcConfig*(conf: ConfigRef) =
  ## Driver-side (`cmdIc`). Make sure an up-to-date precompiled config exists,
  ## (re)producing it in a *separate* process when missing or stale, then point
  ## `conf.icPreparsedConfig` at it so the driver replays the very same config its
  ## `nim m`/`nim nifc` children will — perfect speed (config parsed at most once,
  ## skipped entirely when nothing changed) and consistency (one producer, every
  ## process replays its output). The artifact lives in the nimcache derived from
  ## the command line (pre-config-parse), which is the one the children are told;
  ## a `--nimcache:` set inside `nim.cfg` is recovered from the artifact itself.
  # Resolve the actual source before canonicalizing an extensionless argument.
  # The spelling without `.nim` may not exist, or may name a compiled binary.
  conf.setFromProjectName(addFileExt(conf.projectFull, NimExt).string)
  let cacheDir = getNimcacheDir(conf).string
  # The producer re-runs the ORIGINAL command (only `--icConfigOut` is added),
  # so that `getCommand()`, `-d:` and everything else a config file can look at
  # is what the real run sees. `nim ic`/`track` keep their own `icconfig`
  # command: their producer never needed to see `ic`.
  let isIc = conf.cmd in {cmdIc, cmdTrack} or isIcDriver(conf)
  if not isIc:
    # An ordinary command works without a nimcache (`nim check` writes nothing
    # there), so an unusable one must not be what makes it fail: load the
    # config the plain way and say why.
    let problem = nimcacheProblem(cacheDir)
    if problem.len > 0:
      rawMessage(conf, hintUser, "precompiled config not used: " & problem)
      return
  # Start from a clean cache when the on-disk NIF format stamp is absent or stale
  # (see `icFormatVersion`). This must happen HERE, before the config artifact is
  # produced — `commandIc` performs the same check later, but by then the artifact
  # would already live in the cache and the wipe would delete it.
  createDir(cacheDir)
  if isIc:
    let versionFile = cacheDir / "ic.version"
    let stamp = if fileExists(versionFile): readFile(versionFile) else: ""
    if stamp != icFormatVersion:
      removeDir(cacheDir)
      createDir(cacheDir)
      writeFile(versionFile, icFormatVersion)
  # Projects in the same nimcache can load different config.nims chains or
  # project-specific .cfg files. Keep their snapshots separate; the build
  # signature still compares effective settings so equivalent configs can
  # share compiled modules.
  let outPath = cacheDir / ("ic_config_" & moduleSuffix(conf.projectFull.string, []) & ".cfg.nif")
  # Re-invoke ourselves as the config producer: reuse this process's command
  # line, dropping the command argument (`ic`/`track`) in favour of `icconfig`
  # and the explicit output path. Every switch must land BEFORE the project
  # file, because anything after the project is swallowed into
  # `config.arguments` by `cmdLineRest` (and a non-empty `arguments` without
  # `--run` is a hard error). Program arguments must not reach the config
  # producer, even when they look like compiler switches. Only `nim track`
  # accepts compiler switches after the project; move those before it.
  # The producer re-reads `nim.cfg` itself.
  var pargs = @["--icConfigOut:" & outPath]
  if isIc: pargs.insert "icconfig", 0
  # The command token is dropped below, so `nim cpp --ic:on` would hand the
  # producer a C-backend config: name the backend explicitly. (`nim ic
  # --backend:cpp` already carries the switch; the duplicate is harmless.)
  if conf.backend != backendInvalid:
    pargs.add "--backend:" & $conf.backend
  var rest: seq[string] = @[]
  var droppedCmd = false
  for a in commandLineParams():
    if a.len == 0: continue
    if a[0] == '-':
      # `--run`/`-r` must not reach the producer: it only serialises the
      # resolved config, has no output binary, and `nim.nim`'s run step asserts
      # on the empty `outFile` (`nim cpp --ic:on -r foo.nim`).
      var name = ""
      var i = 1
      if i < a.len and a[i] == '-': inc i
      while i < a.len and a[i] notin {':', '='}:
        name.add a[i]
        inc i
      if normalize(name) in ["r", "run"]: continue
      pargs.add a
    elif not droppedCmd:
      droppedCmd = true  # drop the original command token (`ic`/`track`)
      if not isIc: pargs.add a # ... but a non-IC command is kept
    else:
      rest.add a
      if conf.cmd != cmdTrack: break # everything after the project is a program argument
  # Name the project the way the artifact is named: canonical, with its
  # extension. A spelling the file system cannot resolve (`src/main`, whose
  # `src/main.nim` exists) would otherwise stay as typed in the producer, and
  # the `probes` it records for `<project>.nims` and `<project>.nim.cfg` would
  # follow that spelling (`/var/...` where the others say `/private/var/...`).
  # One snapshot name must have one content.
  if rest.len > 0: rest[0] = conf.projectFull.string
  # The replay says which config files it stands for (`hintConf`); the
  # producer's own hints about them would show twice.
  if not isIc: pargs.add "--hint:Conf:off"
  for a in rest: pargs.add a
  # The config also depends on the command line: `config.nims` can read
  # `-d:` values (`const mode {.strdefine.}`) and branch on them. Remember the
  # producer's arguments next to the artifact and regenerate it whenever they
  # differ (#26628). A sidecar rather than part of the artifact, so that e.g. a
  # different `--out:` does not alter the artifact's content (and with it the
  # config signature that selects the semantic cache directory).
  let argsPath = outPath & ".args"
  # The compiler binary is part of the key too: `config.nims` reads `NimVersion`
  # and `defined(nimHasX)`, which change when the compiler is rebuilt.
  let exe = getAppFilename()
  let argsContent = pargs.join("\n") & "\n--exe:" & exe & ":" &
    $getFileSize(exe) & ":" & $getLastModificationTime(exe).toUnix &
    "\n--cwd:" & getCurrentDir() # relative paths a config file probes
  let argsChanged = not fileExists(argsPath) or readFile(argsPath) != argsContent
  if not fileExists(outPath) or argsChanged or sourcesChanged(outPath):
    createDir(cacheDir)
    let started = getTime()
    # Written beside the artifact and renamed into place: two processes that find
    # it stale at the same time (an IDE and a shell) must never see a half-written
    # file, and `argsContent` above names the final path, not this one.
    let tmpPath = outPath & "." & $getCurrentProcessId() & ".tmp"
    var spawnArgs = pargs
    for a in spawnArgs.mitems:
      if a == "--icConfigOut:" & outPath: a = "--icConfigOut:" & tmpPath
    var printed = false
    var changesProcess = false
    if isIc:
      let p = startProcess(getAppFilename(), args = spawnArgs,
                           options = {poStdErrToStdOut})
      let outp = p.outputStream.readAll()
      let code = p.waitForExit()
      p.close()
      if code != 0 or not fileExists(tmpPath):
        removeFile(tmpPath)
        rawMessage(conf, errGenerated,
          "failed to produce precompiled config (exit code " & $code & "):\n" & outp)
        return
    else:
      # The producer ran the config once, with the user's command line. What it
      # printed (`echo`, `exec`, warnings) or failed with is what the plain load
      # would have shown, so show it, on the streams it was written to, and
      # stop with its exit code on failure: loading the config again would run
      # its side effects a second time.
      let produced = runProducer(spawnArgs, tmpPath)
      if produced.code == 0 and fileExists(tmpPath):
        discard checkArtifact(tmpPath, changesProcess)
      if changesProcess:
        # The config changed this process's working directory or environment
        # (`cd`, `putEnv`): only a run of the config in the process itself
        # does that, so it is loaded the plain way below, which prints again
        # what the producer printed. The artifact is stored like any other, but
        # never stamped, and its "process" probe makes every later run stale.
        printed = true
      else:
        if produced.stdout.len > 0: stdout.write produced.stdout
        if produced.stderr.len > 0: stderr.write produced.stderr
        flushFile(stdout)
        flushFile(stderr)
        if produced.code != 0:
          removeFile(tmpPath)
          quit(produced.code)
        if not fileExists(tmpPath):
          rawMessage(conf, errGenerated, "the precompiled config producer wrote no artifact")
          return
        # A config that printed something has an effect a replay would not
        # repeat: the artifact serves this run only (no `.args` stamp to match).
        printed = produced.stdout.len > 0 or produced.stderr.len > 0
    proc publish() =
      moveFile(tmpPath, outPath)
      if printed: removeFile(argsPath)
      else: writeFile(argsPath, argsContent)
      setLastModificationTime(outPath, started)
    if isIc:
      publish()
    else:
      try:
        publish()
      except OSError, IOError:
        removeFile(tmpPath)
        rawMessage(conf, hintUser, "precompiled config not used: cannot store it in '" &
          cacheDir & "': " & getCurrentExceptionMsg().replace('\n', ' '))
        return
      if changesProcess:
        rawMessage(conf, hintUser, "precompiled config not used: a config script changes the working directory or the environment")
        return
  conf.icConfigOfPlainCommand = not isIc
  conf.icPreparsedConfig = outPath
