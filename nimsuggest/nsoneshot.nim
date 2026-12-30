#
#
#           The Nim Compiler
#        (c) Copyright 2026 Nim contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## nimsuggest2's one-shot (`nimsuggest2 --one-shot`): answers one command of
## nimsuggest's protocol v4 and exits.

import compiler/renderer
import compiler/wordrecg
import std/[strformat, algorithm, tables, times, sets, strutils, os, osproc,
  parseopt, parseutils, sequtils]

when not defined(nimcore):
  {.error: "nimcore MUST be defined for Nim's core tooling".}

import compiler / [options, commands, modules, msgs, pipelines, sigmatch, ast, idents,
  modulegraphs, prefixmatches, lineinfos, cmdlinehelper, pathutils, condsyms,
  syntaxes, suggestsymdb, lexer, ast2nif, idetools, icconfig, icmodnames, sighashes]
import procmonitor

const HighestSuggestProtocolVersion = 4
const Usage = """
Nimsuggest2 - nimsuggest answering every command from the NIFs `nim ns` builds
Usage:
  nimsuggest2 [options] projectfile.nim [projectfile.nim ...]

Options:
  --autobind              automatically binds into a free port
  --port:PORT             port
  --address:HOST          binds to that address, by default 127.0.0.1
  --clientProcessId:PID   shutdown nimsuggest2 in case this process dies
  --one-shot              answer the command read from stdin and exit
  --debug                 enable debug output
  --log                   enable verbose logging to nimsuggest.log file
  --info:X                information
    --info:nimVer           return the Nim compiler version that nimsuggest2 uses internally
    --info:protocolVer      return the newest protocol version that is supported
    --info:capabilities     return the capabilities supported by nimsuggest2
  --maxresults:N          limit the number of suggestions to N
  --parallelBuild:N       build the NIFs with at most N jobs, like `nim ic`

In addition, all command line options of Nim that do not affect code generation
are supported.
"""

var
  gLogging = defined(logging)
  gRoot = InvalidFileIdx # the module a one-shot command compiles
  gProjects: seq[string] # the project files on the command line; the first is the main one
  gProject = "" # the project answering the query (see `queryProject`)
  gCacheDir = "" # the nimcache every project is built into
  gNsModules: HashSet[string] # the project's modules, as `nim ns` reported them
  gNsIncluders: Table[string, string] # included file -> the module including it
  gParallelBuild = "" # `--parallelBuild`'s value, passed on to `nim ns`
  gProjectsRead = false # the project files were taken from the command line;
                        # it is processed again for each project's config

proc myLog(s: string) =
  if gLogging: log(s)

const
  seps = {':', ';', ' ', '\t'}
  Help = "usage: sug|con|def|use|dus|chk|highlight|outline2|known|project file.nim[;dirtyfile.nim]:line:col\n" &
         "type 'quit' to quit"
  Capabilities = ["con", "unknownFile", "outline2"]

proc parseQuoted(cmd: string; outp: var string; start: int): int =
  var i = start
  i += skipWhitespace(cmd, i)
  if i < cmd.len and cmd[i] == '"':
    i += parseUntil(cmd, outp, '"', i+1)+2
  else:
    i += parseUntil(cmd, outp, seps, i)
  result = i

template benchmark(benchmarkName: untyped, code: untyped) =
  block:
    myLog "Started [" & benchmarkName & "]..."
    let t0 = epochTime()
    code
    let elapsed = epochTime() - t0
    let elapsedStr = elapsed.formatFloat(format = ffDecimal, precision = 3)
    myLog "CPU Time [" & benchmarkName & "] " & elapsedStr & "s"

proc compileRoot(graph: ModuleGraph) =
  ## A root with a fresh NIF is loaded from it first, so that compiling it from
  ## source reuses the instances it brings.
  if not graph.icNifIsStale(gRoot):
    benchmark "Load":
      graph.compilePipelineProject(gRoot)
    graph.markDirty gRoot
  graph.icNoteFromSource(gRoot)
  benchmark "Compilation":
    graph.compilePipelineProject(gRoot)

func deduplicateSymInfoPair[SymInfoPair](xs: seq[SymInfoPair]): seq[SymInfoPair] =
  result = newSeqOfCap[SymInfoPair](xs.len)
  for itm in xs.reversed:
    var found = false
    for res in result:
      if res.info.exactEquals(itm.info):
        found = true
        break
    if not found:
      result.add(itm)
  result.reverse()

func deduplicateSymInfoPair(xs: SuggestFileSymbolDatabase, isGenericInstance: bool): SuggestFileSymbolDatabase =
  result = SuggestFileSymbolDatabase(
    lineInfo: newSeqOfCap[TinyLineInfo](xs.lineInfo.len),
    sym: newSeqOfCap[PSym](xs.sym.len),
    isDecl: newPackedBoolArray(),
    caughtExceptions: newSeqOfCap[seq[PType]](xs.caughtExceptions.len),
    caughtExceptionsSet: newPackedBoolArray(),
    isGenericInstance: newPackedBoolArray(),
    fileIndex: xs.fileIndex,
    trackCaughtExceptions: xs.trackCaughtExceptions,
    isSorted: false
  )
  var i = xs.lineInfo.high
  while i >= 0:
    let itm = xs.lineInfo[i]
    var found = false
    for res in result.lineInfo:
      if res.exactEquals(itm):
        found = true
        break
    if not found:
      let q = xs.getSymInfoPair(i)
      if q.isGenericInstance == isGenericInstance:
        result.add(q)
    dec i
  result.reverse()

proc findSymData(graph: ModuleGraph, trackPos: TLineInfo): ref SymInfoPair =
  result = nil
  let db = graph.fileSymbols(trackPos.fileIndex).deduplicateSymInfoPair(false)
  doAssert(db.fileIndex == trackPos.fileIndex)
  for i in db.lineInfo.low..db.lineInfo.high:
    if isTracked(db.lineInfo[i], TinyLineInfo(line: trackPos.line, col: trackPos.col), db.sym[i].name.s.len):
      var res = db.getSymInfoPair(i)
      new(result)
      result[] = res
      break

func isInRange(current, startPos, endPos: TinyLineInfo, tokenLen: int): bool =
  result =
    (current.line > startPos.line or (current.line == startPos.line and current.col>=startPos.col)) and
    (current.line < endPos.line or (current.line == endPos.line and current.col <= endPos.col))

proc findSymDataInRange(graph: ModuleGraph, startPos, endPos: TLineInfo): seq[SymInfoPair] =
  result = newSeq[SymInfoPair]()
  let db = graph.fileSymbols(startPos.fileIndex).deduplicateSymInfoPair(false)
  for i in db.lineInfo.low..db.lineInfo.high:
    if isInRange(db.lineInfo[i], TinyLineInfo(line: startPos.line, col: startPos.col), TinyLineInfo(line: endPos.line, col: endPos.col), db.sym[i].name.s.len):
      result.add(db.getSymInfoPair(i))

proc symbolEqual(left, right: PSym): bool =
  return left.info.exactEquals(right.info) and left.name == right.name

proc findSymDataAll(graph: ModuleGraph, trackPos: TLineInfo): seq[SymInfoPair] =
  ## The symbol `findSymData` picks at `trackPos`, followed by every *other*
  ## routine overload of the same name recorded at that exact position.
  result = @[]
  let primary = graph.findSymData(trackPos)
  if primary.isNil: return
  result.add primary[]
  if primary.sym.kind notin routineKinds: return
  let db = graph.fileSymbols(trackPos.fileIndex)
  for i in db.lineInfo.low..db.lineInfo.high:
    let s = db.getSymInfoPair(i)
    if s.sym.kind in routineKinds and not s.isGenericInstance and
        s.info.exactEquals(primary.info) and s.sym.name.id == primary.sym.name.id and
        not result.anyIt(it.sym.symbolEqual(s.sym)):
      result.add s

proc identInRoutineBody(n: PNode, trackPos: TLineInfo, inRoutine = false): bool =
  if n.isNil: return false
  case n.kind
  of nkIdent:
    inRoutine and isTracked(n.info, trackPos, n.ident.s.len)
  of routineDefs:
    n.info.line <= trackPos.line and trackPos.line <= n.endInfo.line and
      identInRoutineBody(n[bodyPos], trackPos, inRoutine = true)
  else:
    for i in 0 ..< safeLen(n):
      if identInRoutineBody(n[i], trackPos, inRoutine): return true
    false

proc findSymDataWithFallback(graph: ModuleGraph; fileIndex: FileIndex;
                             line, col: int): seq[SymInfoPair] =
  ## Inside a generic body that is never instantiated the symbol database has
  ## nothing: then the root is compiled again with the cursor tracked (see
  ## `semIdeForTemplateOrGeneric`), keeping only the results at the cursor.
  let conf = graph.config
  let trackPos = newLineInfo(fileIndex, line, col)
  result = graph.findSymDataAll(trackPos)
  if result.len > 0 or
      not identInRoutineBody(parseFile(fileIndex, graph.cache, conf), trackPos):
    return
  myLog fmt "Symbol lookup at {conf $ trackPos} failed; recompiling with the cursor tracked"
  let savedSymbols = graph.suggestSymbols
  let ideCmd = conf.ideCmd
  conf.ideCmd = ideNone
  conf.m.trackPos = trackPos
  conf.m.trackPosAttached = false
  graph.markDirty gRoot
  graph.compileRoot()
  result = graph.findSymDataAll(trackPos)
  conf.ideCmd = ideCmd
  conf.m.trackPos = TLineInfo(fileIndex: trackPosInvalidFileIdx)
  graph.suggestSymbols = savedSymbols
  for s in result:
    graph.suggestSymbols.add(s, false)
proc suggestResult(graph: ModuleGraph, sym: PSym, info: TLineInfo,
                   defaultSection = ideNone, endLine: uint16 = 0, endCol = 0) =
  let section = if defaultSection != ideNone:
                  defaultSection
                elif sym.info.exactEquals(info):
                  ideDef
                else:
                  ideUse
  let suggest = symToSuggest(graph, sym, isLocal=false, section,
                             info, 100, PrefixMatch.None, false, 0,
                             endLine = endLine, endCol = endCol)
  suggestResult(graph.config, suggest)

proc suggestInlayHintResultType(graph: ModuleGraph, sym: PSym, info: TLineInfo,
                   defaultSection = ideNone, endLine: uint16 = 0, endCol = 0) =
  let section = if defaultSection != ideNone:
                  defaultSection
                elif sym.info.exactEquals(info):
                  ideDef
                else:
                  ideUse
  var suggestDef = symToSuggest(graph, sym, isLocal=false, section,
                                info, 100, PrefixMatch.None, false, 0, true,
                                endLine = endLine, endCol = endCol)
  suggestDef.inlayHintInfo = suggestToSuggestInlayTypeHint(suggestDef)
  suggestDef.section = ideInlayHints
  if sym.kind == skForVar:
    suggestDef.inlayHintInfo.allowInsert = false
  suggestResult(graph.config, suggestDef)

const
  searchableSymKinds = {skField, skEnumField, skIterator, skMethod, skFunc, skProc, skConverter, skTemplate}


proc calculateExpandRange(n: PNode, info: TLineInfo): TLineInfo =
  if ((n.kind in {nkFuncDef, nkProcDef, nkIteratorDef, nkTemplateDef, nkMethodDef, nkConverterDef} and
          n.info.exactEquals(info)) or
         (n.kind in {nkCall, nkCommand} and n[0].info.exactEquals(info))):
    result = n.endInfo
  else:
    for child in n:
      result = child.calculateExpandRange(info)
      if result != unknownLineInfo:
        return result
    result = unknownLineInfo

proc outline2Kind(n: PNode): TSymKind =
  case n.kind
  of nkProcDef: skProc
  of nkFuncDef: skFunc
  of nkMethodDef: skMethod
  of nkIteratorDef: skIterator
  of nkConverterDef: skConverter
  of nkTemplateDef: skTemplate
  of nkMacroDef: skMacro
  of nkTypeDef: skType
  of nkConstDef: skConst
  else: skUnknown

proc outline2NameNode(n: PNode): PNode =
  case n.kind
  of nkPostfix: outline2NameNode(n[1])
  of nkPragmaExpr: outline2NameNode(n[0])
  of nkIdent, nkSym, nkAccQuoted: n
  else: nil

proc outline2Name(n: PNode): string =
  case n.kind
  of nkIdent: n.ident.s
  of nkSym: n.sym.name.s
  of nkAccQuoted:
    var name = ""
    for x in n:
      if x.kind in nkLiterals - nkFloatLiterals: name.add x.renderTree
      else: name.add outline2Name(x)
    name
  else: ""

proc outline2Result(graph: ModuleGraph; kind: TSymKind; nameNode: PNode;
                    endInfo: TLineInfo; module: string; owners: seq[string]) =
  let name = graph.cache.getIdent(outline2Name(nameNode))
  if name.s.len == 0: return
  let info = nameNode.info
  var suggest = Suggest(section: ideOutline, symkind: byte kind, quality: 100,
    name: addr name.s, filePath: toFullPath(graph.config, info),
    line: toLinenumber(info), column: toColumn(info), tokenLen: name.s.len,
    version: graph.config.suggestVersion, endLine: endInfo.line, endCol: endInfo.col)
  if optIdeTerse notin graph.config.globalOptions:
    case owners.len
    of 0: suggest.qualifiedPath = @[module]
    of 1: suggest.qualifiedPath = @[module, owners[0]]
    else: suggest.qualifiedPath = owners[^2 .. ^1]
    if name.s[0] in OpChars + {'[', '{', '('} or name.id in ord(wAddr)..ord(wYield):
      suggest.qualifiedPath.add('`' & name.s & '`')
    else:
      suggest.qualifiedPath.add(name.s)
  suggestResult(graph.config, suggest)

proc outline2(graph: ModuleGraph; n: PNode; module: string; owners: var seq[string];
              inRoutine: bool) =
  case n.kind
  of nkFormalParams:
    discard
  of routineDefs, nkTypeDef, nkConstDef:
    let kind = outline2Kind(n)
    let nameNode = outline2NameNode(n[0])
    if nameNode != nil and (not inRoutine or
        kind in {skProc, skMethod, skIterator, skTemplate, skType}):
      graph.outline2Result(kind, nameNode, n.endInfo, module, owners)
    owners.add(if nameNode != nil: outline2Name(nameNode) else: "")
    for child in n:
      graph.outline2(child, module, owners, inRoutine or n.kind in routineDefs)
    owners.setLen(owners.len - 1)
  of nkEnumTy:
    for i in 1 ..< n.len:
      let field = if n[i].kind == nkEnumFieldDef: n[i][0] else: n[i]
      let nameNode = outline2NameNode(field)
      if nameNode != nil:
        graph.outline2Result(skEnumField, nameNode, nameNode.endInfo, module, owners)
  else:
    for child in n:
      graph.outline2(child, module, owners, inRoutine or n.kind in {nkLambda, nkDo})

proc useNsReport(graph: ModuleGraph; output: string) =
  let conf = graph.config
  var module = ""
  for line in output.splitLines:
    if line.startsWith("icsemdir:"):
      conf.icSemDir = AbsoluteDir(line.substr("icsemdir:".len))
    elif line.startsWith("icmodule:"):
      module = line.substr("icmodule:".len)
      graph.icVerify(module)
      gNsModules.incl module
    elif line.startsWith("icfailed:"):
      module = line.substr("icfailed:".len)
      gNsModules.incl module
    elif line.startsWith("icdeferred:"):
      module = line.substr("icdeferred:".len)
      gNsModules.incl module
    elif line.startsWith("icinclude:"):
      gNsIncluders[line.substr("icinclude:".len)] = module

proc nsReport(conf: ConfigRef): string =
  ## Where `nim ns` leaves its report (see `useNsReport`).
  getNimcacheDir(conf).string / nsReportName(conf.projectFull.string)

iterator reportedFiles(report: string): string =
  ## The modules and include files `nim ns` read
  for line in readFile(report).splitLines:
    let i = line.find(':')
    if i > 0 and line.substr(0, i) in ["icmodule:", "icfailed:", "icdeferred:", "icinclude:"]:
      yield line.substr(i + 1)

proc changedSince(report: string): bool =
  ## Whether a module or include file `nim ns` read was saved after that run
  ## started, which is the report's modification time.
  result = false
  let seen = getLastModificationTime(report)
  for f in reportedFiles(report):
    if fileExists(f) and getLastModificationTime(f) > seen: return true

proc reaches(report, file: string): bool =
  ## Whether `nim ns` built `file`, or a module including it, for the project
  ## of `report`.
  result = false
  if fileExists(report):
    for f in reportedFiles(report):
      if f == file: return true

proc nsRoots(report: string): seq[string] =
  ## The modules besides the project `nim ns` built as roots (`--nsRoot`).
  ## For unknown files support.
  result = @[]
  if fileExists(report):
    for line in readFile(report).splitLines:
      if line.startsWith("icroot:"): result.add line.substr("icroot:".len)

proc runNimNs(cache, project: string; roots: seq[string]) =
  ## Brings the NIFs of `project` and of `roots` and its report up to date
  ## with `nim ns`, which builds them with `project`'s own config into
  ## `cache`. Modules that fail to compile there are compiled from source by
  ## the queries; not being able to run `nim ns` is an error.
  let nim = getAppDir() / addFileExt("nim", ExeExt)
  var args = @[nim, "ns", "--define:nimsuggest", "--nimcache:" & cache]
  for root in roots: args.add "--nsRoot:" & root
  if gParallelBuild.len > 0: args.add "--parallelBuild:" & gParallelBuild
  let cmd = quoteShellCommand(args & project)
  template fail(msg: string) =
    stderr.writeLine "nimsuggest2: nim ns: " & msg
    quit 1
  var output = ""
  var exitCode = -1
  benchmark "nim ns":
    try:
      (output, exitCode) = execCmdEx(cmd)
    except OSError as e:
      fail "cannot run " & cmd & ": " & e.msg
  myLog "nim ns: " & cmd & " exit code: " & $exitCode
  if exitCode != 0: myLog output
  let format = cache / "ic.version"
  if not fileExists(format) or readFile(format) != icFormatVersion:
    fail nim & " writes NIFs in another format than nimsuggest2 reads (" &
      icFormatVersion & "): is it from the same build?\n" & output
  if not fileExists(cache / nsReportName(project)):
    fail cmd & " wrote no report: is " & nim &
      " from the same build as nimsuggest2?\n" & output

proc isStale(report: string): bool =
  ## Whether `nim ns` must run again for the project of `report`: there is
  ## no report, a file it read changed since, or its config changed.
  if not fileExists(report) or changedSince(report): return true
  for line in readFile(report).splitLines:
    if line.startsWith("icconfig:") and line.len > "icconfig:".len:
      return sourcesChanged(line.substr("icconfig:".len))
  false

proc otherProjectsOccurrences(conf: ConfigRef; name: string): seq[TLineInfo] =
  ## Where `name` is used in the modules that only the other projects build,
  ## read from their NIFs. A symbol has the same NIF name in every project.
  ## Stale projects are built again first.
  result = @[]
  var seen = gNsModules
  for project in gProjects:
    if project == gProject: continue
    let report = gCacheDir / nsReportName(project)
    if isStale(report): runNimNs(gCacheDir, project, nsRoots(report))
    var semDir = ""
    for line in readFile(report).splitLines:
      if line.startsWith("icsemdir:"):
        semDir = line.substr("icsemdir:".len)
      elif line.startsWith("icmodule:"):
        let module = line.substr("icmodule:".len)
        if semDir.len > 0 and not seen.containsOrIncl(module):
          result.add ideOccurrences(conf,
            semDir / moduleSuffix(module, []) & ".s.bif", name)

type Query = object
  opc: string
  cmd: IdeCmd
  file, dirty: string
  line, col: int
  tag: string

proc parseQuery(cmd: string; conf: ConfigRef): Query =
  ## Parses a command like nimsuggest's `execCmd` does; `cmd` is `ideNone`
  ## for an unknown command.
  result = Query(col: -1)
  var i = parseIdent(cmd, result.opc, 0)
  result.opc = result.opc.normalize
  result.cmd =
    case result.opc
    of "sug": ideSug
    of "con": ideCon
    of "def": ideDef
    of "use": ideUse
    of "dus": ideDus
    of "chk": ideChk
    of "highlight": ideHighlight
    of "known": ideKnown
    of "project": ideProject
    of "changed": ideChanged
    of "globalsymbols": ideGlobalSymbols
    of "declaration": ideDeclaration
    of "expand": ideExpand
    of "chkfile": ideChkFile
    of "recompile": ideRecompile
    of "type": ideType
    of "inlayhints": ideInlayHints
    of "outline2": ideOutline2
    else: ideNone
  i += skipWhitespace(cmd, i)
  if i < cmd.len and cmd[i] in {'0'..'9'}:
    result.file = string conf.projectFull
  else:
    i = parseQuoted(cmd, result.file, i)
    if i < cmd.len and cmd[i] == ';':
      i = parseQuoted(cmd, result.dirty, i+1)
    i += skipWhile(cmd, seps, i)
  i += parseInt(cmd, result.line, i)
  i += skipWhile(cmd, seps, i)
  i += parseInt(cmd, result.col, i)
  result.tag = substr(cmd, i)

const SourceIdentChars = IdentChars + {'\x80'..'\xFF'}

proc sourceLine(src: var Table[FileIndex, seq[string]]; conf: ConfigRef;
                fileIdx: FileIndex; line: int): string =
  if fileIdx notin src:
    src[fileIdx] =
      try: readFile(toFullPathConsiderDirty(conf, fileIdx).string).splitLines
      except IOError: @[]
  let lines = src[fileIdx]
  result = if line in 1..lines.len: lines[line - 1] else: ""

proc identAround(text: string; col: int): tuple[ident: string, start: int] =
  ## The identifier of `text` that `col` is in.
  if col < 0 or col >= text.len or text[col] notin SourceIdentChars: return ("", col)
  var a = col
  while a > 0 and text[a - 1] in SourceIdentChars: dec a
  var b = col
  while b < text.len and text[b] in SourceIdentChars: inc b
  result = (text.substr(a, b - 1), a)

proc writtenAt(src: var Table[FileIndex, seq[string]]; conf: ConfigRef;
               info: TLineInfo; ident: string): bool =
  ## Whether the source has `ident` at `info`. Code a macro or a generic
  ## produces has the positions of its own source, so a use in it can be at a
  ## `quote do:` or a `fieldPairs` loop variable, where a rename must not edit.
  let text = src.sourceLine(conf, info.fileIndex, info.line.int)
  var col = info.col.int
  if col in 0..<text.len and text[col] == '`': inc col
  if ident.len > 0 and ident[0] in SourceIdentChars:
    let (id, start) = identAround(text, col)
    result = start == col and cmpIgnoreStyle(id, ident) == 0
  else:
    result = col >= 0 and text.continuesWith(ident, col)

proc cmpPosition(conf: ConfigRef; a, b: TLineInfo): int =
  ## By file path, then line and column
  result = cmp(toFullPath(conf, a.fileIndex), toFullPath(conf, b.fileIndex))
  if result == 0: result = cmp((a.line, a.col), (b.line, b.col))

proc symAtPos(graph: ModuleGraph; n: PNode; target: TLineInfo; ident: string): PSym =
  ## The symbol named `ident` that `n` has at `target`.
  result = nil
  if n == nil: return
  if n.kind == nkSym:
    if n.info.fileIndex == target.fileIndex and n.info.line == target.line and
        n.info.col <= target.col and target.col <= n.info.col + ident.len and
        cmpIgnoreStyle(n.sym.name.s, ident) == 0:
      result = n.sym
    return
  if nfLazyBody in n.flags and forceLazyBodyHook != nil: forceLazyBodyHook(n)
  for i in 0..<n.safeLen:
    result = graph.symAtPos(n[i], target, ident)
    if result != nil: return

proc sameField(conf: ConfigRef; a, b: PSym): bool =
  ## Whether `a` and `b` are the same object field. The root module is
  ## compiled from source, so its own fields are other symbols than the ones
  ## loaded from its NIF: those are compared by their type's name.
  a == b or (a.name.id == b.name.id and a.position == b.position and
    a.owner != nil and b.owner != nil and a.owner.kind == skType and
    b.owner.kind == skType and globalName(a.owner, conf) == globalName(b.owner, conf))

proc fieldUses(graph: ModuleGraph; field: PSym; skipNif: string): seq[TLineInfo] =
  ## Where the project's modules except `skipNif` use the object field
  ## `field`, and its definition. Its NIF name is shared by the same-named
  ## field at that position of every type, so each use is checked by loading
  ## the routine it is in; a use outside any routine is left out.
  let conf = graph.config
  result = @[field.info]
  let name = fieldNifName(field)
  for m in gNsModules:
    let nif = toNifFilename(conf, fileInfoIdx(conf, AbsoluteFile m))
    if nif == skipNif: continue
    for occ in ideUsesInRoutines(conf, nif, name):
      for r in occ.routines:
        let owner = resolveHookSym(ast.program, r)
        if owner != nil and owner.kind in routineKinds:
          let s = graph.symAtPos(owner.ast, occ.info, field.name.s)
          if s != nil:
            if sameField(conf, s, field): result.add occ.info
            break

proc nifOccurrences(conf: ConfigRef; name, skipNif: string): seq[TLineInfo] =
  ## Where `name` is used, read from the NIFs of every module of every project
  ## except `skipNif`.
  result = @[]
  for m in gNsModules:
    let nif = toNifFilename(conf, fileInfoIdx(conf, AbsoluteFile m))
    if nif != skipNif: result.add ideOccurrences(conf, nif, name)
  result.add otherProjectsOccurrences(conf, name)

proc nifNameOf(graph: ModuleGraph; s: PSym): string =
  ## The name the NIFs of the other modules give `s`. A module compiled from
  ## source numbers its symbols (`foo.1`) in the order of the source it was
  ## compiled from, which need not be the one its NIF was written from (an
  ## unsaved buffer or a stale NIF that adds or moves an overload): then it is
  ## the name of the symbol of its NIF with the same name, kind and
  ## signature (`sigHash`). Empty when there is no such symbol, or several.
  let conf = graph.config
  result = globalName(s, conf)
  let module = FileIndex(s.itemId.module)
  if s.owner == nil or s.owner.kind != skModule or not graph.icNifIsStale(module):
    return
  let sig = sigHash(s, conf)
  var match: PSym = nil
  for nifSym in nifSymsNamed(ast.program, module, s.name.s):
    if nifSym.kind == s.kind and sigHash(nifSym, conf) == sig:
      if match != nil: return ""
      match = nifSym
  result = if match == nil: "" else: globalName(match, conf)

proc answerFromNif(graph: ModuleGraph; q: Query): bool =
  ## Answers `highlight`, `def`, `use` and `dus` about a saved file whose NIF
  ## is fresh from the NIFs, without compiling or loading the import closure:
  ## the loader opens the NIFs the symbols need. False when they cannot.
  ## A field's NIF name is only its name and position, so a `highlight` of one
  ## also lists the same-named field at that position of another type.
  let conf = graph.config
  let cmd = q.cmd
  if cmd notin {ideHighlight, ideDef, ideUse, ideDus} or q.dirty.len > 0 or
      graph.icNifIsStale(gRoot):
    return false
  var src = initTable[FileIndex, seq[string]]()
  let fileIdx = fileInfoIdx(conf, AbsoluteFile q.file)
  let ident = identAround(src.sourceLine(conf, fileIdx, q.line), q.col).ident
  if ident.len == 0: return false
  let target = newLineInfo(fileIdx, q.line, q.col)
  let bif = toNifFilename(conf, gRoot)
  let at = ideSymAt(conf, bif, target, ident)
  if at.name.len == 0 or (cmd in {ideUse, ideDus} and isFieldNifName(at.name)):
    return false
  var sym = resolveHookSym(ast.program, at.name)
  if sym == nil:
    for r in at.routines:
      let owner = resolveHookSym(ast.program, r)
      if owner != nil and owner.kind in routineKinds:
        sym = graph.symAtPos(owner.ast, target, ident)
        if sym != nil: break
  if sym == nil or cmpIgnoreStyle(sym.name.s, ident) != 0: return false
  myLog fmt "answering {q.opc} from NIF: {at.name}"

  var infos = @[sym.info]
  if cmd != ideDef:
    infos.add ideOccurrences(conf, bif, at.name)
  if cmd in {ideUse, ideDus}:
    for m in gNsModules:
      let other = toNifFilename(conf, fileInfoIdx(conf, AbsoluteFile m))
      if other != bif: infos.add ideOccurrences(conf, other, at.name)
    infos.add otherProjectsOccurrences(conf, at.name)
  var found: seq[TLineInfo] = @[]
  for info in infos:
    if cmd == ideHighlight and info.fileIndex != fileIdx: continue
    if src.writtenAt(conf, info, sym.name.s) and not found.anyIt(it.exactEquals(info)):
      found.add info
  if found.len == 0: return false
  found.sort(proc (a, b: TLineInfo): int = cmpPosition(conf, a, b))
  conf.ideCmd = cmd
  for info in found:
    graph.suggestResult(sym, info)
  result = true

proc isKnown(graph: ModuleGraph; fileIdx: FileIndex): bool =
  ## Whether `nim ns` built `fileIdx`, or a module including it.
  let path = toFullPath(graph.config, fileIdx)
  path in gNsModules or path in gNsIncluders or graph.inclToMod.hasKey(fileIdx)

proc registerIncluder(graph: ModuleGraph; fileIdx: FileIndex) =
  ## Registers the module `nim ns` reported as including `fileIdx`, if any.
  let conf = graph.config
  let includer = gNsIncluders.getOrDefault(toFullPath(conf, fileIdx))
  if includer.len > 0:
    graph.addIncludeDep(fileInfoIdx(conf, AbsoluteFile includer), fileIdx)

proc moduleOf(graph: ModuleGraph; file: string): FileIndex =
  ## `file`, or the module including it.
  let conf = graph.config
  let fileIdx = fileInfoIdx(conf, AbsoluteFile file)
  if not graph.isIcVerified(toFullPath(conf, fileIdx)) and
      graph.needsIncludeScan(fileIdx):
    graph.registerIncluder(fileIdx)
  result = if graph.inclToMod.hasKey(fileIdx): graph.parentModule(fileIdx) else: fileIdx

proc queryRoot(graph: ModuleGraph; q: Query): FileIndex =
  ## The module a command compiles: the project's main file for the commands
  ## about the whole project (`chk`, `globalSymbols`, `recompile`) or when it
  ## names no file; otherwise the file it names or the module including it.
  if q.cmd in {ideChk, ideGlobalSymbols, ideRecompile} or q.file.len == 0:
    result = fileInfoIdx(graph.config, graph.config.projectFull)
  else:
    result = graph.moduleOf(q.file)

proc processCmdLine(pass: TCmdLinePass, cmd: string; conf: ConfigRef) =
  var p = parseopt.initOptParser(cmd)
  while true:
    parseopt.next(p)
    case p.kind
    of cmdEnd: break
    of cmdLongOption, cmdShortOption:
      case p.key.normalize
      of "help", "h":
        stdout.writeLine(Usage)
        quit()
      of "one-shot", "autobind", "port", "address", "clientprocessid",
          "v1", "v2", "v3", "v4":
        discard
      of "debug": incl(conf.globalOptions, optIdeDebug)
      of "info":
        case p.val.normalize
        of "protocolver":
          stdout.writeLine(HighestSuggestProtocolVersion)
          quit 0
        of "nimver":
          stdout.writeLine(system.NimVersion)
          quit 0
        of "capabilities":
          stdout.writeLine(Capabilities.join(" "))
          quit 0
        else:
          processSwitch(pass, p, conf)
      of "log": gLogging = true
      of "maxresults":
        conf.suggestMaxResults = parseInt(p.val)
      of "parallelbuild":
        processSwitch(pass, p, conf)
        gParallelBuild = p.val
      else: processSwitch(pass, p, conf)
    of cmdArgument:
      if pass == passCmd1 and not gProjectsRead:
        let a = unixToNativePath(p.key)
        var project = a
        if dirExists(a) and not fileExists(a.addFileExt("nim")):
          project = findProjectNimFile(conf, a)
          if project.len == 0: project = a
        gProjects.add project
        if gProjects.len == 1: conf.projectName = project

proc queryProject(conf: ConfigRef; q: Query; cache: string): string =
  ## Picks the project whose config is used to answer the query:
  ## - the first project that imports or includes the queried file;
  ## - otherwise, the project closest to the file, ie: in the same folder or the nearest parent folder;
  ## - otherwise, or when the query names no file, the main project.
  result = gProjects[0]
  if q.cmd in {ideGlobalSymbols, ideRecompile} or q.file.len == 0: return
  let file =
    try: canonicalizePath(conf, AbsoluteFile q.file).string
    except OSError: return
  for project in gProjects:
    if reaches(cache / nsReportName(project), file): return project
  var depth = -1
  for project in gProjects:
    let dir = project.parentDir
    if dir.len > depth and file.isRelativeTo(dir):
      result = project
      depth = dir.len

iterator sortedErrors(graph: ModuleGraph): Suggest =
  ## `suggestErrors` file by file, in file-index order, with the messages of no
  ## file (the `Processing` hints) last: the table's own order depends on the
  ## file indexes, which differ between machines.
  proc order(f: FileIndex): int = (if f.int < 0: high(int) else: f.int)
  var files = toSeq(graph.suggestErrors.keys)
  files.sort(proc (a, b: FileIndex): int = cmp(order(a), order(b)))
  for f in files:
    for sug in graph.suggestErrors[f]:
      yield sug

proc answer(graph: ModuleGraph; cmd: IdeCmd; file: string; fileIndex: FileIndex;
            line, col: int; tag: string) =
  let conf = graph.config
  case cmd
  of ideDef:
    for s in graph.findSymDataWithFallback(fileIndex, line, col):
      graph.suggestResult(s.sym, s.sym.info)
  of ideType:
    let symbols = graph.findSymDataWithFallback(fileIndex, line, col)
    if symbols.len > 0 and symbols[0].sym.typ != nil:
      let s = symbols[0]
      let typeSym = s.sym.typ.sym
      if typeSym != nil:
        graph.suggestResult(typeSym, typeSym.info, ideType)
      elif s.sym.typ.len != 0 and s.sym.typ[0] != nil:
        let genericType = s.sym.typ[0].sym
        if genericType != nil:
          graph.suggestResult(genericType, genericType.info, ideType)
  of ideUse, ideDus:
    let symbols = graph.findSymDataWithFallback(fileIndex, line, col)
    if symbols.len > 0:
      var res: seq[SymInfoPair] = @[]
      for s in graph.suggestSymbolsIter:
        if symbols.anyIt(s.sym.symbolEqual(it.sym)):
          res.add(s)
      res = res.deduplicateSymInfoPair()
      # The other modules are loaded from their NIFs, so their uses are not
      # in `suggestSymbols`: read them from the NIFs.
      let rootNif = toNifFilename(conf, gRoot)
      var names = initHashSet[string]()
      for s in symbols:
        let infos =
          if s.sym.kind == skField:
            if names.containsOrIncl(fieldNifName(s.sym)): continue
            graph.fieldUses(s.sym, rootNif)
          else:
            let name = graph.nifNameOf(s.sym)
            if name.len == 0 or names.containsOrIncl(name): continue
            nifOccurrences(conf, name, rootNif)
        for info in infos:
          if not res.anyIt(it.info.exactEquals(info)):
            res.add SymInfoPair(sym: s.sym, info: info)
      res.sort(proc (a, b: SymInfoPair): int = cmpPosition(conf, a.info, b.info))
      var src = initTable[FileIndex, seq[string]]()
      for s in res:
        if src.writtenAt(conf, s.info, s.sym.name.s):
          graph.suggestResult(s.sym, s.info)
  of ideHighlight:
    let sym = graph.findSymData(newLineInfo(fileIndex, line, col))
    if not sym.isNil:
      let fs = graph.fileSymbols(fileIndex)
      for i in fs.lineInfo.low..fs.lineInfo.high:
        if fs.sym[i] == sym.sym:
          let s = fs.getSymInfoPair(i)
          graph.suggestResult(s.sym, s.info)
  of ideOutline2:
    let n = parseFile(fileIndex, graph.cache, conf)
    if n != nil:
      var owners: seq[string] = @[]
      graph.outline2(n, splitFile(toFullPath(conf, gRoot)).name, owners, false)
  of ideChk:
    for sug in graph.sortedErrors:
      suggestResult(conf, sug)
  of ideChkFile:
    for error in graph.suggestErrors.getOrDefault(fileIndex, @[]):
      suggestResult(conf, error)
  of ideGlobalSymbols:
    var
      counter = 0
      res: seq[SymInfoPair] = @[]
    for s in graph.suggestSymbolsIter:
      if (sfGlobal in s.sym.flags or s.sym.kind in searchableSymKinds) and
          s.sym.info == s.info:
        if contains(s.sym.name.s, file):
          inc counter
          res = res.filterIt(not it.info.exactEquals(s.info))
          res.add s
          if counter > 1000:
            break
    res.sort() do (left, right: SymInfoPair) -> int:
      let
        leftString = left.sym.name.s
        rightString = right.sym.name.s
        leftIndex = leftString.find(file)
        rightIndex = rightString.find(file)
      if leftIndex == rightIndex:
        result = cmp(toLowerAscii(leftString),
                     toLowerAscii(rightString))
      else:
        result = cmp(leftIndex, rightIndex)
    if res.len > 0:
      for i in 0 .. min(100, res.len - 1):
        let s = res[i]
        graph.suggestResult(s.sym, s.info)
  of ideDeclaration:
    for s in graph.findSymDataWithFallback(fileIndex, line, col):
      var first: SymInfoPair = default(SymInfoPair)
      let db = graph.fileSymbols(s.sym.info.fileIndex).deduplicateSymInfoPair(false)
      for i in db.lineInfo.low..db.lineInfo.high:
        if s.sym.symbolEqual(db.sym[i]):
          first = db.getSymInfoPair(i)
          break
      if s.info.exactEquals(first.info):
        graph.suggestResult(first.sym, first.sym.info, ideDeclaration)
      else:
        graph.suggestResult(first.sym, first.info, ideDeclaration)
  of ideExpand:
    var suggest = Suggest(section: ideExpand, version: 3, line: line, column: col,
      doc: conf.expandNodeResult)
    if suggest.doc != "":
      let endInfo = parseFile(fileIndex, graph.cache, conf).calculateExpandRange(conf.expandPosition)
      suggest.endLine = endInfo.line
      suggest.endCol = endInfo.col
    suggestResult(conf, suggest)
  of ideInlayHints:
    var endLine = 0
    var endCol = -1
    var i = 0
    i += skipWhile(tag, seps, i)
    i += parseInt(tag, endLine, i)
    i += skipWhile(tag, seps, i)
    i += parseInt(tag, endCol, i)
    i += skipWhile(tag, seps, i)
    var typeHints = true
    while i <= tag.high:
      var token: string = ""
      i += parseUntil(tag, token, seps, i)
      i += skipWhile(tag, seps, i)
      case token:
      of "+typeHints":
        typeHints = true
      of "-typeHints":
        typeHints = false
      else:
        myLog fmt "Discarding inlay hint parameter {token}"
    if typeHints:
      let startPos = newLineInfo(fileIndex, line, col)
      let endPos = newLineInfo(fileIndex, endLine, endCol)
      for q in graph.findSymDataInRange(startPos, endPos):
        if q.sym.kind in {skLet, skVar, skForVar, skConst} and q.isDecl and not q.sym.hasUserSpecifiedType:
          graph.suggestInlayHintResultType(q.sym, q.info, ideInlayHints)
  else:
    discard

proc collectErrors(graph: ModuleGraph) =
  ## Every message is kept in `graph.suggestErrors`, which `chk` reports.
  graph.config.setErrorMaxHighMaybe
  graph.config.structuredErrorHook = proc (conf: ConfigRef; info: TLineInfo; msg: string; sev: Severity) =
    let suggest = Suggest(section: ideChk, filePath: toFullPath(conf, info),
      line: toLinenumber(info), column: toColumn(info), doc: msg, forth: $sev)
    graph.suggestErrors.mgetOrPut(info.fileIndex, @[]).add suggest

proc loadProject(self: NimProg; cache: IdentCache; conf: ConfigRef;
                 project, main, preCache: string; configChanged: var bool): ModuleGraph =
  ## A module graph for `project`, with its config loaded into `conf`, whose
  ## command line is processed already. `configChanged` tells whether the
  ## config changed since `nim ns` precompiled it.
  conf.setFromProjectName(project)
  if project != main:
    conf.nimcacheDir = AbsoluteDir preCache
  let preReport = preCache / nsReportName(project)
  configChanged = false
  if fileExists(preReport):
    for line in readFile(preReport).splitLines:
      if line.startsWith("icconfig:") and line.len > "icconfig:".len:
        let config = line.substr("icconfig:".len)
        configChanged = sourcesChanged(config)
        if not configChanged: conf.icPreparsedConfig = config
  conf.writelnHook = proc (msg: string) = discard
  conf.prefixDir = conf.getPrefixDir()
  result = newModuleGraph(cache, conf)
  if not self.loadConfigsAndProcessCmdLine(cache, conf, result): quit 1
  if project != main:
    # Whatever nimcache its config names, `nim ns` was told the main one.
    conf.nimcacheDir = AbsoluteDir preCache
  if conf.selectedGC == gcUnselected and
      conf.backend != backendJs and optWasNimscript notin conf.globalOptions:
    initOrcDefines(conf)
  conf.ideImportsFromNif = true
  conf.ideNsNifs = true
  conf.setCmd(cmdM)
  conf.ideActive = true
  defineSymbol(conf.symbols, $conf.backend)
  setPipeLinePass(result, SemPass)
  wantMainModule(conf)
  if not fileExists(conf.projectFull):
    quit "cannot find file: " & conf.projectFull.string
  add(conf.searchPaths, conf.libpath)
  gProject = project

proc hasFailures(report: string): bool =
  ## Whether a module `nim ns` read for the project of `report` failed to
  ## build: a project whose every module built has no errors to report.
  result = false
  for line in readFile(report).splitLines:
    if line.startsWith("icfailed:"): return true

proc chkOtherProjects(self: NimProg; graph: ModuleGraph; q: Query; main: string) =
  ## `chk` reports the errors of every project, not only of the one answering
  ## it (`graph`'s), since a client replaces all its diagnostics with the
  ## result. Stale projects are built again first. Each project with a failed
  ## module is compiled in a module graph of its own, with its config, one after
  ## the other; the queried file, with its unsaved changes, when the project
  ## reaches it. The errors not reported yet are reported.
  type ErrorKey = (string, int, int, string, string)
  proc key(s: Suggest): ErrorKey = (s.filePath, s.line, s.column, s.doc, s.forth)
  var seen = initHashSet[ErrorKey]()
  for sug in graph.suggestErrorsIter: seen.incl sug.key
  let answering = gProject
  let file =
    if q.file.len == 0: ""
    else:
      try: canonicalizePath(graph.config, AbsoluteFile q.file).string
      except OSError: ""
  for project in gProjects:
    if project == answering: continue
    let report = gCacheDir / nsReportName(project)
    if isStale(report): runNimNs(gCacheDir, project, nsRoots(report))
    if not hasFailures(report): continue
    let conf = newConfigRef()
    conf.suggestVersion = 4
    self.initDefinesProg(conf, "nimsuggest")
    self.processCmdLineAndProjectPath(conf)
    conf.ideActive = true
    var configChanged = false
    let other = self.loadProject(newIdentCache(), conf, project, main, gCacheDir,
      configChanged)
    gNsModules.clear()
    gNsIncluders.clear()
    useNsReport(other, readFile(report))
    other.collectErrors()
    conf.suggestionResultHook = proc (s: Suggest) = discard
    conf.ideCmd = ideChk
    conf.m.trackPos = TLineInfo(fileIndex: trackPosInvalidFileIdx)
    let reached = file.len > 0 and reaches(report, file)
    if reached:
      msgs.setDirtyFile(conf, fileInfoIdx(conf, AbsoluteFile file), AbsoluteFile q.dirty)
    benchmark "chk " & project:
      gRoot = fileInfoIdx(conf, conf.projectFull)
      other.compileRoot()
      if reached:
        let fileRoot = other.moduleOf(file)
        if other.getModule(fileRoot) == nil:
          gRoot = fileRoot
          other.compileRoot()
    for sug in other.sortedErrors:
      if not seen.containsOrIncl(sug.key):
        suggestResult(graph.config, sug)

proc oneShot*(watchStdin = false) =
  ## `nimsuggest2 --one-shot`: answers the command read from stdin and exits.
  ## Every module is loaded from the NIFs `nim ns` left in the nimcache, then
  ## the module the command names is compiled from source like an import: no
  ## module is the main module. Each project file is built by a `nim ns` of its
  ## own, with its config, into the main project's nimcache; a command loads
  ## the config and NIFs of the project `queryProject` picks. `changed` runs
  ## `nim ns` for that project (for all of them when it names no file), and so
  ## does any command once a file it read was saved after its last run (a
  ## branch switch, an edit outside the editor) or the config changed. A
  ## command about a file `nim ns` did not build makes the file one of its
  ## roots and runs it.
  let
    cache = newIdentCache()
    conf = newConfigRef()
    self = NimProg(suggestMode: true, processCmdLine: processCmdLine)
  conf.suggestVersion = 4
  self.initDefinesProg(conf, "nimsuggest")
  self.processCmdLineAndProjectPath(conf)
  gProjectsRead = true
  conf.ideActive = true
  if gProjects.len == 0:
    quit "nimsuggest2: no project file"
  for project in gProjects.mitems:
    project = addFileExt(project, NimExt)
    try: project = canonicalizePath(conf, AbsoluteFile project).string
    except OSError: quit "cannot find file: " & project
  gProjects = gProjects.deduplicate
  let main = gProjects[0]
  conf.setFromProjectName(main)
  # The report is needed before loading the config, but a config can set
  # `--nimcache`, and the report is in that nimcache. So, once a config is
  # loaded, the nimcache it sets is written to a file (`moved`) in the
  # default nimcache, and read here. That nimcache is checked first, so an
  # old report left in the default nimcache is not used.
  # Only the main project's config can set the nimcache; the other projects
  # are built into the main one.
  let cmdLineCache = getNimcacheDir(conf).string
  let moved = cmdLineCache / nsReportName(main).changeFileExt("nimcache")
  let movedTo =
    try: readFile(moved)
    except IOError: ""
  let preCache = if movedTo.len > 0: movedTo else: cmdLineCache

  let line = stdin.readLine()
  if watchStdin: hookStdinMonitor()
  myLog "one-shot: " & line
  let q = parseQuery(line, conf)
  # A project without a report could reach the file the query names.
  for other in gProjects:
    if other != main and not fileExists(preCache / nsReportName(other)):
      runNimNs(preCache, other, @[])
  let project = queryProject(conf, q, preCache)
  var configChanged = false
  let graph = self.loadProject(cache, conf, project, main, preCache, configChanged)

  let cacheDir = getNimcacheDir(conf).string
  gCacheDir = cacheDir
  if project == main:
    let moveTo = if cacheDir == cmdLineCache: "" else: cacheDir
    if moveTo != movedTo:
      try:
        if moveTo.len == 0:
          removeFile(moved)
        else:
          createDir(cmdLineCache)
          writeFile(moved, moveTo)
      except OSError, IOError:
        myLog "cannot update " & moved & ": " & getCurrentExceptionMsg()

  let report = nsReport(conf)
  var roots = nsRoots(report)
  if q.cmd == ideChanged and q.file.len == 0:
    for other in gProjects:
      if other != project: runNimNs(cacheDir, other, nsRoots(cacheDir / nsReportName(other)))
    runNimNs(cacheDir, project, roots)
  elif q.cmd == ideChanged or configChanged or not fileExists(report) or
      changedSince(report):
    runNimNs(cacheDir, project, roots)
  useNsReport(graph, readFile(report))
  case q.opc
  of "changed", "recompile", "quit":
    quit 0
  of "project":
    echo conf.projectFull.string
    quit 0
  of "known":
    echo graph.isKnown(fileInfoIdx(conf, AbsoluteFile q.file))
    quit 0
  else: discard
  if q.cmd == ideNone:
    echo Help
    quit 0
  if q.cmd notin {ideGlobalSymbols, ideRecompile, ideOutline2} and
      q.file.endsWith(".nim") and fileExists(q.file):
    let fileIdx = fileInfoIdx(conf, AbsoluteFile q.file)
    if not graph.isKnown(fileIdx):
      roots.add toFullPath(conf, fileIdx)
      runNimNs(cacheDir, project, roots)
      useNsReport(graph, readFile(report))

  graph.collectErrors()
  conf.suggestionResultHook = proc (s: Suggest) = echo s
  gRoot = graph.queryRoot(q)
  if graph.answerFromNif(q): quit 0

  let fileIndex =
    if q.cmd == ideGlobalSymbols: InvalidFileIdx
    else: fileInfoIdx(conf, AbsoluteFile q.file)
  conf.ideCmd = q.cmd
  conf.m.trackPos = TLineInfo(fileIndex: trackPosInvalidFileIdx)
  case q.cmd
  of ideSug, ideCon:
    conf.m.trackPos = newLineInfo(fileIndex, q.line, q.col)
    conf.m.trackPosAttached = false
  of ideExpand:
    var level = high(int)
    let trimmed = substr(q.tag, skipWhitespace(q.tag, 0))
    if trimmed notin ["", "all"]:
      discard parseInt(trimmed, level, 0)
    conf.expandPosition = newLineInfo(fileIndex, q.line, q.col)
    conf.expandLevels = level
    conf.expandProgress = false
    conf.expandNodeResult = ""
  else: discard
  if fileIndex != InvalidFileIdx:
    msgs.setDirtyFile(conf, fileIndex, AbsoluteFile q.dirty)
  if q.cmd != ideOutline2:
    graph.compileRoot()
  if q.cmd == ideChk and q.file.len > 0:
    let fileRoot = graph.moduleOf(q.file)
    if graph.getModule(fileRoot) == nil:
      gRoot = fileRoot
      graph.compileRoot()
  graph.answer(q.cmd, q.file, fileIndex, q.line, q.col, q.tag)
  if q.cmd == ideChk:
    self.chkOtherProjects(graph, q, main)
  quit 0
