#
#
#           The Nim Compiler
#        (c) Copyright 2026 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## The "cnif" artifact: the C code generator's output as a NIF file.
##
## This is deliberately *not* NIFC: the C text is kept verbatim (Nim's
## C-level machinery — exception handling in particular — is more refined
## than what NIFC models today; the gap can be closed incrementally later).
## The only structure the artifact adds is the part dead code elimination
## and generic-instance merging need:
##
## - raw C text as string literals
## - every *global* entity's C name as a `Symbol` token
## - every emitted proc definition as a `(cdef SymbolDef flags ...)` group
##
## The C generator marks names with control characters at the single place
## a global's C name is minted (`fillBackendName`) and emits a definition
## directive at the single place finished procs are appended; the marks then
## ride through all of the snippet composition untouched. This module turns
## the final marked module text into the `.c.nif` artifact and strips the
## marks for the actual `.c` output. Rendering C from the artifact is a
## plain token walk: string literals verbatim, symbols by name — which is
## also where a later merge step redirects losing generic instances.
##
## Marker scheme (cannot collide: C string literals escape control chars,
## and `\1`/`\31`/`\23` of cgen's postprocess directives are distinct):
##   \2 name \3                       a global's C name
##   \4 name \31 flags \31 nif \5     start of the definition of `name`;
##                                    `nif` is the defining symbol's NIF name
##                                    (empty for backend-minted symbols) so a
##                                    later run can re-demand the definition
##   \4 \5                            end of the definitions section
##   \4 \31 P \5                      start of the procs section: what
##                                    precedes it declares, what follows
##                                    defines (see `renderCPartsFromArtifact`)
##   \6 name \3                       an invisible use of `name`: a liveness
##                                    edge without C text, for references the
##                                    C text makes by a name it cannot mark

import std / [tables, sets, os, assertions, syncio, algorithm, hashes, strutils]
import "../dist/nimony/src/lib" / [nifbuilder, nifcoreparse, stringviews]
import "../dist/nimony/src/lib" / nifreader as rd

const
  CnifSymStart* = '\2'
  CnifSymEnd* = '\3'
  CnifDefStart* = '\4'
  CnifDefSep* = '\31'   # same separator char as cgen's postprocess directives
  CnifDefEnd* = '\5'
  CnifUseStart* = '\6'

proc cnifUse*(name: string): string {.inline.} =
  ## An invisible use of `name`: inside a definition it is a liveness edge,
  ## at the top level a root. It renders to no C text at all.
  CnifUseStart & name & CnifSymEnd

proc cnifUsesOf*(s: string): string =
  ## The marked names of the C snippet `s` as invisible uses: what makes a
  ## definition depend on code that it does not contain itself.
  result = ""
  var i = 0
  while i < s.len:
    if s[i] == CnifSymStart:
      let e = s.find(CnifSymEnd, i+1)
      if e < 0: break
      # `cnifUse` inlined: no temporary for the name
      result.add CnifUseStart
      for j in i+1..e: result.add s[j] # the name and its CnifSymEnd
      i = e + 1
    else:
      inc i

proc markCName*(name: string): string {.inline.} =
  CnifSymStart & name & CnifSymEnd

proc hasCnifMarks*(s: string): bool =
  for c in s:
    if c in {CnifSymStart, CnifSymEnd, CnifDefStart, CnifUseStart}: return true
  false

proc stripCnifMarks*(s: string): string =
  ## Removes the symbol marks (keeping the names) and the definition
  ## directives (entirely) so the result is plain C.
  if not hasCnifMarks(s): return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    case s[i]
    of CnifSymStart, CnifSymEnd:
      inc i
    of CnifDefStart:
      while i < s.len and s[i] != CnifDefEnd: inc i
      inc i # skip CnifDefEnd
    of CnifUseStart:
      while i < s.len and s[i] != CnifSymEnd: inc i
      inc i # skip CnifSymEnd
    else:
      result.add s[i]
      inc i

const
  CnifVersion* = "8"
    ## Artifact format version, stored in the meta head. Artifacts written
    ## by an older compiler lack the NIF names and the cref group the
    ## def-retention check needs (v2), the cdeps group the fine-grained
    ## reuse gate needs (v3), the type NIF names and cnif-marked extern
    ## RTTI references the typeinfo flavor of the def-retention check
    ## needs (v4), or the global-destructor name the main module's `cg`
    ## calls at teardown (v5), or deferred dynlib loader indices (v6), or the
    ## `(cprocs)` section marker that splitting a big module needs (v7), or
    ## the `(cuse)` invisible uses and the compilerprocs that are no longer
    ## roots by themselves (v8);
    ## `readCnifHeads` reports them as invalid so
    ## their TUs simply regenerate once.

proc cnifDefDirective*(name, flags, nifName: string): string =
  CnifDefStart & name & CnifDefSep & flags & CnifDefSep & nifName & CnifDefEnd

proc cnifEndDefs*(): string =
  CnifDefStart & CnifDefEnd

proc cnifProcsSection*(): string =
  ## Marks where the module's procs section starts. Everything before it is
  ## types, prototypes and data, so it can serve as the shared prologue of the
  ## extra C files a big module is split into.
  CnifDefStart & CnifDefSep & "P" & CnifDefEnd

proc writeCnifArtifact*(code: string; outfile: string;
                        initRequired = false; datInitRequired = false;
                        dataDefs: openArray[tuple[cname, nifname: string]] = [];
                        semmedNif = ""; moduleBase = ""; globalDtor = "";
                        implDeps: openArray[string] = [];
                        extensionLoaders = "") =
  ## Splits the marked module text into the `.c.nif` artifact.
  ## The artifact starts with a `(meta <flags> "semmedNif" "moduleBase"
  ## "version" "globalDtor" "extensionLoaders")` head — whether the module has
  ## an init/datInit proc ('i'/'d'), which semmed NIF it was generated from, the module's
  ## mangled base name (what `registerModuleToMain` and the reuse decision
  ## need when the TU is reused in a later run, possibly without the module
  ## ever being loaded again) and the C name of the module's global-destructor
  ## proc, if any (what the main module's `cg` calls at program teardown; see
  ## `cgen.genIcModuleDestroyGlobals`) — a `(cdata (SymbolDef StrLit)*)` group naming
  ## the data definitions (consts, globals, RTTI) the TU embeds together
  ## with their NIF names, a `(cref Ident*)` group naming every C name
  ## the TU references but does not define itself (what the def-retention
  ## check consults when some *other* TU regenerates), and a
  ## `(cdeps Ident*)` group naming the modules whose routine *bodies* this
  ## TU embeds (redirected defs, shared instances, hooks): the fine-grained
  ## reuse gate checks their `.impl.nif` cookies on top of the direct
  ## imports' `.iface.nif` cookies.
  # pre-pass: every marked name is a use, every definition directive (and
  # every data def) is a definition; external references = uses - defs
  var uses = initHashSet[string]()
  var defs = initHashSet[string]()
  block prePass:
    var i = 0
    while i < code.len:
      case code[i]
      of CnifSymStart:
        inc i
        var name = ""
        while i < code.len and code[i] != CnifSymEnd:
          name.add code[i]
          inc i
        inc i
        uses.incl name
      of CnifUseStart:
        inc i
        var name = ""
        while i < code.len and code[i] != CnifSymEnd:
          name.add code[i]
          inc i
        inc i
        uses.incl name
      of CnifDefStart:
        inc i
        var payload = ""
        while i < code.len and code[i] != CnifDefEnd:
          payload.add code[i]
          inc i
        inc i
        let sep = find(payload, CnifDefSep)
        if sep > 0: defs.incl payload[0..<sep]
        elif payload.len > 0: defs.incl payload
      else:
        inc i
  for d in dataDefs: defs.incl d.cname
  var crefs: seq[string] = @[]
  for u in uses:
    if u notin defs: crefs.add u
  sort crefs

  var b = nifbuilder.open(outfile)
  b.withTree "stmts":
    b.withTree "meta":
      var metaFlags = ""
      if initRequired: metaFlags.add 'i'
      if datInitRequired: metaFlags.add 'd'
      if metaFlags.len > 0: b.addIdent metaFlags
      else: b.addEmpty
      b.addStrLit semmedNif
      b.addStrLit moduleBase
      b.addStrLit CnifVersion
      b.addStrLit globalDtor
      b.addStrLit extensionLoaders
    b.withTree "cdata":
      for d in dataDefs:
        b.addSymbolDef d.cname
        b.addStrLit d.nifname
    b.withTree "cref":
      for r in crefs:
        b.addIdent r
    b.withTree "cdeps":
      for s in implDeps:
        b.addIdent s
    var raw = ""
    var inDef = false
    template flushRaw() =
      if raw.len > 0:
        b.addStrLit raw
        raw.setLen 0
    var i = 0
    while i < code.len:
      case code[i]
      of CnifSymStart:
        flushRaw()
        inc i
        var name = ""
        while i < code.len and code[i] != CnifSymEnd:
          name.add code[i]
          inc i
        inc i # skip CnifSymEnd
        b.addSymbol name, ""
      of CnifUseStart:
        flushRaw()
        inc i
        var name = ""
        while i < code.len and code[i] != CnifSymEnd:
          name.add code[i]
          inc i
        inc i # skip CnifSymEnd
        b.withTree "cuse":
          b.addSymbol name, ""
      of CnifDefStart:
        flushRaw()
        inc i
        var payload = ""
        while i < code.len and code[i] != CnifDefEnd:
          payload.add code[i]
          inc i
        inc i # skip CnifDefEnd
        if inDef:
          b.endTree()
          inDef = false
        if payload == CnifDefSep & "P":
          b.addTree "cprocs"
          b.endTree()
        elif payload.len > 0:
          let sep = find(payload, CnifDefSep)
          let name = if sep >= 0: payload[0..<sep] else: payload
          var flags = if sep >= 0: payload[sep+1..^1] else: ""
          var nifName = ""
          let sep2 = find(flags, CnifDefSep)
          if sep2 >= 0:
            nifName = flags[sep2+1..^1]
            flags = flags[0..<sep2]
          b.addTree "cdef"
          b.addSymbolDef name
          if flags.len > 0: b.addIdent flags
          else: b.addEmpty
          b.addStrLit nifName
          inDef = true
      else:
        raw.add code[i]
        inc i
    flushRaw()
    if inDef:
      b.endTree()
  b.close()

proc renderMarkedC*(code: string; live: HashSet[string]; dropped: var int): string =
  ## Renders the final C text from the marked module text: symbol marks are
  ## removed (keeping the names — a later merge step substitutes them here),
  ## and definitions whose name is not in `live` are dropped entirely. Each
  ## definition is self-delimiting (genProcAux emits an end directive right
  ## after the proc's text), so text written by other emitters is never part
  ## of a definition's span and survives unconditionally.
  result = newStringOfCap(code.len)
  var i = 0
  while i < code.len:
    case code[i]
    of CnifSymStart, CnifSymEnd:
      inc i
    of CnifUseStart:
      while i < code.len and code[i] != CnifSymEnd: inc i
      inc i # skip CnifSymEnd
    of CnifDefStart:
      var payload = ""
      inc i
      while i < code.len and code[i] != CnifDefEnd:
        payload.add code[i]
        inc i
      inc i # skip CnifDefEnd
      if payload.len > 0:
        let sep = find(payload, CnifDefSep)
        let name = if sep >= 0: payload[0..<sep] else: payload
        if name.len > 0 and name notin live:
          inc dropped
          # drop the definition's text: everything up to its end directive
          while i < code.len and code[i] != CnifDefStart: inc i
    else:
      result.add code[i]
      inc i

# ---- Liveness over the artifact -------------------------------------------

proc symOrIdentName(c: Cursor): string {.inline.} =
  if c.kind == Ident: strVal(c) else: symName(c)

type
  CnifHeads* = object
    ## The cheap-to-parse part of an artifact that a later run needs in
    ## order to reuse the TU without regenerating it.
    valid*: bool             ## file parsed, carries the meta head and has
                             ## the current format version
    initRequired*: bool
    datInitRequired*: bool
    semmedNif*: string       ## the semmed NIF this TU was generated from
    moduleBase*: string      ## the module's mangled base name
    globalDtor*: string      ## C name of the module's global-destructor proc
                             ## ("" when the module has no global destructors)
    extensionLoaders*: string ## deferred dynlib loader indices ('0'..'9')
    cdefs*: seq[tuple[cname, nifname: string]] ## the proc definitions
    cdata*: seq[tuple[cname, nifname: string]] ## the data definitions
    crefs*: seq[string]      ## C names referenced but not defined here
    cdeps*: seq[string]      ## module suffixes whose routine bodies this
                             ## TU embeds (impl-cookie gated on reuse)

proc readCnifHeads*(f: string): CnifHeads =
  ## Reads `(meta ...)`, `(cdata ...)`, `(cref ...)`, `(cdeps ...)` and the
  ## `(cdef ...)` head names from an artifact. Artifacts written by an older
  ## compiler (no meta head or a different format version) report
  ## `valid=false`.
  ##
  ## STREAMED, not parsed: the four head groups are the first children, but
  ## a `(cdef)` head sits in front of every definition's C text, so the whole
  ## file has to be lexed either way — and lexing is all this needs. Parsing
  ## the artifacts into token buffers with their own pools cost the main
  ## module's `cg`, which reads every other module's head for NimMain's init
  ## list, 86MB of heap for 266 artifacts totalling 99MB of C
  ## (`-d:icBNodeProf`, `CgInitdKB`), all of it for a few strings per file.
  result = CnifHeads()
  if not fileExists(f): return
  var r = rd.open(f)
  defer: rd.close(r)   # the reader mmaps the file; a leak keeps it locked on Windows
  discard rd.processDirectives(r)
  var tok = default(rd.ExpandedToken)
  rd.next(r, tok)
  if tok.tk != ParLe or tok.data != "stmts": return
  var version = ""
  var sawMeta = false

  template skipRest() =
    ## Consume up to and including the `)` that closes the group whose `(`
    ## has already been read, whatever is nested inside.
    var depth = 1
    while depth > 0:
      rd.next(r, tok)
      case tok.tk
      of ParLe: inc depth
      of ParRi: dec depth
      of EofToken: return
      else: discard

  while true:
    rd.next(r, tok)
    case tok.tk
    of EofToken, ParRi: break
    of ParLe:
      if tok.data == "meta":
        sawMeta = true
        var strIdx = 0
        var depth = 1
        while depth > 0:
          rd.next(r, tok)
          case tok.tk
          of ParLe: inc depth
          of ParRi: dec depth
          of EofToken: return
          of Ident:
            if depth == 1:
              for ch in rd.decodeStr(r, tok):
                if ch == 'i': result.initRequired = true
                elif ch == 'd': result.datInitRequired = true
          of StringLit:
            if depth == 1:
              let v = rd.decodeStr(r, tok)
              if strIdx == 0: result.semmedNif = v
              elif strIdx == 1: result.moduleBase = v
              elif strIdx == 2: version = v
              elif strIdx == 3: result.globalDtor = v
              elif strIdx == 4: result.extensionLoaders = v
              inc strIdx
          else: discard
      elif tok.data == "cdata":
        var depth = 1
        while depth > 0:
          rd.next(r, tok)
          case tok.tk
          of ParLe: inc depth
          of ParRi: dec depth
          of EofToken: return
          of SymbolDef:
            if depth == 1: result.cdata.add (rd.decodeStr(r, tok), "")
          of StringLit:
            if depth == 1 and result.cdata.len > 0:
              result.cdata[^1].nifname = rd.decodeStr(r, tok)
          else: discard
      elif tok.data == "cref" or tok.data == "cdeps":
        let isRef = tok.data == "cref"
        var depth = 1
        while depth > 0:
          rd.next(r, tok)
          case tok.tk
          of ParLe: inc depth
          of ParRi: dec depth
          of EofToken: return
          of Ident, Symbol, SymbolDef:
            if depth == 1:
              if isRef: result.crefs.add rd.decodeStr(r, tok)
              else: result.cdeps.add rd.decodeStr(r, tok)
          else: discard
      elif tok.data == "cdef":
        # fixed head: SymbolDef, flags (Ident or empty), NIF name StrLit;
        # everything after that is the definition's body text
        var state = 0
        var depth = 1
        while depth > 0:
          rd.next(r, tok)
          case tok.tk
          of ParLe: inc depth
          of ParRi: dec depth
          of EofToken: return
          else:
            if depth == 1:
              if state == 0:
                if tok.tk == SymbolDef:
                  result.cdefs.add (rd.decodeStr(r, tok), "")
                  state = 1
              elif state == 1: # the flags field
                state = 2
              elif state == 2: # the NIF name
                if tok.tk == StringLit and result.cdefs.len > 0:
                  result.cdefs[^1].nifname = rd.decodeStr(r, tok)
                state = 3
      else:
        skipRest()
    else:
      discard
  result.valid = sawMeta and version == CnifVersion

type
  CnifLiveness* = object
    defs*: int      ## proc definitions emitted across all modules
    liveDefs*: int  ## of those, reachable from the roots
    live*: HashSet[string] ## live C names
    broken*: bool

proc computeLiveFromCArtifacts*(files: openArray[string]): CnifLiveness =
  ## dce1-style mark&sweep over the C-shaped artifacts: a `(cdef ...)`
  ## group is a definition (flags 'x'/'c'/'m' — exportc, compilerproc,
  ## method/dispatcher — make it a root), names at the top level (data,
  ## globals, init code) are roots, names inside a group are its uses.
  ## Because the artifact is *fully lowered* output, no conservative
  ## modelling is needed: every call the C code contains is a token here.
  ##
  ## NB: mangled C names contain no dots, so NIF's text reader classifies
  ## them as `Ident` rather than `Symbol`; the dialect therefore treats
  ## Ident tokens as name uses. Inside a `(cdef ...)` the flags ident is
  ## the one immediately following the SymbolDef; everything after is a use.
  result = CnifLiveness(live: initHashSet[string]())
  var pool = newPool()
  var tags = newTagPool()
  let stmtsTag = tags.registerTag("stmts")
  let cdefTag = tags.registerTag("cdef")
  let cdataTag = tags.registerTag("cdata")
  let crefTag = tags.registerTag("cref")
  let cdepsTag = tags.registerTag("cdeps")
  let metaTag = tags.registerTag("meta")
  let cuseTag = tags.registerTag("cuse")
  var uses = initTable[string, HashSet[string]]()
  var roots = initHashSet[string]()
  var defs = initHashSet[string]()
  for f in files:
    if not fileExists(f):
      result.broken = true
      return
    var buf = parseFromFile(f, 1000, pool, tags)
    var c = beginRead(buf)
    if c.kind != TagLit or c.cursorTagId != stmtsTag:
      result.broken = true
      endRead(c)
      return
    c.loopInto:
      case c.kind
      of Symbol, Ident:
        roots.incl symOrIdentName(c)
        inc c
      of TagLit:
        if c.cursorTagId == metaTag or c.cursorTagId == cdataTag or
            c.cursorTagId == crefTag or c.cursorTagId == cdepsTag:
          # bookkeeping for TU reuse, irrelevant for liveness
          skip c
        elif c.cursorTagId == cdefTag:
          var owner = ""
          var flagsSeen = false
          c.loopInto:
            case c.kind
            of SymbolDef:
              owner = symName(c)
              defs.incl owner
              flagsSeen = false
              inc c
            of Symbol, Ident:
              let name = symOrIdentName(c)
              if not flagsSeen:
                # the flags field right after the SymbolDef
                flagsSeen = true
                for ch in name:
                  # 'd' marks a data definition (const/RTTI): never DCE'd, so it
                  # is a root whose body keeps its referenced procs live. A
                  # compilerproc ('c') is not a root: it is live when used,
                  # like in whole-program codegen
                  if ch in {'x', 'm', 'd'}:
                    roots.incl owner
                    break
              else:
                uses.mgetOrPut(owner, initHashSet[string]()).incl name
              inc c
            of DotToken:
              flagsSeen = true # empty flags field
              inc c
            of TagLit:
              if c.cursorTagId == cuseTag:
                c.loopInto:
                  if c.kind in {Symbol, Ident}:
                    uses.mgetOrPut(owner, initHashSet[string]()).incl symOrIdentName(c)
                  inc c
              else:
                skip c
            else:
              skip c
        else:
          c.loopInto:
            if c.kind in {Symbol, Ident}:
              roots.incl symOrIdentName(c)
              inc c
            else:
              skip c
      else:
        skip c
    endRead(c)
  # mark & sweep
  var work = newSeqOfCap[string](roots.len)
  for r in roots: work.add r
  while work.len > 0:
    let s = work.pop()
    if not result.live.containsOrIncl(s):
      if uses.hasKey(s):
        for dep in uses[s]:
          if dep notin result.live:
            work.add dep
  result.defs = defs.len
  for d in defs:
    if d in result.live: inc result.liveDefs

# ---- The merge stage: liveness + owner assignment -------------------------

type
  MergeDecision* = object
    ## What the per-module backend's `merge` stage computes from every
    ## module's `.c.nif` and what its `emit` stage consumes to render the
    ## final `.c` of one module.
    live*: HashSet[string]        ## globally reachable C names (dead cdefs
                                  ## are dropped from every module)
    owners*: Table[string, string] ## for each `'u'`-flagged (unique,
                                  ## externally-linked) definition, the single
                                  ## artifact base name allowed to embed its
                                  ## body; every other module prototypes it
    broken*: bool                 ## an artifact was missing or unparsable —
                                  ## the caller should fall back / regenerate
    defs*, liveDefs*: int

proc computeMergeDecision*(files: openArray[string]): MergeDecision =
  ## One pass over every `.c.nif`: the same mark&sweep as
  ## `computeLiveFromCArtifacts` plus, per definition, owner assignment.
  ##
  ## Each `cg` process emits the body of every definition it demands
  ## (emit-everywhere), so the same externally-linked definition appears in
  ## several artifacts. A `'u'` flag on the `(cdef ...)` marks those that need
  ## exactly one owner, assigned here across processes: the owner is the
  ## lexicographically smallest artifact that emits it — a pure function of the
  ## claimant set, hence stable across rebuilds. Definitions without `'u'`
  ## (inline procs, dispatchers) are `static`/main-only and emitted into every
  ## using TU, so they get no owner entry and are never deduplicated.
  result = MergeDecision(live: initHashSet[string](),
                         owners: initTable[string, string]())
  var pool = newPool()
  var tags = newTagPool()
  let stmtsTag = tags.registerTag("stmts")
  let cdefTag = tags.registerTag("cdef")
  let cdataTag = tags.registerTag("cdata")
  let crefTag = tags.registerTag("cref")
  let cdepsTag = tags.registerTag("cdeps")
  let metaTag = tags.registerTag("meta")
  let cuseTag = tags.registerTag("cuse")
  var uses = initTable[string, HashSet[string]]()
  var roots = initHashSet[string]()
  var defs = initHashSet[string]()
  for f in files:
    if not fileExists(f):
      result.broken = true
      return
    let owner = extractFilename(f)
    var buf = parseFromFile(f, 1000, pool, tags)
    var c = beginRead(buf)
    if c.kind != TagLit or c.cursorTagId != stmtsTag:
      result.broken = true
      endRead(c)
      return
    c.loopInto:
      case c.kind
      of Symbol, Ident:
        roots.incl symOrIdentName(c)
        inc c
      of TagLit:
        if c.cursorTagId == metaTag or c.cursorTagId == cdataTag or
            c.cursorTagId == crefTag or c.cursorTagId == cdepsTag:
          skip c
        elif c.cursorTagId == cdefTag:
          var ownerName = ""
          var flagsSeen = false
          var needsOwner = false
          c.loopInto:
            case c.kind
            of SymbolDef:
              ownerName = symName(c)
              defs.incl ownerName
              flagsSeen = false
              inc c
            of Symbol, Ident:
              let name = symOrIdentName(c)
              if not flagsSeen:
                flagsSeen = true
                for ch in name:
                  # a compilerproc ('c') is no root: live when used
                  if ch in {'x', 'm'}: roots.incl ownerName
                  # 'u' = unique proc (DCE'd), 'd' = data (never DCE'd, hence a
                  # root); both need a single owner across the emit-everywhere
                  # processes
                  elif ch == 'u': needsOwner = true
                  elif ch == 'd':
                    needsOwner = true
                    roots.incl ownerName
              else:
                uses.mgetOrPut(ownerName, initHashSet[string]()).incl name
              inc c
            of DotToken:
              flagsSeen = true # empty flags field
              inc c
            of TagLit:
              if c.cursorTagId == cuseTag:
                # invisible uses (`cnifUse`): edges without C text
                c.loopInto:
                  if c.kind in {Symbol, Ident}:
                    uses.mgetOrPut(ownerName, initHashSet[string]()).incl symOrIdentName(c)
                  inc c
              else:
                skip c
            else:
              skip c
          if needsOwner and ownerName.len > 0:
            # smallest claimant wins; ties impossible (one entry per name)
            let prev = result.owners.getOrDefault(ownerName, "")
            if prev.len == 0 or owner < prev:
              result.owners[ownerName] = owner
        else:
          c.loopInto:
            if c.kind in {Symbol, Ident}:
              roots.incl symOrIdentName(c)
              inc c
            else:
              skip c
      else:
        skip c
    endRead(c)
  var work = newSeqOfCap[string](roots.len)
  for r in roots: work.add r
  when defined(icWhyLive):
    var parent = initTable[string, string]()
  while work.len > 0:
    let s = work.pop()
    if not result.live.containsOrIncl(s):
      if uses.hasKey(s):
        for dep in uses[s]:
          if dep notin result.live:
            when defined(icWhyLive):
              if dep notin parent: parent[dep] = s
            work.add dep
  when defined(icWhyLive):
    for q in getEnv("IC_WHY_LIVE").split(','):
      var x = q
      var chain = x
      while parent.hasKey(x):
        x = parent[x]
        chain.add " <- " & x
      if x in roots: chain.add " [root]"
      stderr.writeLine "[whylive] ", chain
  result.defs = defs.len
  for d in defs:
    if d in result.live: inc result.liveDefs

const MergeDecisionFile* = "ic.backend.merge.nif"
const LoweredBarrierFile* = "ic.backend.lowered"
  ## Output of the `lowered` barrier rule, an input of every `cg` rule. A `cg`
  ## reads the `.t.bif` of its whole dependency closure, but declares only its
  ## own (a dependency's lowering change must not re-fire every importer's cg).
  ## nifmake schedules by dataflow, so without a declared edge a `cg` could run
  ## while a dependency's `lower` is still writing. The file's content never
  ## changes and it is written only if absent, so the edge orders without
  ## invalidating: an order-only dependency.
const CPartsExt* = ".parts"
  ## Beside a module's `.c`: the extra C files `emit` split it into, one per
  ## line with a content hash (see `renderCPartsFromArtifact`). Empty for a
  ## module that was not split; always written, as the `link` rule's input.

proc cPartFile*(cfile: string; k: int): string =
  ## The `k`th extra C file of a split module (`k >= 1`).
  let (dir, name, ext) = splitFile(cfile)
  result = dir / (name & "_p" & $k & ext)

proc cPartFiles*(cfile: string): seq[string] =
  ## The extra C files of `cfile`'s module, as listed by its `CPartsExt`
  ## manifest; empty if it was not split.
  result = @[]
  let manifest = cfile & CPartsExt
  if fileExists(manifest):
    for line in lines(manifest):
      let sp = line.rfind(' ')
      if sp > 0: result.add line[0 ..< sp]

const LiveModulesFile* = "ic.backend.live.txt"
  ## One `.c.nif` path per line: exactly the artifacts of the modules the CURRENT
  ## build graph considers live. The `merge` stage reads this instead of globbing
  ## `*.c.nif` off the nimcache, so a leftover artifact from an unrelated build
  ## that happens to share the cache directory cannot be merged in (which is what
  ## made a shared prebuilt cache unusable: merge picked owners in modules the
  ## program does not import, and the link then wanted their objects).
  ## Fixed name of the merge stage's output in the nimcache, read by `emit`.

proc writeMergeDecision*(outfile: string; d: MergeDecision) =
  ## Serializes the merge decision: `(merge (live Symbol*) (owners (own
  ## Symbol StrLit)*))`. C names are mangled (no dots) so they serialize as
  ## symbols; owner artifact base names go in string literals.
  var live: seq[string] = @[]
  for n in d.live: live.add n
  sort live
  var keys: seq[string] = @[]
  for k in d.owners.keys: keys.add k
  sort keys
  var b = nifbuilder.open(outfile)
  b.withTree "merge":
    b.withTree "live":
      for n in live: b.addSymbol n, ""
    b.withTree "owners":
      for k in keys:
        b.withTree "own":
          b.addSymbol k, ""
          b.addStrLit d.owners[k]
  b.close()

proc readMergeDecision*(f: string): MergeDecision =
  ## Reads back a `writeMergeDecision` file; `broken=true` if absent/unparsable.
  result = MergeDecision(live: initHashSet[string](),
                         owners: initTable[string, string]())
  if not fileExists(f):
    result.broken = true
    return
  var pool = newPool()
  var tags = newTagPool()
  let mergeTag = tags.registerTag("merge")
  let liveTag = tags.registerTag("live")
  let ownersTag = tags.registerTag("owners")
  let ownTag = tags.registerTag("own")
  var buf = parseFromFile(f, 1000, pool, tags)
  var c = beginRead(buf)
  if c.kind != TagLit or c.cursorTagId != mergeTag:
    result.broken = true
    endRead(c)
    return
  c.loopInto:
    if c.kind == TagLit and c.cursorTagId == liveTag:
      c.loopInto:
        if c.kind in {Symbol, Ident}:
          result.live.incl symOrIdentName(c)
          inc c
        else:
          skip c
    elif c.kind == TagLit and c.cursorTagId == ownersTag:
      c.loopInto:
        if c.kind == TagLit and c.cursorTagId == ownTag:
          var key = ""
          c.loopInto:
            if c.kind in {Symbol, Ident}:
              key = symOrIdentName(c)
              inc c
            elif c.kind == StrLit:
              if key.len > 0: result.owners[key] = strVal(c)
              inc c
            else:
              skip c
        else:
          skip c
    else:
      skip c
  endRead(c)

type
  CPiece = object
    text: string
    name: string        ## empty for raw text between definitions
    isDef, keep, isData, isUnique, isMethod: bool
    inProcs: bool       ## after the `(cprocs)` marker
    inPragma: bool      ## inside a `#pragma … push`/`pop` region

proc isMovableDef(p: CPiece): bool =
  ## A definition that may live in any of the module's C files: a unique
  ## (external linkage) proc body. Everything it refers to is declared before
  ## the procs section, which every part repeats.
  if not (p.isDef and p.keep and p.inProcs and p.isUnique) or
      p.isMethod or p.inPragma:
    return false
  var a = 0
  while a < p.text.len and p.text[a] in {' ', '\t', '\n', '\r'}: inc a
  var b = p.text.len - 1
  while b >= 0 and p.text[b] in {' ', '\t', '\n', '\r'}: dec b
  # a proc definition, not a statement or variable carrying the 'u' flag
  # (dynlib pointers and their loads do)
  result = b > a and p.text[b] == '}' and
    not p.text.continuesWith("static", a) and
    p.text.find('(', a) < p.text.find('{', a)

proc updatePragmaRegion(text: string; inPragma: var bool) =
  var i = 0
  while i < text.len:
    let push = min(text.find("push_options", i).uint, text.find("attribute push", i).uint)
    let pop = min(text.find("pop_options", i).uint, text.find("attribute pop", i).uint)
    if push == high(uint) and pop == high(uint): break
    if push < pop:
      inPragma = true
      i = int(push) + 1
    else:
      inPragma = false
      i = int(pop) + 1

proc readCPieces(artifact: string; d: MergeDecision; ownerId: string;
                 dropped: var int): seq[CPiece] =
  result = @[]
  if not fileExists(artifact): return
  var pool = newPool()
  var tags = newTagPool()
  let stmtsTag = tags.registerTag("stmts")
  let cdefTag = tags.registerTag("cdef")
  let cprocsTag = tags.registerTag("cprocs")
  var buf = parseFromFile(artifact, 1000, pool, tags)
  var c = beginRead(buf)
  if c.kind != TagLit or c.cursorTagId != stmtsTag:
    endRead(c)
    return
  var inProcs = false
  var inPragma = false
  var raw = ""
  template flushRaw() =
    if raw.len > 0:
      if inProcs: updatePragmaRegion(raw, inPragma)
      result.add CPiece(text: move raw, keep: true, inProcs: inProcs,
                        inPragma: inPragma)
      raw = ""
  c.loopInto:
    case c.kind
    of StrLit:
      raw.add strVal(c)
      inc c
    of Symbol, Ident:
      raw.add symOrIdentName(c)
      inc c
    of TagLit:
      if c.cursorTagId == cdefTag:
        flushRaw()
        # fixed head: SymbolDef, flags (Ident or empty), nifname StrLit; the
        # rest is the definition's body text. `state` counts past the head.
        var p = CPiece(isDef: true, keep: true, inProcs: inProcs,
                       inPragma: inPragma)
        var state = 0
        c.loopInto:
          if state == 0 and c.kind == SymbolDef:
            p.name = symName(c)
            state = 1
            inc c
          elif state == 1: # the flags field (one token: Ident/Symbol or empty)
            if c.kind in {Ident, Symbol}:
              for ch in symOrIdentName(c):
                if ch == 'u': p.isUnique = true
                elif ch == 'd': p.isData = true
                elif ch == 'm': p.isMethod = true
            state = 2
            inc c
          elif state == 2: # the NIF name (one StrLit) — decide keep here
            let owned = d.owners.getOrDefault(p.name, ownerId) == ownerId
            p.keep =
              if p.isData: owned                      # data: kept by its owner only
              elif p.isUnique: (p.name in d.live) and owned
              else: p.name in d.live                  # inline/dispatcher: per-TU
            if not p.keep: inc dropped
            state = 3
            inc c
          elif c.kind == TagLit: # `(cuse)`: no C text
            skip c
          else: # body tokens
            if p.keep:
              if c.kind == StrLit: p.text.add strVal(c)
              elif c.kind in {Symbol, Ident}: p.text.add symOrIdentName(c)
            inc c
        if p.keep: result.add p
      elif c.cursorTagId == cprocsTag:
        flushRaw()
        inProcs = true
        skip c
      else:
        # head groups (meta/cdata/cref/cdeps) carry no C text
        skip c
    else:
      inc c
  flushRaw()
  endRead(c)

proc renderCPartsFromArtifact*(artifact: string; d: MergeDecision; ownerId: string;
                               dropped: var int; partBytes = 0): seq[string] =
  ## The per-module backend's `emit` stage: render one module's final C from
  ## its `.c.nif` and the merge decision. String literals are emitted verbatim,
  ## symbols by name; a `(cdef ...)` body is dropped when the name is dead, or
  ## when it is a `'u'` unique definition this module does not own. The body's
  ## prototype lives in the surrounding raw text (cgen emits a forward
  ## declaration for every *used* proc, independent of where the body lands), so
  ## a dropped body still leaves a valid declaration — no synthesis needed. The
  ## head groups (meta/cdata/cref/cdeps) carry no C text.
  ##
  ## `partBytes > 0` splits a big module over several C files, because the C
  ## compiler's time on the module's single biggest file is otherwise the C
  ## phase's critical path (`sem.nim`'s: 19s at -O3, 5s in four parts). Result
  ## `[0]` is the module's `.c` minus the proc bodies moved out; every further
  ## entry repeats the declarations — everything before `(cprocs)`, rendered
  ## as a module that owns none of the data definitions, whose `extern`
  ## declarations precede them anyway — plus the kept inline procs, plus its
  ## share of the unique proc bodies. A body's part is a hash of its name, so
  ## an edit that changes one body recompiles one part.
  let pieces = readCPieces(artifact, d, ownerId, dropped)
  var movableBytes = 0
  var movableCount = 0
  for p in pieces:
    if isMovableDef(p):
      inc movableBytes, p.text.len
      inc movableCount
  let n = if partBytes <= 0 or movableBytes < partBytes + partBytes div 2: 1
          else: min((movableBytes + partBytes - 1) div partBytes, movableCount)
  result = newSeq[string](n)
  for p in pieces:
    let part = if n > 1 and isMovableDef(p): int(hash(p.name).uint mod n.uint)
               else: 0
    result[part].add p.text
  if n > 1:
    var prologue = ""
    for p in pieces:
      if isMovableDef(p): continue
      if not p.inProcs:
        if not p.isDef or not (p.isData or p.isUnique): prologue.add p.text
      elif p.isDef and not (p.isData or p.isUnique or p.isMethod):
        # an inline proc: `static` in C, `inline` in C++, so any file may
        # define it
        prologue.add p.text
    for k in 1 ..< n:
      var body = ""
      for p in pieces:
        if isMovableDef(p) and int(hash(p.name).uint mod n.uint) == k:
          body.add p.text
      result[k] = prologue & body

proc renderCFromArtifact*(artifact: string; d: MergeDecision; ownerId: string;
                          dropped: var int): string =
  ## `renderCPartsFromArtifact` without splitting.
  renderCPartsFromArtifact(artifact, d, ownerId, dropped)[0]
