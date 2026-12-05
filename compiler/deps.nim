#
#
#           The Nim Compiler
#        (c) Copyright 2025 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Generate a .build.nif file for nifmake from a Nim project.
## This enables incremental and parallel compilation using the `m` switch.

import std / [os, tables, sets, times, osproc, algorithm, strtabs, strutils, syncio]
from std / terminal import isatty
from "../dist/checksums/src/checksums/sha1" import secureHash, secureHashFile, `$`
import options, msgs, lineinfos, pathutils, condsyms,
  modulepaths, extccomp, cnif, platform
import ast, idents, syntaxes

import nifstreams
import "../dist/nimony/src/lib" / [bitabs, nifreader, nifbuilder]
from icconfig import lockIcCache, backendReadFile
import icmodnames
import icnifcore
from ic/replayer import BackendActionsExt, BodyDepsExt, externalBackendInputs
from commands import compileOptionValue

type
  FilePair = object
    nimFile: string
    modname: string

  GuardValueKind = enum
    gvUnknown, gvBool, gvInt, gvString
  GuardValue = tuple[kind: GuardValueKind, value: string]

  Node = ref object
    files: seq[FilePair]  # main file + includes
    deps: seq[int]        # indices into DepContext.nodes
    specDeps: seq[int]    # the subset of `deps` reached ONLY through a `when`
                          # condition the scanner could not evaluate
    missingImport: string # an `import` path this module's source names, under a
                          # `when` the scanner could not decide, that does not
                          # exist on disk (empty when all resolved)
    missingHardImport: string ## ditto but NOT under any undecidable `when`: the
                              ## real compile would reach this `import`, so it is
                              ## a "cannot open file" error unless it turns out
                              ## to be a `compiles` probe (see isCompilesProbe)
    defines: Table[string, GuardValue] # module-level `{.*define.}` consts
    id: int
    deferred: bool        # reached only through undecidable `when` guards: no
                          # rules until sem confirms an import of it (see
                          # pruneDeadSpeculative). Kept in `nodes` so that node
                          # ids stay in scan order on clean and warm builds.

  DepContext = object
    config: ConfigRef
    linkArgsFile: string # the cache/project/output and program the link last wrote
    argsFile: string     # effective settings, stable within the configuration directory
    variantsDir: string
    backendDir: string  # outputs for this backend and entry point
    nifler: string
    nodes: seq[Node]
    processedModules: Table[string, int]  # modname -> node index
    includeStack: seq[string]
    systemNodeId: int  # ID of the system.nim node
    implicitNodeIds: seq[int] # node IDs of `--import`ed modules (conf.implicitImports);
                              # every ordinary module implicitly imports these, so each
                              # gets a dependency edge on them, exactly like system.nim
    current: Node       # the module whose deps file (or include) is being read
    speculating: int   # nesting depth of `when` guards the scanner could not
                       # decide; every import edge added while this is > 0 is
                       # recorded as speculative (see pruneDeadSpeculative)

proc toPair(c: DepContext; f: string): FilePair =
  let path = c.config.canonicalInputPath(f)
  FilePair(nimFile: path, modname: moduleSuffix(path, []))

proc depsFile(c: DepContext; f: FilePair): string =
  getParsedCacheDir(c.config).string / f.modname & ".deps.nif"

proc parsedFile(c: DepContext; f: FilePair): string =
  getParsedCacheDir(c.config).string / f.modname & ".p.nif"

proc parsedDepsFile(c: DepContext; f: FilePair): string =
  ## The deps sidecar `nifler parse --deps <src> <out>.p.nif` actually writes: it
  ## appends `.deps.nif` to the OUTPUT path, giving `<mod>.p.deps.nif`. Not to be
  ## confused with `depsFile` (`<mod>.deps.nif`), which the driver's own
  ## `nifler deps` pre-scan writes.
  parsedFile(c, f).changeFileExt("") & ".deps.nif"

proc semmedFile(c: DepContext; f: FilePair): string =
  semanticFile(c.config, f.modname, ".s.bif").string

proc ifaceFile(c: DepContext; f: FilePair): string =
  ## Interface-cookie sidecar written by `nim m` (ast2nif.writeIfaceCookie,
  ## OnlyIfChanged). Dependents' nim_m rules use it as their input instead of
  ## the semmed NIF: a body-only change in a dependency then keeps the sidecar
  ## mtime and nifmake prunes the whole re-sem cascade behind it.
  semanticFile(c.config, f.modname, ".iface.bif").string

proc implFile(c: DepContext; suffix: string): string =
  ## Implementation-cookie sidecar (ast2nif.writeImplCookie): flips on ANY
  ## content change of the module (private bodies included; supersedes the
  ## iface cookie). Used as the edge for dependents that consumed the
  ## module's bodies at compile time (NeedsImpl edges).
  semanticFile(c.config, suffix, ".impl.bif").string

proc edgesFile(c: DepContext; f: FilePair): string =
  semanticFile(c.config, f.modname, ".edges.bif").string

proc readNeedsImpl(c: DepContext; f: FilePair): seq[string] =
  ## Reads the module's recorded NeedsImpl edge set (module suffixes whose
  ## bodies its last sem consumed at compile time). Missing file (never
  ## compiled yet) -> empty: the rule fires anyway on the first build and the
  ## recording exists from then on. Recordings are self-correcting with a
  ## one-run lag: whatever changes a module's consumption set is itself a
  ## gated input of its rule, so the rule re-fires and re-records.
  result = @[]
  if fileExists(c.edgesFile(f)):
    result = collectBifStrLits(c.edgesFile(f))

proc semDepsFile(c: DepContext; f: FilePair): string =
  semanticFile(c.config, f.modname, ".s.deps.bif").string

proc semDeps(c: DepContext; f: FilePair): SemDeps =
  ## The module's `.s.deps` sidecar (icnifcore.writeSemDeps): its REAL direct
  ## imports (full source paths) as sem resolved them, including
  ## macro-generated imports the static scanner missed, and the files
  ## `staticRead`/`slurp` read during its last sem. Missing sidecar (not yet
  ## semmed) -> `exists` is false.
  loadSemDeps(c.semDepsFile(f))

proc newerThan(path: string; t: Time): bool =
  ## `path` exists and was modified after `t` (one stat).
  try: result = getLastModificationTime(path) > t
  except OSError: result = false

proc semDepsAreCurrent(node: Node; deps: SemDeps): bool =
  ## A `.s.deps` sidecar describes the sources it was produced from. Once the
  ## module or one of its includes has changed, the imports it lists may no
  ## longer be taken (an edited `when`, a removed `import`). A file read by
  ## `staticRead` can steer a `when` that guards an import, too.
  if not deps.exists: return false
  for f in node.files:
    if newerThan(f.nimFile, deps.written): return false
  for f in deps.slurps:
    if newerThan(f, deps.written): return false
  result = true

proc findNifler(): string =
  # Look for nifler in common locations
  let nimDir = getAppDir()
  result = nimDir / "nifler".addFileExt(ExeExt)
  if not fileExists(result):
    result = findExe("nifler")

proc findNifmake(): string =
  # Look for nifmake in common locations
  # Try relative to nim executable
  let nimDir = getAppDir()
  result = nimDir / "nifmake".addFileExt(ExeExt)
  if not fileExists(result):
    result = findExe("nifmake")

proc programStamp(file: string): string =
  ## Modification time and size of `file`; empty when it does not exist.
  if not fileExists(file): return ""
  let info = getFileInfo(file)
  result = $info.lastWriteTime.toUnix & "." & $info.lastWriteTime.nanosecond &
    " " & $info.size

proc runNifler(c: DepContext; nimFile: string): bool =
  ## Run nifler deps on a file if needed. Returns true on success.
  ## NOTE: the `setLastModificationTime` coordination below is a known hack; its
  ## clean removal lands with the Phase 2 frontend/backend split, which redefines
  ## this pre-scan's role. (A naive switch to keying on the parsed file produced
  ## a stale warm rebuild, so it's left intact until the restructure.)
  let pair = c.toPair(nimFile)
  let depsPath = c.depsFile(pair)

  # Check if deps file is up-to-date
  if fileExists(depsPath) and fileExists(nimFile):
    if getLastModificationTime(depsPath) > getLastModificationTime(nimFile):
      return true  # Already up-to-date

  # Create output directory if needed
  createDir(parentDir(depsPath))

  # Run nifler deps
  let cmd = quoteShell(c.nifler) & " deps " & quoteShell(nimFile) & " " & quoteShell(depsPath)
  let exitCode = execShellCmd(cmd)
  result = exitCode == 0
  if result:
    # The build graph's `nifler parse --deps` rule outputs BOTH the parsed
    # file and the deps file. Refreshing the deps file here would MASK that
    # rule: nifmake's `needsRebuild` takes the freshest output as proof of
    # "ran since the inputs changed", so the rule never re-fires and the
    # parsed file goes stale. For an import-cycle group that loses the edit
    # entirely — a non-representative member's source is not a direct input
    # of the group's `nim_m` rule; its only build-graph connection is the
    # (now stale) parsed file. Drop a genuinely stale parsed file so the
    # nifler rule re-fires on the missing output.
    let parsedPath = c.parsedFile(pair)
    if fileExists(parsedPath) and
       getLastModificationTime(parsedPath) < getLastModificationTime(nimFile):
      removeFile(parsedPath)
    # nifler writes OnlyIfChanged: after an edit that leaves the import set
    # unchanged the deps file keeps its old mtime and would stay older than
    # the source forever, re-running this scan (and re-deleting the parsed
    # file) on every warm build. Bump it explicitly: it is the scan's own
    # up-to-date marker.
    if getLastModificationTime(depsPath) < getLastModificationTime(nimFile):
      setLastModificationTime(depsPath, getTime())

proc expandPathSubs(c: DepContext; origin, path: string): string =
  ## String-literal import/include paths support `$nim`-style substitutions
  ## (see modulepaths.getModuleName). Expands them relative to `origin`'s
  ## directory. Returns `path` unchanged if the substitution fails.
  try: pathSubs(c.config, path, origin.splitFile().dir)
  except ValueError: path

proc resolveImport(c: DepContext; origin, toResolve: string): string =
  ## Resolves an import path using the compiler's normal module lookup rules,
  ## after expanding `$`-substitutions.
  let importPath =
    if '$' in toResolve: expandPathSubs(c, origin, toResolve)
    else: toResolve
  findModule(c.config, importPath, origin).string

proc resolveInclude(c: DepContext; origin, toResolve: string): string =
  ## Resolves an include path relative to the including file or the search
  ## paths, after expanding `$`-substitutions (e.g. `$projectpath`).
  ## A path that becomes absolute through expansion is used as is.
  var includePath = toResolve
  if '$' in toResolve:
    includePath = expandPathSubs(c, origin, toResolve)
    if isAbsolute(includePath):
      let absFile = includePath.addFileExt("nim")
      return (if fileExists(absFile): absFile else: "")

  let originDir = parentDir(origin)
  result = originDir / includePath.addFileExt("nim")
  if fileExists(result):
    return result

  for searchPath in c.config.searchPaths:
    result = searchPath.string / includePath.addFileExt("nim")
    if fileExists(result):
      return result

  result = ""

proc traverseDeps(c: var DepContext; pair: FilePair; current: Node)

proc processInclude(c: var DepContext; includePath: string; current: Node; origin: string) =
  # `origin` = the file the `include` literally appears in (an included file's
  # own nested includes/imports must resolve relative to IT, not the importing
  # module's main file).
  let resolved = resolveInclude(c, origin, includePath)
  if resolved.len == 0 or not fileExists(resolved):
    return

  # Check for recursive includes
  for s in c.includeStack:
    if s == resolved:
      return  # Skip recursive include

  c.includeStack.add resolved
  current.files.add c.toPair(resolved)
  traverseDeps(c, c.toPair(resolved), current)
  discard c.includeStack.pop()

proc getsImplicitImports(c: DepContext; nimFile: string): bool =
  ## Mirror the compiler's `belongsToStdlib` guard (pipelines.nim): `--import:X`
  ## (conf.implicitImports) is applied only to NON-stdlib modules. The scanner
  ## must agree, otherwise it edges a stdlib module → X that the compiler never
  ## actually creates, fabricating a cycle that folds X — and the modules X
  ## claims to produce — into the system SCC (whose `nim m` is driven from
  ## system.nim and never reaches them). Stdlib == under conf.libpath.
  not isRelativeTo(nimFile, c.config.libpath.string)

proc addDepEdge(c: DepContext; current: Node; depId: int) =
  ## Record `current -> depId`. While the scanner is inside a `when` guard it
  ## could not evaluate (`c.speculating > 0`) the edge is *speculative*: it may
  ## not exist in the real compile at all. An edge seen at least once outside
  ## such a guard is hard and stays hard.
  if depId notin current.deps:
    current.deps.add depId
    if c.speculating > 0: current.specDeps.add depId
  elif c.speculating == 0:
    let i = current.specDeps.find(depId)
    if i >= 0: current.specDeps.delete i

proc processImport(c: var DepContext; importPath: string; current: Node; origin: string) =
  # `origin` = the file the `import` literally appears in. Crucial for imports
  # inside `include`d files: e.g. `system.nim` includes `system/excpt.nim`, which
  # does `import stacktraces` — that must resolve relative to `excpt.nim`
  # (lib/system/) → `lib/system/stacktraces.nim`, NOT relative to `system.nim`
  # (lib/) which has no `stacktraces.nim`. Resolving against the main file silently
  # dropped the `system → stacktraces` edge, so stacktraces was a separate SCC in
  # the static round and got re-grouped (and recompiled with divergent type ids)
  # only after the post-sem `.s.deps` revealed the edge.
  let resolved = resolveImport(c, origin, importPath)
  if resolved.len == 0 or not fileExists(resolved):
    # The module does not exist on disk. Silently ignoring this is right for the
    # scanner (the `import` may sit in a dead `when` branch and the real compile
    # never looks at it), but remember it: `pruneDeadSpeculative` uses it to tell
    # a module that is merely unused apart from one that cannot compile at all.
    if c.speculating > 0:
      if current.missingImport.len == 0: current.missingImport = importPath
    elif current.missingHardImport.len == 0:
      current.missingHardImport = importPath
    return

  let pair = c.toPair(resolved)
  let existingIdx = c.processedModules.getOrDefault(pair.modname, -1)

  if existingIdx == -1:
    # New module - create node and process it
    let newNode = Node(files: @[pair], id: c.nodes.len)
    addDepEdge(c, current, newNode.id)
    # Every module depends on system.nim
    if c.systemNodeId >= 0:
      newNode.deps.add c.systemNodeId
    # ... and on every `--import`ed module (conf.implicitImports), but only for
    # the non-stdlib modules the compiler actually applies implicit imports to
    # (see getsImplicitImports). A `--import`ed module is imported by its own
    # non-stdlib closure (which also gets these edges), so that cycle folds into
    # one small strongly-connected component (see computeSCCs) instead of being
    # smeared across system + stdlib.
    if getsImplicitImports(c, pair.nimFile):
      for impId in c.implicitNodeIds:
        if impId != newNode.id: newNode.deps.add impId
    c.processedModules[pair.modname] = newNode.id
    c.nodes.add newNode
    # The guard belongs to current -> newNode. Imports inside the new module
    # have their own guards; carrying this depth into them would make even
    # unconditional dependencies speculative and discover chains one hop per
    # frontend round. Includes keep the depth because they share this module.
    let previousSpeculation = c.speculating
    c.speculating = 0
    defer: c.speculating = previousSpeculation
    traverseDeps(c, pair, newNode)
  else:
    # Already processed - just add dependency
    addDepEdge(c, current, existingIdx)

proc skipSubtree(s: var Stream; first: PackedToken) =
  ## Consume tokens until the ParLe at `first` is balanced. Caller has
  ## already obtained `first`.
  if first.kind != ParLe: return
  var depth = 1
  while depth > 0:
    let t = next(s)
    if t.kind == ParLe: inc depth
    elif t.kind == ParRi: dec depth
    elif t.kind == EofToken: return

type
  CondVal = enum
    ## Tri-state truth of a `when` condition as the static scanner sees it.
    ## `cvUnknown` is the crucial state: the scanner can't determine the value
    ## (an arbitrary call like `compiles`/`tryImport`, an unknown const ident,
    ## an unresolvable comparison). A dependency scanner must NEVER drop a real
    ## import, so callers treat `cvUnknown` as "keep the dependency". The bug
    ## this replaces: everything-unknown collapsed to `true`, and `not true`
    ## is `false`, so an `else:` branch (emitted as `when (not COND)`) silently
    ## dropped its imports (e.g. `when tryImport x: ... else: import x`, or
    ## system's `else: include excpt` hiding `import stacktraces`).
    cvFalse, cvTrue, cvUnknown

proc toCondVal(b: bool): CondVal = (if b: cvTrue else: cvFalse)

proc condNot(a: CondVal): CondVal =
  case a
  of cvFalse: cvTrue
  of cvTrue: cvFalse
  of cvUnknown: cvUnknown

proc condAnd(a, b: CondVal): CondVal =
  if a == cvFalse or b == cvFalse: cvFalse
  elif a == cvTrue and b == cvTrue: cvTrue
  else: cvUnknown

proc condOr(a, b: CondVal): CondVal =
  if a == cvTrue or b == cvTrue: cvTrue
  elif a == cvFalse and b == cvFalse: cvFalse
  else: cvUnknown

proc evalCondIdent(c: DepContext; v: string): CondVal =
  ## Truth value of a bare identifier appearing in a `when` condition. Unknown
  ## idents are `cvUnknown` (kept), not `true` — so `when not SOMEIDENT:` no
  ## longer drops its import.
  let key = nimIdentNormalize(v)
  if key in c.current.defines:
    let d = c.current.defines[key]
    return if d.kind == gvBool: toCondVal(d.value == "true") else: cvUnknown
  case v
  of "true": cvTrue
  of "false": cvFalse
  of "hasThreadSupport":
    # system.nim's `hasThreadSupport` is `compileOption("threads") and
    # not defined(nimscript)`; the conservative `true` would schedule the
    # threads-only modules (syslocks, threadtypes, sharedlist, locks)
    # whose NIFs a --threads:off compile never produces — nifmake then
    # sees missing outputs and re-runs the system rule (and everything
    # downstream) on every rerun.
    toCondVal(optThreads in c.config.globalOptions)
  of "usesDestructors":
    # system.nim's `usesDestructors = defined(gcDestructors) or
    # defined(gcHooks)`; guards mmdisp.nim's `include "system/gc"` whose
    # transitive imports (sharedlist, locks) an orc compile never produces.
    toCondVal(isDefined(c.config, "gcDestructors") or isDefined(c.config, "gcHooks"))
  of "isMainModule":
    # Only the project main module is compiled with `isMainModule` true; an
    # imported module's `when isMainModule` blocks are dead. The conservative
    # `true` would schedule main-only imports (e.g. parser.nim's
    # `tools/grammar_nanny`, a node that gets a cg rule but is never linked,
    # so the merge stage can pick it as a shared def's owner -> undefined
    # symbols at link).
    toCondVal(c.current.id == 0)
  else: cvUnknown

proc constIdentValue(c: DepContext; ident: string): GuardValue =
  let key = nimIdentNormalize(ident)
  if key in c.current.defines: return c.current.defines[key]
  result = (gvString, "")
  case ident
  of "hostOS": result.value = toLowerAscii(platform.OS[c.config.target.targetOS].name)
  of "hostCPU": result.value = toLowerAscii(platform.CPU[c.config.target.targetCPU].name)
  of "buildOS": result.value = toLowerAscii(platform.OS[c.config.target.hostOS].name)
  of "buildCPU": result.value = toLowerAscii(platform.CPU[c.config.target.hostCPU].name)
  of "appType":
    # semfold.getAppType
    result.value =
      if optGenDynLib in c.config.globalOptions: "lib"
      elif optGenStaticLib in c.config.globalOptions: "staticlib"
      elif optGenGuiApp in c.config.globalOptions: "gui"
      else: "console"
  of "true", "false": result = (gvBool, ident)
  else: result.kind = gvUnknown

proc readOperandValue(c: DepContext; s: var Stream): GuardValue =
  let t = next(s)
  case t.kind
  of StringLit: result = (gvString, pool.strings[t.litId])
  of IntLit: result = (gvInt, $s.lastInt)
  of Ident: result = constIdentValue(c, pool.strings[t.litId])
  else:
    skipSubtree(s, t)
    result = default(GuardValue)

proc evalCondCmp(c: DepContext; s: var Stream; isEq: bool): CondVal =
  ## Evaluate `a == b` / `a != b`. Both operands known → real result; otherwise
  ## `cvUnknown` (so a negated comparison keeps, not drops, the dependency).
  let v1 = readOperandValue(c, s)
  let v2 = readOperandValue(c, s)
  if v1.kind != gvUnknown and v1.kind == v2.kind:
    result = toCondVal((v1 == v2) == isEq)
  else:
    result = cvUnknown

proc readDefinedName(s: var Stream): string =
  ## The symbol of `defined(x)` or `defined(pkg.x)`; consumes the operand.
  result = ""
  let t = next(s)
  case t.kind
  of Ident: result = pool.strings[t.litId]
  of ParLe:
    if pool.tags[t.tagId] == "dot":
      let left = readDefinedName(s)
      let right = readDefinedName(s)
      if left.len > 0 and right.len > 0: result = left & "." & right
      discard next(s) # closing `)` of the dot
    else:
      skipSubtree(s, t)
  else: discard

proc evalCondExpr(c: DepContext; s: var Stream; t: PackedToken): CondVal

proc readCond(c: DepContext; s: var Stream): CondVal =
  ## Read one full condition subtree (its own opener included) and evaluate it.
  let t = next(s)
  evalCondExpr(c, s, t)

proc evalCondExpr(c: DepContext; s: var Stream; t: PackedToken): CondVal =
  ## Evaluate the condition whose opening token `t` has ALREADY been read,
  ## consuming the rest of the expression so the caller stays in sync.
  ## Recognises `defined(IDENT)`, `compileOption("NAME")`, `not`/`and`/`or`,
  ## `==`/`!=` and the literals `true`/`false`; everything else (an arbitrary
  ## call such as `compiles` / `tryImport`, an unknown const) is `cvUnknown`.
  ## Both negation-sensitive (`not cvUnknown == cvUnknown`) and
  ## short-circuit-free: `and`/`or` always read both operands so the stream
  ## stays in sync regardless of the result.
  case t.kind
  of Ident:
    result = evalCondIdent(c, pool.strings[t.litId])
  of ParLe:
    let tag = pool.tags[t.tagId]
    # For prefix/infix/call nodes the operator name is the first child; for a
    # bare `(not ...)`/`(and ...)`/`(or ...)`/`(par ...)` node the tag itself is
    # the operator and the operands follow directly.
    var name = tag
    case tag
    of "call", "cmd", "callstrlit", "infix", "prefix":
      let head = next(s)
      if head.kind == Ident: name = pool.strings[head.litId]
      else: name = ""
    else: discard
    case name
    of "defined":
      let sym = readDefinedName(s)
      result = if sym.len > 0: toCondVal(isDefined(c.config, sym)) else: cvUnknown
    of "compileOption":
      # Same table the compiler's `compileOption` magic uses, so e.g.
      # `when compileOption("profiler"): import std/nimprof` is decided here
      # instead of scheduling `nimprof`, which rejects a non-profiling build.
      # An unknown option name stays unknown; sem reports it.
      let arg = next(s)
      var known = false
      let value = arg.kind == StringLit and
        compileOptionValue(c.config, pool.strings[arg.litId], known)
      result = if known: toCondVal(value) else: cvUnknown
    of "not":
      result = condNot(readCond(c, s))
    of "and":
      let a = readCond(c, s)
      let b = readCond(c, s)
      result = condAnd(a, b)
    of "or":
      let a = readCond(c, s)
      let b = readCond(c, s)
      result = condOr(a, b)
    of "==", "!=":
      result = evalCondCmp(c, s, name == "==")
    of "par":
      # a parenthesised grouping such as `(defined(a) or defined(b))`.
      result = readCond(c, s)
    else:
      result = cvUnknown
    # Drain whatever remains until the matching ParRi.
    var depth = 1
    while depth > 0:
      let n = next(s)
      if n.kind == ParLe: inc depth
      elif n.kind == ParRi: dec depth
      elif n.kind == EofToken: return
  else:
    result = cvUnknown

proc whenMarkerHolds(c: DepContext; s: var Stream): CondVal =
  ## Caller has just consumed the `(when` ParLe. Read children until the
  ## matching `)`, AND-ing each evaluated condition. Returns the tri-state
  ## result; callers keep the dependency unless it is provably `cvFalse`.
  result = cvTrue
  while true:
    let t = next(s)
    if t.kind == ParRi: return
    if t.kind == EofToken: return
    result = condAnd(result, evalCondExpr(c, s, t))

proc readDefine(c: DepContext; s: var Stream) =
  ## (define (when ...)? name (kind "defineName"?) literal-or-dot)
  var t = next(s)
  var cond = cvTrue
  if t.kind == ParLe and pool.tags[t.tagId] == "when":
    cond = whenMarkerHolds(c, s)
    t = next(s)
  let ident = pool.strings[t.litId]
  let kind = pool.tags[next(s).tagId]
  var defineName = ident
  t = next(s)
  if t.kind == StringLit:
    defineName = pool.strings[t.litId]
    discard next(s) # close the kind
  let literal = next(s)
  var value = default(GuardValue)
  case literal.kind
  of StringLit: value = (gvString, pool.strings[literal.litId])
  of IntLit: value = (gvInt, $s.lastInt)
  of Ident: value = (gvBool, pool.strings[literal.litId]) # true or false
  else: discard # non-literal default
  discard next(s) # close the define
  if cond == cvFalse: return

  if c.speculating > 0 or cond == cvUnknown:
    # This declaration or its enclosing include might not execute.
    value = default(GuardValue)
  elif c.config.symbols.hasKey(defineName):
    let raw = c.config.symbols[defineName]
    try:
      case kind
      of "booldefine": value = (gvBool, $parseBool(raw))
      of "intdefine": value = (gvInt, $parseBiggestInt(raw))
      of "strdefine": value = (gvString, raw)
      else: value = default(GuardValue)
    except ValueError:
      value = default(GuardValue) # sem diagnoses invalid overrides
  elif isDefined(c.config, defineName):
    value = default(GuardValue) # platform symbol without a configured value

  let key = nimIdentNormalize(ident)
  # Multiple potentially live declarations can occur under elif guards.
  # Leave the choice to sem when the deps file admits conflicting values.
  if c.current.defines.mgetOrPut(key, value) != value:
    c.current.defines[key] = default(GuardValue)

proc parseImportPath(s: var Stream; t: var PackedToken): seq[string] =
  ## Parse an import path expression and return the list of module paths it
  ## refers to. Handles plain idents (`foo`), string literals, `std/foo`
  ## infixes (including nested ones like `std/private/since`) and bracketed
  ## groups like `std/[bitops, fenv]` which expand to several imports.
  ## On entry `t` is the first token of the expression; on exit `t` is the
  ## token immediately following the whole expression.
  result = @[]
  case t.kind
  of Ident:
    result.add pool.strings[t.litId]
    t = next(s)
  of StringLit:
    result.add pool.strings[t.litId]
    t = next(s)
  of ParLe:
    let tag = pool.tags[t.tagId]
    if tag == "infix":
      t = next(s)                      # skip 'infix' tag
      var op = ""
      if t.kind == Ident:
        op = pool.strings[t.litId]
        t = next(s)
      let left = parseImportPath(s, t)
      let right = parseImportPath(s, t)
      if op == "as":
        # `import ../rlp/results as rlp_results`: the alias is not a path
        # component — treating `as` like `/` produced the garbage path
        # `../rlp/results/rlp_results`, silently dropping the dependency
        result = left
      else:
        let prefix = if left.len == 1: left[0] else: ""
        # `import a/../b` lexes `/../` as ONE operator; join with it verbatim
        # like `modulepaths.getModuleName` does, not with a plain `/` (#26741).
        let sep = if op.len > 0 and op[0] == '/': op else: "/"
        for r in right:
          if prefix.len > 0: result.add prefix & sep & r
          else: result.add r
      if t.kind == ParRi: t = next(s)  # skip closing ')'
    elif tag == "prefix":
      # Relative import paths: `import ../dist/checksums/...` parses as
      # `(prefix ../ dist)` — a path-prefix operator (`../`, `./`) applied to
      # the first path component. Concatenate operator and operand verbatim;
      # `findModule` resolves the relative path against the importing module.
      t = next(s)                      # skip 'prefix' tag
      var op = ""
      if t.kind == Ident:
        op = pool.strings[t.litId]
        t = next(s)
      for r in parseImportPath(s, t):
        result.add op & r
      if t.kind == ParRi: t = next(s)  # skip closing ')'
    elif tag == "pragmax":
      # `import x {.all.}` serialises as `(pragmax x (pragmas all))`. Without
      # this it fell into the unknown-subtree skip below and the import was
      # DROPPED from the static graph: the build only learned about it from the
      # `.s.deps` sidecar a round later, after a round that failed with
      # "requires precompiled NIF for import". Correct, but a wasted round and
      # an alarming error line for an ordinary import.
      t = next(s)                      # skip 'pragmax' tag
      result = parseImportPath(s, t)   # the path is the first child
      while t.kind != ParRi and t.kind != EofToken:
        discard parseImportPath(s, t)  # the pragma list; consumed, not a path
      if t.kind == ParRi: t = next(s)  # skip closing ')'
    elif tag == "bracket":
      t = next(s)                      # skip 'bracket' tag
      while t.kind != ParRi and t.kind != EofToken:
        result.add parseImportPath(s, t)
      if t.kind == ParRi: t = next(s)  # skip closing ')'
    else:
      # Unknown subtree: skip it entirely.
      var depth = 1
      t = next(s)
      while depth > 0 and t.kind != EofToken:
        if t.kind == ParLe: inc depth
        elif t.kind == ParRi: dec depth
        if depth == 0: break
        t = next(s)
      if t.kind == ParRi: t = next(s)
  else:
    t = next(s)

proc readDepsFile(c: var DepContext; pair: FilePair; current: Node) =
  ## Read a .deps.nif file and process imports/includes
  let depsPath = c.depsFile(pair)
  if not fileExists(depsPath):
    return

  let previous = c.current
  c.current = current
  defer: c.current = previous

  var s = nifstreams.open(depsPath)
  defer: nifstreams.close(s)
  discard processDirectives(s.r)

  var t = next(s)
  if t.kind != ParLe:
    return

  # Skip to content (past stmts tag)
  t = next(s)

  while t.kind != EofToken:
    if t.kind == ParLe:
      let tag = pool.tags[t.tagId]
      case tag
      of "import", "fromimport", "importexcept", "include":
        # Read first child. May be a `(when COND...)` marker — parse and
        # evaluate; if the condition is statically false, skip the import
        # entirely. Otherwise advance past the marker and parse the path.
        t = next(s)
        var live = true
        var speculative = false
        if t.kind == ParLe and pool.tags[t.tagId] == "when":
          # whenMarkerHolds consumes everything up to and including the
          # closing `)` of the `(when ...)` subtree. Drop the import only when
          # the condition is PROVABLY false; a `cvUnknown` condition (e.g. an
          # `else:` branch guarded by `not <unevaluatable call>`, as in
          # `when tryImport x: ... else: import x`) keeps the dependency so the
          # static graph never misses a real import — but marks every edge it
          # creates speculative, so `pruneDeadSpeculative` can still drop a
          # subtree that provably cannot compile in this configuration.
          let cond = whenMarkerHolds(c, s)
          live = cond != cvFalse
          speculative = cond == cvUnknown
          t = next(s)
        if not live:
          # Drain the rest of this import/include node.
          var depth = 1
          while depth > 0:
            let n = next(s)
            if n.kind == ParLe: inc depth
            elif n.kind == ParRi: dec depth
            elif n.kind == EofToken: break
          t = next(s)
          continue
        # Process the path expression(s). Each path supports plain idents,
        # string literals, `std/foo` infixes (possibly nested, e.g.
        # `std/private/since`) and bracketed groups like `std/[bitops, fenv]`
        # that expand to several imports. A plain `import a, b, c` lists several
        # modules as siblings; a `fromimport` has a single path followed by the
        # imported symbol list, which must not be treated as modules.
        if speculative: inc c.speculating
        if tag == "fromimport" or tag == "importexcept":
          # `from m import syms` / `import m except syms`: the first child is the
          # module path; the rest is the (in/ex)cluded symbol list, which must not
          # be treated as modules. Both still create a real dependency on `m`.
          for importPath in parseImportPath(s, t):
            if importPath.len > 0:
              processImport(c, importPath, current, pair.nimFile)
        else:
          while t.kind != ParRi and t.kind != EofToken:
            for importPath in parseImportPath(s, t):
              if importPath.len > 0:
                if tag == "include":
                  processInclude(c, importPath, current, pair.nimFile)
                else:
                  processImport(c, importPath, current, pair.nimFile)
        if speculative: dec c.speculating
        # Drain any remaining tokens of this node (e.g. the symbol list of a
        # `fromimport`), up to and including the node's closing ')'.
        var depth = 1
        while depth > 0 and t.kind != EofToken:
          if t.kind == ParLe: inc depth
          elif t.kind == ParRi: dec depth
          if depth == 0: break
          t = next(s)
      of "define":
        readDefine(c, s)
      else:
        # Skip unknown node
        var depth = 1
        while depth > 0:
          t = next(s)
          if t.kind == ParLe: inc depth
          elif t.kind == ParRi: dec depth
    t = next(s)

proc collectIncludeNames(depsPath: string; names: var seq[string]) =
  ## Lightweight scan of a `.deps.nif` prelude: collect the raw path text of
  ## every entry inside an `(include ...)` node (idents like `semexprs`, string
  ## literals like `"system/mmdisp"`, and the leaves of `a/b` path infixes).
  ## Liberal by design — it also picks up entries under a statically-false
  ## `(when ...)`; that is harmless for the only caller (`includerSbifs`), whose
  ## over-collection just costs an extra, result-free bif scan downstream.
  if not fileExists(depsPath): return
  var s = nifstreams.open(depsPath)
  defer: nifstreams.close(s)
  discard processDirectives(s.r)
  var depth = 0
  var includeDepth = 0     # the `depth` at which the current `(include` opened; 0 = not inside one
  var t = next(s)
  while t.kind != EofToken:
    case t.kind
    of ParLe:
      inc depth
      if includeDepth == 0 and pool.tags[t.tagId] == "include":
        includeDepth = depth
    of ParRi:
      if includeDepth != 0 and depth == includeDepth:
        includeDepth = 0
      dec depth
    of Ident, StringLit:
      if includeDepth != 0:
        names.add pool.strings[t.litId]
    else: discard
    t = next(s)

proc entryStemBase(conf: ConfigRef; roots: seq[string]; name: string): (string, string) =
  ## Resolve include entry `name` to (deps-stem, base-name); ("","") if unfound.
  for r in roots:
    let p = r / name.addFileExt("nim")
    if fileExists(p):
      return (moduleSuffix(conf.canonicalInputPath(p), []), splitFile(p).name)
  result = ("", "")

proc includerSbifs*(conf: ConfigRef; targetFile: AbsoluteFile): seq[string] =
  ## For an include file `targetFile`, return the `.s.bif` paths of every module
  ## that includes it — directly OR transitively (following the include chain
  ## `module -> incA -> incB -> targetFile`). `nim track` uses this to avoid
  ## loading and scanning every module bif: an include file has no bif of its
  ## own, so its type-checked tokens live in the *including* module's bif. Only
  ## the small `.deps.nif` preludes are read here, never a `.s.bif`.
  const depsExt = ".deps.nif"
  let nc = getParsedCacheDir(conf).string

  # Candidate roots for resolving an `(include X)` entry to a real file, so its
  # module suffix (== its own deps-file stem) can be computed. Include entries
  # carry any sub-path (`system/mmdisp`), so the file's *directory* roots suffice:
  # the target's own dir, the project dir, and the search paths cover the
  # compiler, the stdlib and typical single-tree projects.
  var roots: seq[string] = @[parentDir(targetFile.string)]
  if conf.projectPath.string.len > 0: roots.add conf.projectPath.string
  for sp in conf.searchPaths: roots.add sp.string

  # One pass over every prelude builds the reverse include graph, keyed by base
  # file name: `includedBy[b]` = deps stems whose owner directly `include`s a
  # file named `b`. `stemBase` maps an include-only file's deps stem back to its
  # own base name, so the walk can climb through nested includes.
  var includedBy = initTable[string, seq[string]]()
  var stemBase = initTable[string, string]()
  for depsPath in walkFiles(nc / "*" & depsExt):
    let base = extractFilename(depsPath)
    if base.endsWith(".p" & depsExt): continue   # `.p.deps.nif` twin
    let ownerStem = base[0 ..< base.len - depsExt.len]
    var names: seq[string] = @[]
    collectIncludeNames(depsPath, names)
    for n in names:
      let (childStem, childBase) = entryStemBase(conf, roots, n)
      if childBase.len == 0: continue
      includedBy.mgetOrPut(childBase, @[]).add ownerStem
      stemBase[childStem] = childBase          # this child's stem -> its base name

  # Walk UP from the target: a deps stem that includes the current base name is
  # either a module (has a `.s.bif` -> collect it) or itself an include file
  # (recurse via its own base name).
  result = @[]
  var seenBase = initHashSet[string]()
  var work = @[splitFile(targetFile.string).name]
  while work.len > 0:
    let b = work.pop()
    if seenBase.containsOrIncl(b): continue
    for stem in includedBy.getOrDefault(b):
      let sbif = semanticFile(conf, stem, ".s.bif").string
      if fileExists(sbif):
        if sbif notin result: result.add sbif   # module owner
      else:
        let ob = stemBase.getOrDefault(stem)     # include-only owner: climb higher
        if ob.len > 0: work.add ob

proc traverseDeps(c: var DepContext; pair: FilePair; current: Node) =
  ## Process a module: run nifler and read deps
  if not runNifler(c, pair.nimFile):
    rawMessage(c.config, errGenerated, "nifler failed for: " & pair.nimFile)
    return
  readDepsFile(c, pair, current)

proc importPathsOf(n: PNode; res: var seq[string]) =
  ## Render the module paths an `import` path expression names, the same way
  ## `parseImportPath` does for the NIF side: a plain ident, a string literal,
  ## an `a/b` infix (`as` contributes only its left side), a `../x` prefix and
  ## an `a/[b, c]` group.
  if n == nil: return
  case n.kind
  of nkIdent: res.add n.ident.s
  of nkSym: res.add n.sym.name.s
  of nkStrLit..nkTripleStrLit: res.add n.strVal
  of nkImportAs:
    if n.len > 0: importPathsOf(n[0], res)
  of nkInfix:
    if n.len == 3:
      let op = if n[0].kind == nkIdent: n[0].ident.s else: ""
      if op == "as":
        importPathsOf(n[1], res)
      else:
        var left: seq[string] = @[]
        importPathsOf(n[1], left)
        var right: seq[string] = @[]
        importPathsOf(n[2], right)
        let prefix = if left.len == 1: left[0] else: ""
        for r in right:
          if prefix.len > 0: res.add prefix & "/" & r
          else: res.add r
  of nkPrefix:
    if n.len == 2:
      let op = if n[0].kind == nkIdent: n[0].ident.s else: ""
      var operand: seq[string] = @[]
      importPathsOf(n[1], operand)
      for o in operand: res.add op & o
  of nkBracket:
    for i in 0 ..< n.len: importPathsOf(n[i], res)
  else: discard

proc containsCompiles(n: PNode): bool =
  ## Does this `when` condition ask `compiles(...)` anywhere?
  if n == nil: return false
  if n.kind in nkCallKinds and n.len > 0 and n[0].kind == nkIdent and
     n[0].ident.s == "compiles":
    return true
  for i in 0 ..< n.safeLen:
    if containsCompiles(n[i]): return true
  result = false

proc collectRealImports(n: PNode; inCompiles: bool; res: var seq[string]) =
  ## Collect every module path the file `import`s for real, i.e. neither from
  ## inside a `compiles(...)` -- which only asks whether the module exists --
  ## nor from a `when` branch that a `compiles(...)` selects, whose import is
  ## exactly as conditional as the probe that guards it.
  if n == nil: return
  case n.kind
  of nkImportStmt:
    if not inCompiles:
      for i in 0 ..< n.len: importPathsOf(n[i], res)
  of nkFromStmt, nkImportExceptStmt:
    # only the first child is a module path; the rest is the symbol list
    if not inCompiles and n.len > 0: importPathsOf(n[0], res)
  of nkCallKinds:
    let isCompiles = inCompiles or
      (n.len > 0 and n[0].kind == nkIdent and n[0].ident.s == "compiles")
    for i in 0 ..< n.len: collectRealImports(n[i], isCompiles, res)
  of nkWhenStmt, nkRecWhen:
    # An `else` inherits the negation of every prior condition, so a single
    # `compiles` among them covers it too.
    var probed = inCompiles
    for i in 0 ..< n.len:
      let branch = n[i]
      if branch.kind in {nkElifBranch, nkElifExpr} and branch.len == 2:
        collectRealImports(branch[0], inCompiles, res)
        probed = probed or containsCompiles(branch[0])
        collectRealImports(branch[1], probed, res)
      else:
        for j in 0 ..< branch.safeLen:
          collectRealImports(branch[j], probed, res)
  else:
    for i in 0 ..< n.safeLen: collectRealImports(n[i], inCompiles, res)

proc isCompilesProbe(c: DepContext; node: Node; importPath: string): bool =
  ## `importPath` is named by an `import` of `node` that is not on disk. Before
  ## calling that a user error, rule out the `tryImport` idiom:
  ##
  ##   template tryImport*(v: untyped): bool =
  ##     when compiles((; import v)):
  ##       import v
  ##       true
  ##     else: false
  ##
  ## nifler's deps file records an `import` written inside a `when` CONDITION
  ## with no `(when ...)` marker at all -- the marker is built from the branch
  ## conditions covering the traversal point, and a condition is not covered by
  ## itself. The probe therefore arrives here indistinguishable from a real
  ## unguarded top-level import, and `import v` (the template's untyped
  ## parameter, never a module) killed the whole build.
  ##
  ## The deps file cannot answer this, so ask the real parser: when EVERY
  ## `import importPath` in the module sits inside a `compiles(...)`, the module
  ## only probes for the module and its absence is not an error. This runs on
  ## the abort path only, so the extra parse costs nothing in a normal build.
  var real: seq[string] = @[]
  var cache = newIdentCache()
  for f in node.files:
    if not fileExists(f.nimFile): continue
    let fileIdx = fileInfoIdx(c.config, AbsoluteFile f.nimFile)
    collectRealImports(parseFile(fileIdx, cache, c.config), false, real)
  result = importPath notin real

proc pruneDeadSpeculative(c: var DepContext) =
  ## Defer modules reachable only through an undecidable `when` guard. If the
  ## real frontend takes the branch, its `.s.deps` reports the missing import
  ## and the discovery fixpoint adds it back as a hard dependency.
  ##
  ## The motivating shape is the ordinary `{.strdefine.}` backend switch:
  ##
  ##   const figdrawTextBackend* {.strdefine.} = "pixie"
  ##   when figdrawTextBackend == "harfbuzzy":
  ##     import ./textrasters/glyphid_raster   # imports `pkg/harfbuzzy`
  ##
  ## If the switch is imported, its value still needs sem in this module.
  ## Scheduling `glyphid_raster` anyway would fail on `pkg/harfbuzzy` despite
  ## the classic compiler never reading it. The same problem occurs if the
  ## speculative module exists but contains invalid code in this configuration.
  ##
  ## Deferring is safe: if the guard *was* live, the importer's own `nim m`
  ## stops at the missing NIF, records the import in its `.s.deps` sidecar, and
  ## the discovery fixpoint turns the edge hard, which brings the node back —
  ## reporting the honest `cannot open file: pkg/harfbuzzy/raw` if it cannot be
  ## built, instead of a cascade of `undeclared identifier` noise. Imports from
  ## a current `.s.deps` sidecar are confirmed and count as hard edges here.
  ##
  ## Sets `deferred` on every node; runs again after each discovery round.
  let n = c.nodes.len
  if n == 0: return

  var roots = @[0]
  if c.systemNodeId >= 0: roots.add c.systemNodeId
  for i in c.implicitNodeIds: roots.add i

  # Reachability through NON-speculative edges only: these modules are compiled
  # for certain, so a missing import in them is a genuine user error to report.
  # `system`'s `nim m` compiles whatever `system` imports from source in its own
  # process (`graph.withinSystem`) and records it in its `.s.deps`, so nothing
  # reachable from it is deferred: that would not keep those modules from being
  # compiled, only make the next run's graph (seeded from the sidecar) differ
  # from this one and re-sem `system`.
  var hard = newSeq[bool](n)
  var stack = roots
  var viaSystem = newSeq[bool](n)
  if c.systemNodeId >= 0: viaSystem[c.systemNodeId] = true
  while stack.len > 0:
    let v = stack.pop()
    if hard[v]: continue
    hard[v] = true
    for d in c.nodes[v].deps:
      if hard[d]: continue
      if viaSystem[v]:
        viaSystem[d] = true
        stack.add d
      elif d notin c.nodes[v].specDeps:
        stack.add d

  # A module the real compile DOES reach, naming an import that is not on disk,
  # is a plain user error — and one nifmake cannot notice on its own: deleting
  # `effects.nim` moves no mtime, so the importer's `nim m` never re-fires and
  # `nim ic` happily relinked a stale binary while `nim c` said "cannot open
  # file". Report it here, where the graph scan is the only thing that looks at
  # import paths at all.
  var reported = false
  for i in 0 ..< n:
    if hard[i] and c.nodes[i].missingHardImport.len > 0 and
       not isCompilesProbe(c, c.nodes[i], c.nodes[i].missingHardImport):
      rawMessage(c.config, errGenerated,
        c.nodes[i].files[0].nimFile & ": cannot open file: " &
        c.nodes[i].missingHardImport)
      reported = true
  if reported: return

  # A deferred node's edges lead nowhere: whatever is only reachable through
  # them is deferred as well. `hard` already is that closure.
  let alive = hard

  var deferred = 0
  for i in 0 ..< n:
    let wasDeferred = c.nodes[i].deferred
    c.nodes[i].deferred = not alive[i]
    if alive[i] or wasDeferred: continue
    # Preserve current semantics shared by other entry points. A stale module
    # must stop an importer for discovery before it can consume outdated code.
    if not semDepsAreCurrent(c.nodes[i], semDeps(c, c.nodes[i].files[0])):
      let f = c.nodes[i].files[0]
      removeFile(c.semmedFile(f))
      removeFile(c.ifaceFile(f))
      removeFile(c.implFile(f.modname))
      removeFile(c.edgesFile(f))
      removeFile(c.semDepsFile(f))
    if c.nodes[i].missingImport.len > 0:
      rawMessage(c.config, hintSuccess,
        "ic: skipping " & c.nodes[i].files[0].nimFile &
        " (reached only under an undecidable `when`, and imports " &
        c.nodes[i].missingImport & ", which is not installed)")
    else: inc deferred
  if deferred > 0:
    rawMessage(c.config, hintSuccess,
      "ic: " & $deferred & " module(s) deferred behind undecidable when guards")

proc computeSCCs(c: DepContext): seq[seq[int]] =
  ## Tarjan's strongly-connected-components over the module dependency graph
  ## (`node.deps`). Each returned component is a list of node indices; a module
  ## that is not part of any import cycle yields a singleton component. Tarjan
  ## emits components in reverse-topological order (a component's external
  ## dependencies come out before it), which is exactly the order `nifmake`
  ## needs for the per-group `nim m` build rules.
  type Frame = object
    v, pi: int
  let n = c.nodes.len
  var index = newSeq[int](n)
  var lowlink = newSeq[int](n)
  var onStack = newSeq[bool](n)
  var visited = newSeq[bool](n)
  var stack: seq[int] = @[]
  var counter = 0
  result = @[]

  # Iterative Tarjan (explicit work stack) so a deep module-dependency chain
  # cannot overflow the call stack.
  for start in 0..<n:
    if visited[start] or c.nodes[start].deferred: continue
    var work = @[Frame(v: start, pi: 0)]
    while work.len > 0:
      let v = work[^1].v
      if work[^1].pi == 0:
        visited[v] = true
        index[v] = counter
        lowlink[v] = counter
        inc counter
        stack.add v
        onStack[v] = true
      if work[^1].pi < c.nodes[v].deps.len:
        let w = c.nodes[v].deps[work[^1].pi]
        inc work[^1].pi
        if c.nodes[w].deferred:
          discard "only an undecidable guard leads there"
        elif not visited[w]:
          work.add Frame(v: w, pi: 0)
        elif onStack[w]:
          lowlink[v] = min(lowlink[v], index[w])
      else:
        if lowlink[v] == index[v]:
          var comp: seq[int] = @[]
          while true:
            let w = stack.pop()
            onStack[w] = false
            comp.add w
            if w == v: break
          result.add comp
        work.setLen work.len - 1
        if work.len > 0:
          lowlink[work[^1].v] = min(lowlink[work[^1].v], lowlink[v])

proc selectMainSemanticModules(c: DepContext) =
  ## An import cycle containing main is compiled together with its main role.
  ## Keep the whole group separate from imported versions shared by other programs.
  c.config.icMainModules = @[]
  for comp in computeSCCs(c):
    if 0 in comp:
      for i in comp: c.config.icMainModules.add c.nodes[i].files[0].modname
  c.config.icMainModules.sort()

proc semanticArgs(conf: ConfigRef): seq[string] =
  result = @["--icSemDir:" & conf.icSemDir.string,
             "--icMainSemDir:" & conf.icMainSemDir.string]
  for suffix in conf.icMainModules:
    result.add "--icMainModule:" & suffix

proc computeForwardedArgs(c: DepContext): seq[string] =
  ## Config/define forwarding shared by the frontend (`nim m`) and backend
  ## (`nim nifc`) child commands. Depends only on the driver's config, not on
  ## the dependency graph, so it is computed once per `nim ic` run (and also
  ## writes the precompiled-config artifact the children replay).
  ##
  # Forward the project's configuration to the per-module child processes.
  # Non-incremental compilation semchecks every module in one process with one
  # define set (the project's config files apply to the stdlib too); the IC
  # children compile with the *module* as their project file and would miss
  # e.g. compiler/nim.cfg's `define:nimPreviewSlimSystem`, so their `when`
  # bodies — and thus their import sets and NIF contents — would silently
  # diverge from the dependency graph computed here. Forward every define that
  # is not part of the compiler's built-in baseline, plus the threads switch.
  let nimcache = getNimcacheDir(c.config).string
  result = @[]
  let baseline = newStringTable(modeStyleInsensitive)
  initDefines(baseline)
  for k, v in pairs(c.config.symbols):
    if not baseline.hasKey(k) or baseline[k] != v:
      result.add "--define:" & k & (if v == "true": "" else: "=" & v)
  sort result
  result.add "--threads:" & (if optThreads in c.config.globalOptions: "on" else: "off")
  # Forward the memory-management mode too: the children would otherwise
  # compile with the default GC while the dependency graph here was computed
  # with the selected one (e.g. under --mm:refc the scanner keeps
  # system/gc's transitive imports but default-orc children never compile
  # them — phantom outputs that re-fire the build on every rerun).
  if c.config.selectedGC != gcUnselected:
    result.add "--mm:" & $c.config.selectedGC
  # The children are invoked as `nim m` / `nim nifc`, so the driver's own command
  # token (`c`, `cpp`, `ic`) is gone and with it the backend it selected. Name it
  # explicitly — `nim cpp --ic:on` must not have its stdlib sem'd and its TUs
  # emitted as C. The exception model rides along for the same reason: `nim cpp`
  # defaults to `--exceptions:cpp`, which changes both codegen and sem.
  if c.config.backend != backendInvalid:
    result.add "--backend:" & $c.config.backend
  if c.config.exc != excNone:
    result.add "--exceptions:" & (case c.config.exc
                                  of excGoto: "goto"
                                  of excCpp: "cpp"
                                  of excQuirky: "quirky"
                                  else: "setjmp")
  # method dispatch semantics must match across the child processes:
  # a child compiled without --multimethods:on builds different dispatch
  # buckets (and rejects calls as ambiguous that multi-dispatch accepts)
  if optMultiMethods in c.config.globalOptions:
    result.add "--multimethods:on"
  # Forward the debug-info switch: the cg children — not the driver — fill the
  # backend C names, and `--debugger:native` selects the Itanium mangling
  # scheme (ccgtypes.fillBackendName). A child without it would name routines
  # with the plain `_u<disamb>` scheme while a sibling that read the project's
  # config.nims (`--debugger:native`) used Itanium, so the same symbol's
  # definition and cross-module references would disagree at link.
  if optCDebug in c.config.globalOptions:
    result.add "--debugger:native"
  # the children compile each MODULE as their own project file, which makes
  # that module's package the "main package" and unfilters foreign-package
  # diagnostics — a vendored package's hintAsError/warningAsError promotions
  # then abort builds the whole-program compilation accepts. Forward the
  # real project so children filter diagnostics identically.
  result.add "--icproject:" & c.config.projectFull.string
  # Precompiled config: every child replays the one artifact produced (in a
  # separate `nim icconfig` process) and already replayed by the driver itself —
  # see `icconfig.ensureIcConfig`, run before the driver's own `loadConfigs`. So
  # `nim ic` is always governed by this single artifact, for speed and so the
  # driver and its children agree by construction. Forward the path the driver
  # replayed (`conf.icPreparsedConfig`); `commandIc` has already guaranteed it
  # exists, else it bailed.
  result.add "--icPreparsedConfig:" & c.config.icPreparsedConfig
  # Everything else the user typed on the `nim ic` command line. The children
  # replay the project's CONFIG FILES (the precompiled config), never the driver's
  # argv, so a switch that exists only there — `--opt:speed`, `--panics:on`,
  # `--experimental:…`, `--passC:…` — silently did not reach them: `nim ic
  # --opt:speed` produced a byte-identical debug binary. Forward the switches
  # verbatim, minus the ones that MUST differ per child (the output/cache paths,
  # the command itself, and IC's own per-rule switches, which each rule sets).
  const notForwarded = [
    "nimcache", "out", "o", "outdir", "usenimcache", "run", "r",
    "incremental", "ic", "symbolfiles", "genbif",
    "icproject", "icpreparsedconfig", "icconfigout", "icgroup",
    "icsemdir", "icmainsemdir", "icmainmodule", "icvariants", "path", "p",
    "icbackendstage", "icbackendmodule", "icbackendmodules", "ismainmodule",
    "help", "h", "fullhelp", "version", "v", "advanced"]
  var positionalArgs = 0
  for a in commandLineParams():
    if a.len > 0 and a[0] != '-':
      inc positionalArgs
      if positionalArgs == 2 and c.config.cmd != cmdTrack:
        break # program arguments must not become compiler switches in children
    if a.len < 2 or a[0] != '-': continue
    var i = 1
    if i < a.len and a[i] == '-': inc i
    var name = ""
    while i < a.len and a[i] notin {':', '='}:
      name.add a[i]
      inc i
    if normalize(name) notin notForwarded:
      result.add a

proc configSignature(c: DepContext; forwarded: seq[string]; perModule = false): string =
  ## The active build includes the complete configuration. Modules can look up
  ## other builds with the same base and validate their own define/path reads.
  ## Work from decoded settings, including those replayed from config.nims.
  proc projected(sw, arg: string): bool =
    # specialDefine mutates compiler options. icNoIfaceGate changes rule outputs.
    if sw.normalize notin ["d", "define", "u", "undef"]: return false
    let sep = arg.find({':', '='})
    let name = (if sep < 0: arg else: arg[0..<sep]).normalize
    name.len > 0 and name notin ["release", "danger", "quick", "nimquirky", "icnoifacegate"]

  var args: seq[string] = @[]
  for a in forwarded:
    if a.startsWith("--icproject:") or a.startsWith("--icPreparsedConfig:"): continue
    let first = if a.startsWith("--"): 2 else: 1
    let sep = a.find({':', '='}, first)
    if perModule and sep >= first and projected(a[first..<sep], a[sep+1..^1]): continue
    args.add a
  var switches: seq[(string, string)] = @[]
  for (sw, arg) in c.config.icConfigSwitches:
    if not perModule or not projected(sw, arg): switches.add (sw, arg)
  var cpp: seq[string] = @[]
  for d in c.config.cppDefines: cpp.add d
  cpp.sort()
  var paths: seq[string] = @[]
  if not perModule:
    for p in c.config.searchPaths: paths.add p.string
  # Escape sequence elements, including newlines in define values. Retain
  # argument boundaries and precedence in both signatures.
  result = $(args, switches, cpp, paths, c.config.lazyPaths, c.config.nimblePaths,
             c.config.libpath.string, c.config.options,
             c.config.globalOptions - harmlessOptions, c.config.features,
             c.config.target.targetCPU, c.config.target.targetOS)

proc configSignatureFile(c: DepContext): string =
  c.argsFile

proc generateFrontendBuildFile(c: DepContext; forwardedArgs: seq[string]): string =
  ## Frontend build file: the nifler (parse) and `nim m` (sem) rules only. The
  ## driver runs this to a discovery fixpoint; it produces every module's semmed
  ## NIF plus the cookie/edge sidecars that the backend build file then consumes.
  ## The backend step lives in its own nifmake run (generateBackendBuildFile) so
  ## that "which TUs rebuild" stays a pure nifmake mtime decision rather than
  ## something the driver interleaves with the `.s.deps` discovery loop. This
  ## split is also the scaffold for the per-module backend: once the backend is
  ## per-module, its rules slot into the backend file unchanged.
  let nimcache = getNimcacheDir(c.config).string
  createDir(nimcache)
  createDir(c.config.icMainSemDir.string)
  selectMainSemanticModules(c)
  result = nimcache / c.nodes[0].files[0].modname & ".frontend.build.nif"

  var b = nifbuilder.open(result)
  defer: b.close()

  b.addHeader("nim ic", "nifmake")
  b.addTree "stmts"

  # Define nifler command
  b.addTree "cmd"
  b.addSymbolDef "nifler"
  b.addStrLit c.nifler
  b.addStrLit "parse"
  b.addStrLit "--deps"
  b.addTree "input"
  b.endTree()
  b.addTree "output"
  b.endTree()
  b.endTree()

  # Define nim m command
  b.addTree "cmd"
  b.addSymbolDef "nim_m"
  b.addStrLit getAppFilename()
  b.addStrLit "m"
  b.addStrLit "--icVariants:" & c.variantsDir
  b.addStrLit "--nimcache:" & nimcache
  for a in semanticArgs(c.config): b.addStrLit a
  # Add search paths
  for i in countdown(c.config.searchPaths.high, 0):
    b.addStrLit "--path:" & c.config.searchPaths[i].string
  for a in forwardedArgs:
    b.addStrLit a
  b.addTree "args"
  b.endTree()
  b.withTree "input":
    b.addIntLit 0  # main parsed file
  b.endTree()

  # Build rules for parsing (nifler)
  var seenFiles = initHashSet[string]()
  for node in c.nodes:
    if node.deferred: continue
    for pair in node.files:
      let parsed = c.parsedFile(pair)
      if not seenFiles.containsOrIncl(parsed):
        b.addTree "do"
        b.addIdent "nifler"
        b.addTree "input"
        b.addStrLit pair.nimFile
        b.endTree()
        b.addTree "output"
        b.addStrLit parsed
        b.endTree()
        # The deps sidecar this command really produces is `<mod>.p.deps.nif`,
        # not `<mod>.deps.nif` (which only the driver's `nifler deps` pre-scan
        # writes). Declaring the latter made the rule permanently stale — a
        # missing output is nifmake's strongest rebuild trigger — for every
        # module the pre-scan does not also cover.
        b.addTree "output"
        b.addStrLit c.parsedDepsFile(pair)
        b.endTree()
        b.endTree()

  # Build rules for semantic checking (nim m).
  #
  # Modules are grouped into strongly-connected components: a module that is not
  # in an import cycle is its own singleton group and compiles in its own
  # `nim m <mod>` invocation as before. A cycle (A imports B, B imports A) cannot
  # be ordered for separate per-module compilation, so the whole component is
  # handed to a single `nim m` invocation: the first member is the project file,
  # every member is passed via `--icGroup:<path>` so the compiler compiles them
  # all from source in one process (resolving the recursion in-memory) and writes
  # a NIF for each. Only dependencies *outside* the component become build-graph
  # inputs — intra-component edges are produced by this very rule and listing
  # them would reintroduce the cycle nifmake just rejected.
  let argsFile = configSignatureFile(c)
  let sccs = computeSCCs(c)
  var sccOf = newSeq[int](c.nodes.len)
  for sccId, comp in sccs:
    for nodeIdx in comp: sccOf[nodeIdx] = sccId
  for comp in sccs:
    # Representative (project file for this invocation) = smallest node id, so a
    # component containing the root (node 0) is driven by the root.
    var members = comp
    members.sort()
    let repPair = c.nodes[members[0]].files[0]
    let isGroup = members.len > 1
    b.addTree "do"
    b.addIdent "nim_m"
    b.addTree "args"
    # The root module (node 0) is the program's real entry point; mark it so
    # `isMainModule` resolves to true only for it (every module otherwise gets
    # `sfMainModule` for NIF writing under `nim m`).
    if members[0] == 0:
      b.addStrLit "--isMainModule:on"
      b.addStrLit "--nimcache:" & c.config.icMainSemDir.string
    # For a real cycle, tell the compiler which modules form the group so it
    # compiles them all from source and writes each one's NIF.
    if isGroup:
      for m in members:
        b.addStrLit "--icGroup:" & c.nodes[m].files[0].nimFile
    b.endTree()
    # Input 0 (the project file passed to `nim m`): the representative's .nim.
    b.withTree "input":
      b.addStrLit repPair.nimFile
    # The configuration this child is invoked with (see configSignatureFile).
    b.addTree "input"
    b.addStrLit argsFile
    b.endTree()
    # All parsed files of every member (nifler outputs this group consumes).
    for m in members:
      for f in c.nodes[m].files:
        b.addTree "input"
        b.addStrLit c.parsedFile(f)
        b.endTree()
    # Files read at compile time via `staticRead`/`slurp` (#26614).
    var seenSlurp = initHashSet[string]()
    for m in members:
      for f in semDeps(c, c.nodes[m].files[0]).slurps:
        if fileExists(f) and not seenSlurp.containsOrIncl(f):
          b.addTree "input"
          b.addStrLit f
          b.endTree()
    # Depend on the dependencies *outside* this component — on their interface
    # COOKIE sidecars, not the semmed NIFs themselves: the sidecar's mtime only
    # moves when the dep's importer-visible surface (or, via hash chaining, any
    # surface in its import closure) changed, so body-only edits stop the
    # re-sem cascade right here. Dependencies whose BODIES the last sem of a
    # member consumed at compile time (the recorded NeedsImpl edge set) are
    # gated on their IMPL cookie instead, which flips on any content change:
    # `const x = dep.foo()` then re-sems when foo's body changes.
    # `-d:icNoIfaceGate` restores the old full-NIF edges.
    let ifaceGate = not isDefined(c.config, "icNoIfaceGate")
    var needsImpl = initHashSet[string]()
    if ifaceGate:
      # union over the members; restricted to the group's transitive dep
      # closure: a stale recording naming a module this group no longer
      # imports cannot be consumed anymore (and honoring it could even create
      # a build-graph cycle after refactorings).
      var reachable = initHashSet[string]()
      var stack: seq[int] = @[]
      for m in members:
        for depIdx in c.nodes[m].deps:
          if not c.nodes[depIdx].deferred and sccOf[depIdx] != sccOf[members[0]]:
            stack.add depIdx
      var visited = initHashSet[int]()
      while stack.len > 0:
        let n = stack.pop()
        if visited.containsOrIncl(n): continue
        reachable.incl c.nodes[n].files[0].modname
        for depIdx in c.nodes[n].deps:
          if not c.nodes[depIdx].deferred: stack.add depIdx
      for m in members:
        for suffix in readNeedsImpl(c, c.nodes[m].files[0]):
          if suffix in reachable: needsImpl.incl suffix
    var seenDep = initHashSet[string]()
    var directDeps = initHashSet[string]()
    for m in members:
      for depIdx in c.nodes[m].deps:
        if c.nodes[depIdx].deferred: continue
        if sccOf[depIdx] == sccOf[m]: continue  # intra-component edge
        let depName = c.nodes[depIdx].files[0].modname
        directDeps.incl depName
        let depFile =
          if not ifaceGate: c.semmedFile(c.nodes[depIdx].files[0])
          elif depName in needsImpl: c.implFile(depName)
          else: c.ifaceFile(c.nodes[depIdx].files[0])
        if not seenDep.containsOrIncl(depFile):
          b.addTree "input"
          b.addStrLit depFile
          b.endTree()
    # NeedsImpl on modules that are not direct imports (bodies consumed via
    # re-exports or transitively, e.g. a macro's private helper two hops
    # away): additional impl-cookie inputs.
    if ifaceGate:
      var extra: seq[string] = @[]
      for suffix in needsImpl:
        if suffix notin directDeps: extra.add suffix
      sort extra
      for suffix in extra:
        b.addTree "input"
        b.addStrLit c.implFile(suffix)
        b.endTree()
    # Output: one semmed NIF (plus its cookie/edge sidecars) per member.
    for m in members:
      b.addTree "output"
      b.addStrLit c.semmedFile(c.nodes[m].files[0])
      b.endTree()
      b.withTree "output":
        b.addStrLit c.semmedFile(c.nodes[m].files[0]) & ".sha1"
      b.withTree "output":
        b.addStrLit c.semDepsFile(c.nodes[m].files[0])
      if ifaceGate:
        b.addTree "output"
        b.addStrLit c.ifaceFile(c.nodes[m].files[0])
        b.endTree()
        b.addTree "output"
        b.addStrLit c.implFile(c.nodes[m].files[0].modname)
        b.endTree()
        b.addTree "output"
        b.addStrLit c.edgesFile(c.nodes[m].files[0])
        b.endTree()
    b.endTree()

  b.endTree()  # stmts

proc backendCFile(c: DepContext; node: Node): string =
  ## The `.c` path the backend writes for `node`, computed exactly as
  ## `cgen.getCFile` does: `mangleModuleName` of the module's cfilename, which
  ## is the source path for the main module (registered at its source index) and
  ## the NIF suffix for every dependency (a `fikNifModule` whose `toFullPath` is
  ## the suffix). Lets nifmake declare a per-module output without loading any
  ## backend module.
  let cfilename =
    if node.id == 0: AbsoluteFile node.files[0].nimFile
    else: AbsoluteFile node.files[0].modname
  result = changeFileExt(completeCfilePath(c.config,
    mangleModuleName(c.config, cfilename).AbsoluteFile), icCFileExt(c.config)).string

proc computeLiveBackendNodes(c: DepContext): seq[bool] =
  ## Which nodes the backend must code-generate: the closure reachable from the
  ## program roots (main + `system` + `--import`ed modules) via the REAL,
  ## post-sem import edges (`.s.deps`).
  ##
  ## The static `.deps` scan over-approximates: it cannot evaluate guards like
  ## `when defined(windows)` or const-aliased ones (`when useWinVersion`, with
  ## `const useWinVersion = defined(windows) or defined(nimdoc)`), so it keeps
  ## the dead branch's import. e.g. on Linux `nativesockets`'s static deps list
  ## `winlean`; the discovery fixpoint only ever *adds* edges, never prunes, so
  ## `winlean` stays a node and got a full `lower`/`cg`/`emit`/link pipeline.
  ## That is harmless for sem (an extra `nim m`) but fatal for codegen:
  ## `winlean`'s `importc, header: "winsock2.h"` decls emit
  ## `#include "winsock2.h"` into a C file that cannot compile off-Windows.
  ## Sem's resolved import set (`.s.deps`) is the real program graph — the
  ## non-IC compiler would never touch `winlean` here — so restrict the backend
  ## to it. (`.s.deps` is the same data the discovery loop trusts; it is written
  ## for every sem'd module, including grouped SCC members.)
  result = newSeq[bool](c.nodes.len)
  var stack: seq[int] = @[0]            # main module
  if c.systemNodeId >= 0: stack.add c.systemNodeId
  for impId in c.implicitNodeIds: stack.add impId  # every module imports these
  while stack.len > 0:
    let ni = stack.pop()
    if ni < 0 or ni >= c.nodes.len or result[ni]: continue
    result[ni] = true
    for p in semDeps(c, c.nodes[ni].files[0]).imports:
      let idx = c.processedModules.getOrDefault(c.toPair(p).modname, -1)
      if idx >= 0: stack.add idx

proc intDefine(conf: ConfigRef; name: string; fallback: int): int =
  ## `-d:<name>:N` as an int, or `fallback` when unset or unparsable.
  result = fallback
  if isDefined(conf, name):
    try: result = parseInt(conf.symbols[name])
    except ValueError: result = fallback

proc backendBatchSize(conf: ConfigRef; liveCount: int): int =
  ## How many modules share one backend process. 1 is the historical per-module
  ## fan-out; larger batches amortise the process floor and the dependency
  ## closure load (measured on a 67-module program: 7.6 ms of process startup
  ## and ~10 ms of closure loading per child, against 3.5 ms of actual codegen).
  ##
  ## Four-module codegen batches amortise dependency loading. Lowering keeps
  ## separate workers by default (see backendBatches). `-d:icBatchSize:1`
  ## restores per-module workers; 0 makes one batch per job.
  result = intDefine(conf, "icBatchSize", 4)
  if result == 0:
    let jobs =
      if isDefined(conf, "icNoParallel"): 1
      elif isDefined(conf, "icJobs"): max(1, intDefine(conf, "icJobs", 1))
      elif conf.numberOfProcessors > 0: conf.numberOfProcessors
      else: 1
    result = (liveCount + jobs - 1) div jobs
  result = max(1, result)

proc emitBatches(c: DepContext; live: seq[bool];
                 shared: seq[seq[int]]): seq[seq[int]] =
  ## emit's partition. Unlike `lower`/`cg` it takes the MAIN module too and, by
  ## default, puts every live node in one batch: emit owns no decisions, so
  ## there is nothing for a grouping to get wrong (see the rule that uses this).
  ## An explicit `-d:icBatchSize` reuses the shared partition instead, plus main,
  ## so the fan-out remains available to compare against.
  if isDefined(c.config, "icBatchSize"):
    result = shared
    if live.len > 0 and live[0]: result.add @[0]
  else:
    var all: seq[int] = @[]
    for i in 0 ..< c.nodes.len:
      if live[i]: all.add i
    # Render order is immaterial. The scanner can discover the same set in a
    # different order on a cold view and on a restored view.
    all.sort(proc(a, b: int): int = cmp(c.nodes[a].files[0].modname, c.nodes[b].files[0].modname))
    result = if all.len > 0: @[all] else: @[]

proc backendBatches(c: DepContext; live: seq[bool]; lowering = false): seq[seq[int]] =
  ## Partition the live non-main nodes into batches of node indices. The main
  ## module is never in one: it loads the whole program, so batching it with
  ## anything defeats the memory bound the per-module split exists to give.
  ##
  ## Contiguous runs of `c.nodes`, which is import-traversal order, so a batch's
  ## members tend to share dependencies and its union closure stays close to one
  ## member's. A smarter partition (by closure overlap, or by the dirty set on an
  ## incremental build) belongs here and nowhere else — every stage already takes
  ## whatever grouping this returns.
  var liveIdx: seq[int] = @[]
  for i in 0 ..< c.nodes.len:
    if live[i] and c.nodes[i].id != 0: liveIdx.add i
  # A consumer's lowering can mutate an iterator shared with another member.
  # Keep lowering isolated until its capture diagnostics are independent of
  # that order (tinlineiterunusedcapture). Codegen can share closure loading
  # independently. icBatchSize retains the experimental whole-pipeline override.
  let size = if lowering and not isDefined(c.config, "icBatchSize"): 1
             else: backendBatchSize(c.config, liveIdx.len)
  result = @[]
  var i = 0
  while i < liveIdx.len:
    var batch: seq[int] = @[]
    var j = i
    while j < liveIdx.len and batch.len < size:
      batch.add liveIdx[j]
      inc j
    result.add batch
    i = j

proc backendArgs(c: DepContext; forwarded: seq[string]): seq[string] =
  result = @["nifc", "--nimcache:" & c.backendDir]
  result.add semanticArgs(c.config)
  for i in countdown(c.config.searchPaths.high, 0):
    result.add "--path:" & c.config.searchPaths[i].string
  result.add forwarded

proc validateBackendView(c: DepContext; forwarded: seq[string]): bool =
  # A view can contain hard links to older semantics. Replay the producers'
  # configuration reads before nifmake makes any freshness decisions.
  if not dirExists(c.backendDir): return true
  # An interrupted transition must replay configuration reads again.
  removeFile(c.backendDir / "ic.view")
  let args = c.backendArgs(forwarded) & @["--icBackendStage:validate", c.config.projectFull.string]
  result = execShellCmd(quoteShellCommand(@[getAppFilename()] & args)) == 0

proc removeBackendCFiles(conf: ConfigRef; cfile: string) =
  for ext in ["", ".nif", ".stamp", CPartsExt, BackendActionsExt, BodyDepsExt]:
    removeFile(cfile & ext)
  var part = 0
  while true:
    let file = AbsoluteFile(if part == 0: cfile else: cPartFile(cfile, part))
    if part > 0:
      if not fileExists(file): break
      removeFile(file.string)
    removeFile(toObjFile(conf, file).string)
    removeFile(cfileHashFile(conf, file).string)
    inc part

proc generateBackendBuildFile(c: DepContext; forwardedArgs: seq[string]; manual = false): string =
  ## Per-module backend build file. One `nim_nifc` command template (the actual
  ## stage/module switches ride in each rule's `(args …)`), then the stages of
  ## the per-module backend as separate nifmake rules:
  ##   cg(per module) -> merge -> emit(per module) -> link
  ## Every module's semmed NIF is a leaf input (produced by the frontend run).
  ## `cg` emits a module's whole demanded closure into its `.c.nif`
  ## (emit-everywhere); `merge` picks one owner per duplicated definition across
  ## all `.c.nif`; `emit` renders each module's `.c` (dropping non-owned/dead
  ## bodies); `link` compiles and links every `.c` in one `callCCompiler`. The
  ## main module's `cg` depends on every other `.c.nif` because it reads their
  ## init/datInit meta heads to wire up NimMain, so it must run last.
  let previousCache = c.config.nimcacheDir
  c.config.nimcacheDir = AbsoluteDir(c.backendDir)
  defer: c.config.nimcacheDir = previousCache
  let nimcache = c.backendDir
  createDir(nimcache)
  result = nimcache / c.nodes[0].files[0].modname & ".backend.build.nif"

  let mainNif = c.nodes[0].files[0].nimFile
  # Honor `--out`/`--outdir`: `cmdIc`'s `setOutFile` populated `conf.outFile`
  # (the user's `--out`, or the default `<project><exeExt>`), so `absOutFile` is
  # the final link target — exactly what a whole-program `nim c` would produce.
  # The `link` child computes its own output from its project name, so the path
  # is also forwarded to it below.
  let exeFile = string(c.config.absOutFile)
  let mergeFile = nimcache / MergeDecisionFile

  # Per-node output paths.
  var cnifFiles = newSeq[string](c.nodes.len)
  var cFiles = newSeq[string](c.nodes.len)
  var tFiles = newSeq[string](c.nodes.len)
  # The `lower` stage writes a PROPER module NIF the cg/emit stages load via
  # `toNifFilename`, so its `.t.bif` lives at the suffix base in this program's
  # backend directory, rather than next to its generated `.c`.
  for i, node in c.nodes:
    cFiles[i] = backendCFile(c, node)
    cnifFiles[i] = cFiles[i] & ".nif"
    tFiles[i] = nimcache / node.files[0].modname & ".t.bif"

  # Only code-generate modules the real program actually reaches; statically
  # over-approximated nodes (e.g. `winlean` on Linux) are sem'd but not emitted.
  let live = computeLiveBackendNodes(c)
  let liveFile = nimcache / LiveModulesFile
  var liveArtifacts = initHashSet[string]()
  var semInputs = newSeq[string](c.nodes.len)
  var currentInputs = initHashSet[string]()
  for i, node in c.nodes:
    if not live[i]: continue
    liveArtifacts.incl cnifFiles[i]
    let suffix = node.files[0].modname
    let bif = c.semmedFile(node.files[0])
    if manual:
      # The frontend has yet to run. Its build file produces these digests.
      semInputs[i] = bif & ".sha1"
      continue
    semInputs[i] = nimcache / (suffix & ".semhash")
    currentInputs.incl semInputs[i]
    # The producer hashes the serialized BIF once. Freshness in this shared
    # workspace depends on its bytes, including when restoring an older view.
    let iface = c.ifaceFile(node.files[0])
    var hash = readFile(bif & ".sha1")
    if fileExists(iface): hash.add $secureHashFile(iface)
    if not fileExists(semInputs[i]) or readFile(semInputs[i]) != hash:
      writeFile(semInputs[i] & ".tmp", hash)
      moveFile(semInputs[i] & ".tmp", semInputs[i])

  if fileExists(liveFile):
    for path in lines(liveFile):
      if path notin liveArtifacts and path.parentDir == nimcache and
          path.endsWith(icCFileExt(c.config) & ".nif"):
        removeBackendCFiles(c.config, path[0 ..< path.len - ".nif".len])
  for file in walkFiles(nimcache / "*.semhash"):
    if file notin currentInputs:
      let stem = file.changeFileExt("")
      for ext in [".semhash", ".t.bif", ".t.bif" & BodyDepsExt]:
        removeFile(stem & ext)

  # The conservative no-interface-gate mode depends on all semantic inputs,
  # but listing them on every rule makes the build graph quadratic.
  let fullBifEdges = c.config.isDefined("icNoIfaceGate")
  let allSemInputs = nimcache / "ic.all.fingerprint"
  if fullBifEdges and not manual:
    var entries: seq[(string, string)] = @[]
    for i, node in c.nodes:
      if live[i]:
        entries.add (node.files[0].modname, readFile(semInputs[i]))
    entries.sort()
    let fingerprint = $secureHash($entries)
    if not fileExists(allSemInputs) or readFile(allSemInputs) != fingerprint:
      writeFile(allSemInputs & ".tmp", fingerprint)
      moveFile(allSemInputs & ".tmp", allSemInputs)

  var b = nifbuilder.open(result)
  defer: b.close()

  b.addHeader("nim ic", "nifmake")
  b.addTree "stmts"

  # Command template: `nifc --nimcache … --path … <forwarded> <per-rule args>
  # <project>`. The trailing `(args)` is filled per rule with the stage and
  # module switches; `(input 0)` is the project file.
  b.addTree "cmd"
  b.addSymbolDef "nim_nifc"
  b.addStrLit getAppFilename()
  for arg in c.backendArgs(forwardedArgs): b.addStrLit arg
  b.addTree "args"
  b.endTree()
  # The project file is a fixed command ARGUMENT, not a tracked input: backend
  # stages read NIFs (resolved by suffix), never the `.nim` source, so its
  # content cannot change any artifact. Passing it as `(input 0)` made its mtime
  # an input to every rule, so editing the main module's source re-fired the
  # whole backend.
  b.addStrLit mainNif
  b.endTree()

  template inputStr(s: string) =
    b.addTree "input"
    b.addStrLit s
    b.endTree()
  template outputStr(s: string) =
    b.addTree "output"
    b.addStrLit s
    b.endTree()

  # Discovered body dependencies: a `lower`/`cg` run records in a `.bodydeps`
  # sidecar the modules whose routine BODIES it read (an inlined iterator or
  # inline proc, an embedded foreign definition). A body edit changes no
  # importer's interface, so nothing else would re-run the stage for this
  # module; listing the NIFs it read last time as inputs does, like a
  # compiler's `-MD` depfile. The first build has no sidecar and runs anyway.
  var nodeBySuffix = initTable[string, int]()
  for i, node in c.nodes:
    if live[i]: nodeBySuffix[node.files[0].modname] = i
  proc bodyDeps(sidecar: string; batch: openArray[int]): seq[int] =
    result = @[]
    if not fileExists(sidecar): return
    for line in lines(sidecar):
      let j = nodeBySuffix.getOrDefault(line, -1)
      if j >= 0 and j notin batch and j notin result: result.add j

  # Without chained interface cookies, a foreign type layout can change
  # while an importer's own serialized references remain byte-identical.
  template lowerInputs(batch: seq[int]) =
    if manual:
      for i in 0 ..< c.nodes.len:
        if live[i]: inputStr semInputs[i]
    elif fullBifEdges:
      inputStr allSemInputs
    else:
      for i in batch: inputStr semInputs[i]

  # lower: one rule per module. Transforms (eventually) the routines the module
  # OWNS once, in the owner's id space, into `<module>.t.nif`, so the `cg` stage
  # reads them instead of re-deriving (which makes a closure `:env`'s identity
  # diverge across the parallel `cg` processes). Runs per module in parallel.
  # With interface gating, each module depends on its own semantic fingerprint
  # (including its chained interface cookie) and the foreign bodies it consumed.
  let batches = backendBatches(c, live)
  var expectedReads = initHashSet[string]()
  template stageRule(stage: string; batch: seq[int]) =
    var members: seq[string] = @[]
    for idx in batch: members.add c.nodes[idx].files[0].modname
    let readFile = backendReadFile(nimcache, stage, members)
    expectedReads.incl readFile
    outputStr readFile
    b.withTree "args":
      b.addStrLit "--icBackendStage:" & stage
      if members.len > 0: b.addStrLit "--icBackendModules:" & members.join(",")

  for batch in backendBatches(c, live, lowering = true):
    b.addTree "do"
    b.addIdent "nim_nifc"
    stageRule("lower", batch)
    lowerInputs(batch)
    var seen: seq[int] = @[]
    for idx in batch:
      for j in bodyDeps(tFiles[idx] & BodyDepsExt, batch):
        if j notin seen:
          seen.add j
          inputStr semInputs[j]
    for idx in batch:
      outputStr tFiles[idx]
      outputStr tFiles[idx] & BodyDepsExt
    b.endTree()
  # The main module is its own rule in every stage: it loads the whole program.
  block:
    let i = 0
    if live[i]:
      b.addTree "do"
      b.addIdent "nim_nifc"
      stageRule("lower", @[i])
      lowerInputs(@[i])
      for j in bodyDeps(tFiles[i] & BodyDepsExt, [i]):
        inputStr semInputs[j]
      inputStr liveFile
      outputStr tFiles[i]
      outputStr tFiles[i] & BodyDepsExt
      b.endTree()

  # lowered: the order-only barrier between the stages (see
  # `cnif.LoweredBarrierFile`). Its output never changes, so it orders every
  # `cg` after every `lower` without invalidating any of them.
  let barrierFile = nimcache / LoweredBarrierFile
  b.addTree "do"
  b.addIdent "nim_nifc"
  b.withTree "args":
    b.addStrLit "--icBackendStage:lowered"
  for i in 0 ..< c.nodes.len:
    if live[i]: inputStr tFiles[i]
  outputStr barrierFile
  outputStr barrierFile & ".stamp"
  b.endTree()

  # cg: one rule per module. Input is this module's OWN `.t.nif`. cg DOES read
  # its dependencies' `.t.nif`s at runtime (loadDepClosure); nifmake schedules
  # by dataflow, so the ordering comes from the `lowered` barrier, which every
  # cg lists — no need to list the closure for ordering. For
  # invalidation, a dependency's change reaches this module through its own
  # `.t.nif` (own `.s.nif` re-sem -> own `lower`); a foreign body this module
  # emit-everywhere'd but does not own is dropped by `emit` regardless, so a
  # stale copy here is harmless. The main module additionally depends on every
  # other `.c.nif` (it reads their init/datInit metas to wire up NimMain).
  for batch in batches:
    b.addTree "do"
    b.addIdent "nim_nifc"
    stageRule("cg", batch)
    for idx in batch:
      inputStr tFiles[idx]
    var seenCg: seq[int] = @[]
    for idx in batch:
      for j in bodyDeps(cFiles[idx] & BodyDepsExt, batch):
        if j notin seenCg:
          seenCg.add j
          inputStr tFiles[j]
    inputStr barrierFile
    for idx in batch:
      outputStr cnifFiles[idx]
      outputStr cFiles[idx] & BodyDepsExt
      # The module's C compile/link directives (`{.passL.}` etc.), recorded so
      # the `link` stage recovers them without loading the module graph. See
      # `replayer.writeBackendActions`.
      outputStr cFiles[idx] & BackendActionsExt
    b.endTree()
  block:
    let i = 0
    if live[i]:
      b.addTree "do"
      b.addIdent "nim_nifc"
      stageRule("cg", @[i])
      inputStr tFiles[i]
      for j in bodyDeps(cFiles[i] & BodyDepsExt, [i]):
        inputStr tFiles[j]
      inputStr barrierFile
      for j in 0 ..< c.nodes.len:
        if c.nodes[j].id != 0 and live[j]:
          inputStr cnifFiles[j]
      inputStr liveFile
      outputStr cnifFiles[i]
      outputStr cFiles[i] & BodyDepsExt
      outputStr cFiles[i] & BackendActionsExt
      b.endTree()

  # merge: read the live modules' `.c.nif`, write the ownership/liveness
  # decision. The list is handed over as a FILE (`LiveModulesFile`) because the
  # merge child is a separate process that never sees the build file: without it
  # merge globbed `*.c.nif` off the nimcache and so silently absorbed artifacts
  # belonging to some other program that shares the directory.
  block:
    var paths: seq[string] = @[]
    for file in liveArtifacts: paths.add file
    paths.sort()
    let manifest = paths.join("\n") & "\n"
    # OnlyIfChanged: its mtime is a merge input, so rewriting it every run would
    # re-fire merge (and, through the decision, every `emit`) on a no-op build.
    if not fileExists(liveFile) or readFile(liveFile) != manifest:
      writeFile(liveFile, manifest)
  b.addTree "do"
  b.addIdent "nim_nifc"
  stageRule("merge", @[])
  for i in 0 ..< c.nodes.len:
    if live[i]: inputStr cnifFiles[i]
  inputStr liveFile
  outputStr mergeFile
  b.endTree()

  # emit: render each module's `.c` from its `.c.nif` + the merge decision.
  #
  # ONE rule for everything, main included. emit is a pure function of a
  # `.c.nif` and the merge decision — `renderCFromArtifact` filters text and
  # touches no AST, and the stage loads no module graph at all — so batching it
  # cannot change what it produces, and measurement agrees: 67 processes and one
  # process give byte-identical `.c`, in 0.502 s versus 0.041 s. What that buys
  # is not the cold build (where 0.5 s serial is ~0.05 s across cores) but the
  # fire-all: every `emit` re-fires whenever `merge` rewrites the decision, which
  # is every edit that reaches the backend. That now costs one process start.
  #
  # `-d:icBatchSize:N` still splits it, for A/B-ing against the fan-out.
  for batch in emitBatches(c, live, batches):
    b.addTree "do"
    b.addIdent "nim_nifc"
    stageRule("emit", batch)
    # Inputs: each member's OWN `.c.nif` and the global merge decision. emit
    # reads nothing else — it derives its output paths rather than loading a
    # module graph. (It still re-fires for every module whenever `merge` rewrites
    # the decision file; making that incremental is a separate concern — though
    # batching is what makes the re-fire cheap.)
    for idx in batch:
      inputStr cnifFiles[idx]
    inputStr mergeFile
    for idx in batch:
      outputStr cFiles[idx]
      # The freshness proof for this rule; see nifbackend.generateEmitStage. The
      # `.c` alone cannot serve: it is written OnlyIfChanged, so a rule that ran
      # and produced identical bytes looks exactly like a rule that never ran.
      outputStr cFiles[idx] & ".stamp"
      # The extra C files of a split module, by name and content hash; see
      # `cnif.CPartsExt`. Content-stable, so it moves only when a part does.
      outputStr cFiles[idx] & CPartsExt
    b.endTree()

  # link: compile + link every emitted `.c` in one process.
  b.addTree "do"
  b.addIdent "nim_nifc"
  b.withTree "args":
    b.addStrLit "--icBackendStage:link"
    # The link child is its own `cmdNifC` process whose project is the main
    # module, so it would default the binary to `<maindir>/<main><exeExt>`.
    # Forward the resolved target so it writes exactly `exeFile` (`--out`'s
    # path splits back into outDir+outFile in the child).
    b.addStrLit "--out:" & exeFile
  var external = initHashSet[string]()
  for f in c.config.toCompile: external.incl f.cname.string
  for f in c.config.externalToLink: external.incl f
  for i in 0 ..< c.nodes.len:
    if live[i]:
      for f in externalBackendInputs(cFiles[i]): external.incl f
      inputStr cFiles[i]
      inputStr cFiles[i] & CPartsExt
      inputStr cFiles[i] & BackendActionsExt
  inputStr liveFile
  let linkReads = backendReadFile(nimcache, "link", [])
  for path in external:
    inputStr path
    # nifmake ignores missing inputs. Let the linker diagnose one that
    # disappeared, even if no surviving input is newer than the executable.
    if not fileExists(path): removeFile(linkReads)
  expectedReads.incl linkReads
  outputStr linkReads
  outputStr exeFile
  b.endTree()

  b.endTree()  # stmts
  for file in walkFiles(nimcache / "*.reads"):
    if file notin expectedReads: removeFile(file)

proc deriveFromSemDeps(c: var DepContext; afterRound: bool): bool =
  ## Fold every already-compiled module's `.s.deps` sidecar (its REAL post-sem
  ## imports, macro-generated ones included) back into the graph. Returns true
  ## if a confirmed (hard) node or edge was added; see below.
  ##
  ## Run BEFORE the first nifmake pass as well as after every frontend round.
  ## The static scanner cannot see `parseStmt("import dyn")`, so on the run that first hits
  ## it the frontend fails, this recovers the node, and the retry succeeds. But
  ## the graph is rebuilt from scratch on every `nim ic`, so on the NEXT run the
  ## frontend succeeds on round one — with `dyn` absent from the graph again,
  ## hence with no nifler/`nim m` rule of its own and no edge into its importer.
  ## Editing `dyn.nim` then changed nothing at all: the build silently reused the
  ## `.s.bif` from the run that discovered it. Seeding from the sidecars makes
  ## the discovery stick across runs.
  ##
  ## A sidecar reflects the last semantic pass. Its imports were taken by sem,
  ## so they are hard edges, even under a `when` the scanner cannot decide, as
  ## long as the sources it was produced from are unchanged. A stale sidecar's
  ## imports are only speculative: deferred, and rediscovered if sem still takes
  ## them. `afterRound`: scheduled modules whose sources changed have just
  ## been semmed again. Their sidecars are current even if unchanged content
  ## kept an old mtime. Newly discovered modules have not had their own rules
  ## run yet, so their cached sidecars still need source freshness checks.
  ## Only hard additions count as progress for the discovery loop, which
  ## defers speculative ones again. The cache subdirectory ensures every
  ## sidecar belongs to the current build configuration.
  # A discovered module's static scan can add guarded imports of its own.
  # Restore that module's cached semantic imports too, before pruning decides
  # those edges are only speculative. A snapshot of `nodes` loses the tail of
  # such import chains on warm builds where no semantic pass needs to run.
  let scheduledNodes = c.nodes.len
  var madeProgress = false
  var nextNode = 0
  while nextNode < c.nodes.len:
    let ni = nextNode
    inc nextNode
    # A deferred module was not semmed by the last round.
    if c.nodes[ni].deferred: continue
    let pair = c.nodes[ni].files[0]
    let deps = semDeps(c, pair)
    if (not afterRound or ni >= scheduledNodes) and deps.exists and
        fileExists(c.semmedFile(pair)):
      # Adding an older file earlier in the path can redirect even a generated
      # import. No input mtime need change. Drop the stale discovery evidence
      # before it can schedule a branch which will no longer be taken.
      let savedPaths = c.config.lazyPaths
      var changed = (deps.projectPath.len > 0 and deps.projectPath != c.config.projectPath.string) or
        (deps.invocation.len > 0 and deps.invocation !=
          invocationContext(c.config.projectFull.string, c.config.icPreparsedConfig))
      for (query, path) in deps.lookups:
        if c.config.resolveConfigPath(query) != path:
          changed = true
          break
      c.config.lazyPaths = savedPaths
      if changed:
        removeFile(c.semmedFile(pair))
        removeFile(c.semDepsFile(pair))
        continue
    let confirmed = (afterRound and ni < scheduledNodes) or
      semDepsAreCurrent(c.nodes[ni], deps)
    if confirmed and c.nodes[ni].specDeps.len > 0 and
        fileExists(c.semmedFile(c.nodes[ni].files[0])):
      # Sem finished, so the sidecar is the module's complete import set: a
      # speculative edge it does not list sits behind a guard that was false.
      # Keeping it can fold the import into this module's cycle group, whose
      # `nim m` then never compiles it -- every other importer waits forever
      # (`when defined(windows) and appType == "console": import exitprocs`
      # in syncio put exitprocs and locks into system's group).
      var real = initHashSet[int]()
      for p in deps.imports:
        real.incl c.processedModules.getOrDefault(c.toPair(p).modname, -1)
      var i = 0
      while i < c.nodes[ni].specDeps.len:
        let d = c.nodes[ni].specDeps[i]
        if d in real:
          inc i
        else:
          c.nodes[ni].specDeps.delete i
          c.nodes[ni].deps.delete c.nodes[ni].deps.find(d)
          # Only a scheduled module that is still missing needs the regrouped
          # graph; a deferred one was in no group.
          if not c.nodes[d].deferred and
              not fileExists(c.semmedFile(c.nodes[d].files[0])):
            madeProgress = true
    for p in deps.imports:
      let pair = c.toPair(p)
      var idx = c.processedModules.getOrDefault(pair.modname, -1)
      if idx == -1:
        if not fileExists(pair.nimFile): continue
        let newNode = Node(files: @[pair], id: c.nodes.len)
        if c.systemNodeId >= 0:
          newNode.deps.add c.systemNodeId
        if getsImplicitImports(c, pair.nimFile):
          for impId in c.implicitNodeIds:
            if impId != newNode.id: newNode.deps.add impId
        c.processedModules[pair.modname] = newNode.id
        c.nodes.add newNode
        idx = newNode.id
        traverseDeps(c, pair, newNode)
        if confirmed: madeProgress = true
      if idx != ni:
        if confirmed and (idx notin c.nodes[ni].deps or idx in c.nodes[ni].specDeps):
          madeProgress = true
        if not confirmed: inc c.speculating
        addDepEdge(c, c.nodes[ni], idx)
        if not confirmed: dec c.speculating
  result = madeProgress

iterator unsemmed(c: DepContext): string =
  ## The scheduled modules still lacking their semmed NIF.
  for node in c.nodes:
    if not node.deferred and not fileExists(c.semmedFile(node.files[0])):
      yield node.files[0].modname

proc allSemmed(c: DepContext): bool =
  ## Whether every scheduled module has its semmed NIF.
  result = true
  for _ in unsemmed(c): return false

proc commandIc*(conf: ConfigRef; frontendOnly = false) =
  ## Main entry point for `nim ic`. With `frontendOnly` (used by `nim track` for
  ## IDE queries) it runs only Phase 1 — the incremental nifler + `nim m`
  ## frontend that writes every module's `.s.bif` — and skips the whole-program
  ## backend (`nim nifc` -> C -> link), which a goto-def / find-usages scan does
  ## not need.
  when not defined(nimKochBootstrap):
    let nifler = findNifler()
    if nifler.len == 0:
      rawMessage(conf, errGenerated, "nifler tool not found. Install nimony or add nifler to PATH.")
      return

    # Resolve the `.nim` source first, exactly like `wantMainModule`. Without
    # this, an extensionless project arg (`nim ic path/to/foo`) resolves to a
    # same-named sibling that already exists — e.g. the ELF a prior `nim c`
    # left behind — and nifler chokes on the binary (`invalid token \127`,
    # ELF magic). `addFileExt` only appends when there is no extension.
    conf.projectFull = addFileExt(conf.projectFull, NimExt)
    let projectFile = conf.projectFull.string
    if not fileExists(projectFile):
      rawMessage(conf, errGenerated, "project file not found: " & projectFile)
      return

    # Create nimcache directory; start from a clean one when its format
    # stamp is absent or outdated (see `icFormatVersion`)
    let cacheDir = getNimcacheDir(conf).string
    let lock = lockIcCache(cacheDir)
    defer: close(lock)
    var c = DepContext(
      config: conf,
      linkArgsFile: cacheDir / "ic_link_args.txt",
      nifler: nifler,
      nodes: @[],
      processedModules: initTable[string, int](),
      includeStack: @[],
      systemNodeId: -1
    )

    let forwardedArgs = computeForwardedArgs(c)

    # Progress: like Nimony, nifmake draws one `[NN%]` line for the whole
    # build. The frontend owns 0..50%, the backend 51..100% and its run
    # (`--done`) closes the line with `[100%] done`. A discovery round after
    # the first one re-runs only the few modules that stopped for a macro
    # generated import; it stays at 50% so the bar never goes backwards.
    # Only on a terminal at the default verbosity (`--verbosity:2+` wants to
    # see each command) and not for `nim track`, an IDE query. While the bar
    # is up, the driver's own per-round hints and the children's per-module
    # hints are silenced, see `IcProgressEnv`.
    let progress = not frontendOnly and conf.verbosity == 1 and
      optHints in conf.options and isatty(stdout) and findNifmake().len > 0
    const frontendHi = 50
    let backendProgress = if progress: " --done:51,100" else: ""
    let savedNotes = (conf.notes, conf.mainPackageNotes, conf.foreignPackageNotes)
    if progress:
      putEnv(IcProgressEnv, "1")
      setNoteDefaults(conf, hintSuccess, false)
      setNoteDefaults(conf, hintExecuting, false)
    defer:
      if progress:
        delEnv(IcProgressEnv)
        (conf.notes, conf.mainPackageNotes, conf.foreignPackageNotes) = savedNotes

    let signature = configSignature(c, forwardedArgs)
    let base = $secureHash(configSignature(c, forwardedArgs, perModule = true))
    c.variantsDir = cacheDir / "modules" / base
    # Like Nimony, share source scans and imported semantics, while keeping each
    # program's backend outputs separate. Only the driver knows the config key;
    # children receive concrete input directories and an ordinary --nimcache.
    let activeSignature = cacheDir / "ic_build_args.txt"
    if not fileExists(activeSignature) or readFile(activeSignature) != signature:
      writeFile(activeSignature, signature)
    let configDir = cacheDir / "configs" / $secureHash(signature)
    let mainSuffix = moduleSuffix(projectFile, cast[seq[string]](conf.searchPaths))
    conf.icParsedDir = AbsoluteDir(cacheDir / "parsed")
    conf.icSemDir = AbsoluteDir(configDir / "sem")
    conf.icMainSemDir = AbsoluteDir(configDir / "sem" / "main" / mainSuffix)
    conf.icMainModules = @[mainSuffix]
    conf.nimcacheDir = conf.icSemDir
    c.argsFile = configDir / "ic_build_args.txt"
    c.backendDir = cacheDir / "backends" / base / $conf.backend / mainSuffix
    createDir(conf.icParsedDir.string)
    createDir(conf.nimcacheDir.string)
    let argsFile = configSignatureFile(c)
    if not fileExists(argsFile): writeFile(argsFile, signature)

    let linkArgs = c.backendDir & "\n" & projectFile & "\n" &
      conf.absOutFile.string & "\n"

    # Create root node for main project file
    let rootPair = c.toPair(projectFile)
    let rootNode = Node(files: @[rootPair], id: 0)
    c.nodes.add rootNode
    c.processedModules[rootPair.modname] = 0

    # model the system.nim dependency:
    let sysPair = toPair(c, (conf.libpath / RelativeFile"system.nim").string)
    if sysPair.modname != rootPair.modname:
      let sysNode = Node(files: @[sysPair], id: 1)
      c.nodes.add sysNode
      c.systemNodeId = sysNode.id
      rootNode.deps.add sysNode.id
      c.processedModules[sysPair.modname] = sysNode.id
      # Traverse system.nim's own dependency tree. `nim m system.nim` compiles
      # system's entire import closure from source in one process (none of it
      # can be precompiled: every module implicitly imports system) and writes
      # a NIF for each closure member. Every member also gets the implicit
      # dependency edge on system, so Tarjan folds the whole closure into
      # system's strongly-connected component and the build file contains a
      # single rule producing all of those NIFs. Without this traversal each
      # closure member that is also imported by an ordinary module got its own
      # `nim m` rule whose output silently OVERWROTE the system-written NIF
      # with freshly numbered type ids, leaving dangling type references (the
      # ids are baked into sysma2dyk.nif and into every module semchecked
      # against the first version) — "symbol has no offset" failures that
      # depended on nifmake's scheduling.
      traverseDeps(c, sysPair, sysNode)

    # Model `--import:X` switches (conf.implicitImports). Every ordinary module
    # is compiled with these implicitly imported, so each `nim m` child demands
    # the corresponding NIF. They are invisible to the static import scanner
    # (they come from config, not from `import` statements) and cannot be
    # discovered via `.s.deps` either: every module fails identically at import
    # resolution before recording anything, so there is no bootstrap. Seed them
    # up front like system.nim — create a node, traverse its closure, and record
    # its id so `processImport` adds the edge to every other module. (e.g. Nimbus
    # uses `--import:libbacktrace` together with `-d:nimStackTraceOverride`.)
    for imp in conf.implicitImports:
      let resolved = resolveImport(c, rootPair.nimFile, imp)
      if resolved.len == 0 or not fileExists(resolved): continue
      let impPair = toPair(c, resolved)
      if impPair.modname.len > 0 and impPair.modname notin c.processedModules:
        let impNode = Node(files: @[impPair], id: c.nodes.len)
        if c.systemNodeId >= 0: impNode.deps.add c.systemNodeId
        c.nodes.add impNode
        c.processedModules[impPair.modname] = impNode.id
        rootNode.deps.add impNode.id
        c.implicitNodeIds.add impNode.id
        traverseDeps(c, impPair, impNode)

    # Process dependencies
    traverseDeps(c, rootPair, rootNode)
    selectMainSemanticModules(c)

    # Cached imports belong to this configuration, including when returning to
    # a previously built one. Missing generated imports are discovered below.
    discard deriveFromSemDeps(c, afterRound = false)

    # An undecidable `when` does not justify compiling its imports. Defer them
    # until the importer confirms the branch during semantic analysis.
    pruneDeadSpeculative(c)
    selectMainSemanticModules(c)

    # Discovery via `.s.deps`: imports GENERATED by macros (chronicles builds
    # `import chronicles/textlines` via parseStmt from the chronicles_sinks
    # define) are invisible to the static scanner. Each `nim m` records the
    # imports it ACTUALLY resolved (static + macro-generated) into a
    # `.s.deps.nif` sidecar (ast2nif.writeSemDeps); a child that fails on a
    # not-yet-built import flushes it before erroring. We re-derive the graph
    # from those sidecars — adding any module the scanner missed, plus the edge
    # from its importer — and rerun; nifmake's mtime pruning keeps completed
    # work. A round that discovers nothing new but still fails is a real error.
    # The precompiled config drives every `nim m`/`nim nifc` child and the driver
    # itself (`ensureIcConfig` produced it and `loadConfigs` replayed it). If it
    # is not on disk something went wrong producing it — children would each
    # silently fall back to re-parsing the whole config chain — so refuse to
    # continue without it.
    if conf.icPreparsedConfig.len == 0 or not fileExists(conf.icPreparsedConfig):
      rawMessage(conf, errGenerated,
        "precompiled config missing: " & conf.icPreparsedConfig)
      return
    let nifmake = findNifmake()
    # Build the per-module rules concurrently: nifmake fans out all commands at
    # each DAG depth via execProcesses (defaults to all cores). Cold builds are
    # otherwise serial (one child at a time) and leave the machine idle. An
    # uncapped fan-out across many cores can exhaust RAM on a large project (each
    # `nim m`/`cg` child holds its own module graph), which nifmake's own `-j:N`
    # exists to bound. Concurrency is chosen (highest precedence first):
    #   * `-d:icNoParallel`      -> serial (readable, non-interleaved child output)
    #   * `-d:icJobs:N`          -> cap at N (legacy IC-tuning define)
    #   * `--parallelBuild:N`    -> cap at N (the standard Nim build-parallelism
    #                               flag; a no-op for `nim c` under IC, so we give
    #                               it meaning here — lets Nimbus devs pick their
    #                               own value without a `-d:` define)
    #   * otherwise              -> uncapped (all cores)
    let parallel =
      if isDefined(conf, "icNoParallel"): ""
      elif isDefined(conf, "icJobs"): " --parallel:" & conf.symbols["icJobs"]
      elif conf.numberOfProcessors > 0: " --parallel:" & $conf.numberOfProcessors
      else: " --parallel"

    # Phase 1 — frontend (nifler + `nim m`), run to a discovery fixpoint.
    # A sem worker can discover an import and exit successfully without producing
    # its BIF. Schedulers supporting deferred outputs withhold its descendants
    # for this round. Older nifmake versions still converge via allSemmed.
    let frontEnv = newStringTable(modeCaseSensitive)
    for key, value in envPairs(): frontEnv[key] = value
    frontEnv["NIFMAKE_DEFER_MISSING_OUTPUTS"] = "nim_m"
    var frontendOk = false
    # How many modules were still unsemmed after the previous round that
    # discovered nothing; see the rescheduling below.
    var lastPending = high(int)
    var round = 0
    while true:
      let buildFile = generateFrontendBuildFile(c, forwardedArgs)
      rawMessage(conf, hintSuccess, "generated: " & buildFile)
      if nifmake.len == 0:
        rawMessage(conf, hintSuccess, "run:" & " nifmake run" & parallel & " " & buildFile)
        # without nifmake we can only print the manual commands; emit the
        # backend's too (best effort — discovery cannot run) and stop. An IDE
        # query (`frontendOnly`) needs no backend, so skip it there.
        if not frontendOnly:
          # Manual runs have no driver between frontend and backend to validate
          # a shared workspace or prepare its content fingerprints.
          c.backendDir = configDir / "backend" / $conf.backend / mainSuffix
          let backendFile = generateBackendBuildFile(c, forwardedArgs, manual = true)
          rawMessage(conf, hintSuccess, "generated: " & backendFile)
          rawMessage(conf, hintSuccess, "run:" & " nifmake run" & parallel & " " & backendFile)
        return
      let frontendLo = if round == 0: 0 else: frontendHi
      let frontendProgress =
        if progress: " --progress:" & $frontendLo & ":" & $frontendHi
        else: ""
      inc round
      let cmd = quoteShell(nifmake) & " run" & parallel & frontendProgress & " " &
        quoteShell(buildFile)
      rawMessage(conf, hintExecuting, cmd)
      var args = @["run"]
      if parallel.len > 0: args.add parallel.strip
      args.add buildFile
      let child = startProcess(nifmake, args = args, env = frontEnv, options = {poParentStreams})
      let exitCode = try: waitForExit(child) finally: close(child)
      # A child that met an import no rule produced yet records it in its
      # `.s.deps`, removes its own NIF and exits successfully (see
      # `pipelines.compilePipelineModule`), so a clean exit is not enough.
      let discoveryPending = not allSemmed(c)
      # Re-derive from the post-sem deps of every node compiled so far. Imports
      # the static scanner missed become new nodes; the importer->import edge
      # the scanner could not see is added so the discovered module builds
      # first. Do this even when sem succeeded: a generated import may already
      # have a cached BIF, but still need a rule to check its sources and include
      # it in the backend graph. (Static-import edges are already present.)
      let discovered = deriveFromSemDeps(c, afterRound = true)
      # Imports taken from stale sidecars, and a discovered module's own
      # undecidable imports, are speculative: defer them like the initial scan's.
      if discovered:
        selectMainSemanticModules(c)
        pruneDeadSpeculative(c)
      if exitCode == 0 and not discoveryPending and not discovered:
        frontendOk = true
        break
      if not discovered and exitCode == 0:
        # Only the deferred-import stops happened, and they taught us nothing
        # new about the graph. That is not necessarily an error: a module can
        # stop for an import whose node and edge already exist but whose NIF
        # was missing when the module ran (e.g. the import stopped in the same
        # round, or it is loaded transitively through another module's NIF).
        # Just run the round again: nifmake reruns exactly the rules whose
        # semmed NIF is missing. Only give up when a round leaves at least as
        # many modules unsemmed as the previous one, so this terminates.
        var pending = 0
        for _ in unsemmed(c): inc pending
        if pending < lastPending:
          lastPending = pending
          continue
        var names: seq[string] = @[]
        for m in unsemmed(c): names.add m
        names.sort()
        rawMessage(conf, errGenerated,
          "ic: modules stopped for imports discovered during sem, but " &
          "rescheduling made no progress: " & names.join(", "))
        break
      if not discovered:
        # The children have already printed the real diagnostics. Adding an
        # `Error:` line of our own here made a build-system status the LAST error
        # in the stream, hiding the compiler's own message from anything that
        # reads the final error (testament's `errormsg:`, editors, CI log
        # scrapers) — every `reject`-style test under `nim ic` reported
        # "nifmake failed with exit code: 1" instead of what the compiler said.
        # The non-zero exit is what signals failure; this line is context.
        rawMessage(conf, hintExecuting,
          "nifmake reported failures (exit code " & $exitCode & ")")
        # Fail the run without printing an `Error:` of our own (see above): the
        # exit code is derived from `errorCounter`.
        inc conf.errorCounter
        break

    # Phase 2 — backend (whole-program `nim nifc`), run once over the now-final
    # graph. Kept a separate nifmake run so backend rebuilds are decided purely
    # by nifmake's input mtimes, independent of frontend discovery.
    # An IDE query (`frontendOnly`) stops after Phase 1: the `.s.bif` it scans
    # are all produced by the frontend; codegen + link would be wasted work.
    if frontendOk and not frontendOnly:
      let marker = c.backendDir / "ic.view"
      let view = $(conf.icSemDir.string, getCurrentDir())
      let sameView = fileExists(marker) and readFile(marker) == view
      if not sameView and not validateBackendView(c, forwardedArgs):
        inc conf.errorCounter
        return
      # The executable can live outside the selected cache and may have been
      # overwritten by another configuration, entry point or nimcache, leaving
      # a program newer than every input of the link rule. When it is not the
      # one recorded as this link's, remove it: a missing output makes nifmake
      # run the rule, and every module keeps its cached outputs.
      let exe = conf.absOutFile.string
      if not fileExists(c.linkArgsFile) or
          readFile(c.linkArgsFile) != linkArgs & programStamp(exe):
        if not tryRemoveFile(exe):
          rawMessage(conf, errGenerated, "cannot remove the program to relink: " & exe)
      let backendFile = generateBackendBuildFile(c, forwardedArgs)
      if not sameView:
        writeFile(marker & ".tmp", view)
        moveFile(marker & ".tmp", marker)
      rawMessage(conf, hintSuccess, "generated: " & backendFile)
      let cmd = quoteShell(nifmake) & " run" & parallel & backendProgress & " " &
        quoteShell(backendFile)
      rawMessage(conf, hintExecuting, cmd)
      let exitCode = execShellCmd(cmd)
      if exitCode != 0:
        rawMessage(conf, hintExecuting,
          "nifmake reported backend failures (exit code " & $exitCode & ")")
        inc conf.errorCounter
      else:
        let linked = linkArgs & programStamp(exe)
        if not fileExists(c.linkArgsFile) or readFile(c.linkArgsFile) != linked:
          writeFile(c.linkArgsFile, linked)
  else:
    rawMessage(conf, errGenerated, "nim ic not available in bootstrap build")
