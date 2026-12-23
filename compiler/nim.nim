#
#
#           The Nim Compiler
#        (c) Copyright 2015 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

import std/[os, strutils, parseopt]

when defined(nimPreviewSlimSystem):
  import std/assertions

when defined(posix):
  import std / posix

when defined(windows):
  when defined(gcc):
    when defined(x86):
      {.link: "../icons/nim.res".}
    else:
      {.link: "../icons/nim_icon.o".}

  when defined(amd64) and defined(vcc):
    {.link: "../icons/nim-amd64-windows-vcc.res".}
  when defined(i386) and defined(vcc):
    {.link: "../icons/nim-i386-windows-vcc.res".}

import
  commands, options, msgs, extccomp, main, idents, lineinfos, cmdlinehelper,
  pathutils, modulegraphs

from ast2nif import registerNifAstTags
from icconfig import ensureIcConfig

from std/browsers import openDefaultBrowser
from nodejs import findNodeJs

when defined(tinyc): # == hasTinyCBackend; spelled out for the IC dep scanner
  import tccgen

when defined(profiler) or defined(memProfiler):
  {.hint: "Profiling support is turned on!".}
  import nimprof

proc nimbleLockExists(config: ConfigRef): bool =
  const nimbleLock = "nimble.lock"
  let pd = if not config.projectPath.isEmpty: config.projectPath else: AbsoluteDir(getCurrentDir())
  if optSkipParentConfigFiles notin config.globalOptions:
    for dir in parentDirs(pd.string, fromRoot=true, inclusive=false):
      if fileExists(dir / nimbleLock):
        return true
  return fileExists(pd.string / nimbleLock)

proc processCmdLine(pass: TCmdLinePass, cmd: string; config: ConfigRef) =
  var p = parseopt.initOptParser(cmd)
  var argsCount = 0

  config.commandLine.setLen 0
    # bugfix: otherwise, config.commandLine ends up duplicated

  while true:
    parseopt.next(p)
    case p.kind
    of cmdEnd: break
    of cmdLongOption, cmdShortOption:
      config.commandLine.add " "
      config.commandLine.addCmdPrefix p.kind
      config.commandLine.add p.key.quoteShell # quoteShell to be future proof
      if p.val.len > 0:
        config.commandLine.add ':'
        config.commandLine.add p.val.quoteShell

      if p.key == "": # `-` was passed to indicate main project is stdin
        p.key = "-"
        if processArgument(pass, p, argsCount, config): break
      else:
        processSwitch(pass, p, config)
    of cmdArgument:
      config.commandLine.add " "
      config.commandLine.add p.key.quoteShell
      if processArgument(pass, p, argsCount, config): break
  if pass == passCmd2:
    if {optRun, optWasNimscript} * config.globalOptions == {} and
        config.arguments.len > 0 and config.cmd notin {cmdTcc, cmdNimscript, cmdCrun}:
      rawMessage(config, errGenerated, errArgsNeedRunOption)

  if config.nimbleLockExists:
    # disable nimble path if nimble.lock is present.
    # see https://github.com/nim-lang/nimble/issues/1004
    disableNimblePath(config)

proc getNimRunExe(conf: ConfigRef): string =
  # xxx consider defining `conf.getConfigVar("nimrun.exe")` to allow users to
  # customize the binary to run the command with, e.g. for custom `nodejs` or `wine`.
  if conf.isDefined("mingw"):
    if conf.isDefined("i386"): result = "wine"
    elif conf.isDefined("amd64"): result = "wine64"
    else: result = ""
  else:
    result = ""

proc handleCmdLine(cache: IdentCache; conf: ConfigRef) =
  # NIF tag registration must not depend on module init order — the IC-built
  # compiler orders module init calls differently and the top-level
  # `registerTag` initializers then ran against a not-yet-initialized pool,
  # corrupting every written NIF (see registerNifAstTags).
  registerNifAstTags()
  let self = NimProg(
    supportsStdinFile: true,
    processCmdLine: processCmdLine
  )
  self.initDefinesProg(conf, "nim_compiler")
  if paramCount() == 0:
    writeCommandLineUsage(conf)
    return

  self.processCmdLineAndProjectPath(conf)

  # `nim ic` driver: ensure the precompiled config exists (produced by a separate
  # `nim icconfig` process, skipped when nothing changed) BEFORE config loading,
  # so `loadConfigs` replays it instead of re-parsing the `nim.cfg` chain — the
  # driver runs on the exact same config its children will. See icconfig.nim.
  when not defined(nimKochBootstrap):
    if conf.cmd in {cmdIc, cmdTrack} or isIcDriver(conf):
      ensureIcConfig(conf)

  var graph = newModuleGraph(cache, conf)
  if not self.loadConfigsAndProcessCmdLine(cache, conf, graph):
    return

  if conf.cmd == cmdCheck and optWasNimscript notin conf.globalOptions and
       conf.backend == backendInvalid:
    conf.backend = backendC

  if conf.selectedGC == gcUnselected:
    if conf.backend in {backendC, backendCpp, backendObjc} or
        (conf.cmd in cmdDocLike and conf.backend != backendJs) or
        conf.cmd in {cmdGendepend, cmdNifC, cmdIc, cmdM, cmdTrack}:
      initOrcDefines(conf)

  if conf.selectedStrings == stringSso and
      conf.selectedGC notin {gcArc, gcOrc, gcYrc, gcAtomicArc}:
    rawMessage(conf, errGenerated,
      "--strings:sso requires --mm:arc, --mm:orc, --mm:yrc, or --mm:atomicArc")

  mainCommand(graph)
  if conf.hasHint(hintGCStats): echo(GC_getStatistics())
  #echo(GC_getStatistics())
  if conf.errorCounter != 0: return
  when hasTinyCBackend:
    if conf.cmd == cmdTcc:
      tccgen.run(conf, conf.arguments)
  if optRun in conf.globalOptions:
    case conf.cmd
    of cmdBackends, cmdTcc, cmdIc:
      let output = conf.absOutFile
      let nimRunExe = getNimRunExe(conf)
      var cmdPrefix = ""
      if nimRunExe.len > 0: cmdPrefix.add nimRunExe.quoteShell
      case conf.backend
      of backendC, backendCpp, backendObjc: discard
      of backendJs:
        # D20210217T215950:here this flag is needed for node < v15.0.0, otherwise
        # tasyncjs_fail` would fail, refs https://nodejs.org/api/cli.html#cli_unhandled_rejections_mode
        if cmdPrefix.len == 0:
          let nodejs = findNodeJs()
          if nodejs.len == 0:
            rawMessage(conf, errGenerated, "NodeJS not found in PATH; please install it first, see https://nodejs.org/en/download")
          cmdPrefix = nodejs.quoteShell
        cmdPrefix.add " --unhandled-rejections=strict"
      else: raiseAssert $conf.backend
      if cmdPrefix.len > 0: cmdPrefix.add " "
        # without the `cmdPrefix.len > 0` check, on windows you'd get a cryptic:
        # `The parameter is incorrect`
      let cmd = cmdPrefix & output.quoteShell & ' ' & conf.arguments
      when defined(posix):
        # Replace ourselves with the compiled program instead of forking:
        # the compiler's module graph otherwise stays resident for the
        # whole run, needlessly raising the child's memory footprint
        # (observed: large links abort under `nim r` on Android but not
        # standalone). `exec` makes the shell replace itself too, so the
        # program inherits our pid directly; fall through to the forked
        # path only if exec itself fails.
        block:
          let fullCmd = cmd.strip(leading=false, trailing=true)
          rawMessage(conf, hintExecuting, fullCmd)
          let shellCmd = cstring("exec " & fullCmd)
          var argv: seq[cstring] = @["sh", "-c", shellCmd, nil]
          discard posix.execvp("sh", cast[cstringArray](addr argv[0]))
      when defined(posix):
        execExternalProgram(conf, cmd.strip(leading=false,trailing=true))
      else:
        # No process replacement on Windows: spawn and wait, but propagate
        # the program's own exit code instead of masking it behind the
        # generic failure message (which is still printed for nonzero).
        let fullCmd = cmd.strip(leading=false, trailing=true)
        rawMessage(conf, hintExecuting, fullCmd)
        let code = execShellCmd(fullCmd)
        if code != 0:
          rawMessage(conf, errGenerated,
                     "execution of an external program failed: '$1'" % fullCmd)
        quit(code)
    of cmdDocLike, cmdRst2html, cmdRst2tex, cmdMd2html, cmdMd2tex: # bugfix(cmdRst2tex was missing)
      if conf.arguments.len > 0:
        # reserved for future use
        rawMessage(conf, errGenerated, "'$1 cannot handle arguments" % [$conf.cmd])
      openDefaultBrowser($conf.absOutFile)
    else:
      # support as needed
      rawMessage(conf, errGenerated, "'$1 cannot handle --run" % [$conf.cmd])

when declared(GC_setMaxPause):
  GC_setMaxPause 2_000

when compileOption("gc", "refc"):
  # the new correct mark&sweet collector is too slow :-/
  GC_disableMarkAndSweep()

when not defined(selftest):
  let conf = newConfigRef()
  handleCmdLine(newIdentCache(), conf)
  when declared(GC_setMaxPause):
    echo GC_getStatistics()
  msgQuit(int8(conf.errorCounter > 0))
