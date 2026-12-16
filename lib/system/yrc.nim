#
# YRC: Thread-safe ORC (concurrent cycle collector).
# Same API as orc.nim. Destructors for refs run at collection time, not
# immediately on the last decRef.
# See yrc_proof.lean for a machine-checked (Lean 4) proof of the core
# invariants — garbage stability, validation soundness, capture partition
# disjointness, grace periods, fence mutual exclusion, deadlock freedom —
# yrc_tarjan_proof.lean for soundness AND completeness of the SCC
# deadness algorithm, and yrc_opt_proof.lean for the three optimizations
# that changed those invariants: SCC-uniform epoch ages, the demand-grown
# `gParSlots` pool, and deferred reclamation (`gPending`).
#
# ## Synchronization at a Glance
#
# Ref-field writes (`nimAsgnYrc`, `nimSinkYrc`) are LOCK-FREE: an atomic
# incRef of the new value, an atomic exchange of the slot, a deferred
# decRef of the old value enqueued into a stripe queue. The stripe queues
# have LOCK-FREE PRODUCERS — reserve a slot by fetch-add, then publish it
# (see the Stripe declaration for the inc/dec publication asymmetry); the
# per-stripe consumerLock only serializes drains against each other.
#
# Candidate roots are THREAD-LOCAL (gLocalRoots): draining a thread's
# stripe registers candidates locally, and the thread's own collections
# steal that buffer as their root slice — the common path from
# "suspicious dec" to "freed" never crosses a thread. Exiting threads
# spill their buffer to a global orphan list, adopted by the next
# collection anywhere. A cell sits in at most one buffer, guarded by an
# atomic test-and-set of inRootsFlag; buffered cells are forced live.
#
# Up to one collection PER THREAD runs CONCURRENTLY — with the mutators and with
# each other — each capturing a disjoint partition of the heap by CAS-ing
# a claim tag into the rootIdx header word. gMergeLock covers only the
# tag-slot claim and orphan adoption. All waiting (for a free slot, for a
# solo capture, for a grace period) is a bounded spin, then parking on
# gWaitCond.
#
# Seq mutations that change container structure (add/grow/setLen/shrink)
# announce themselves in the striped gSeqActive counters (seqs_v2.nim); a
# starting collection waits for those to drain (yrcGcFenceEnter) so its
# traversal never sees a torn len/payload pair or a freed payload. This
# fence is the only point where mutators delay a collector.
#
# ## The Write Barrier
#
# A concurrent trial-deletion collector needs a snapshot-at-the-beginning
# (Yuasa) barrier: every reference-set change since the collection started
# must be observable at commit time. YRC gets this FOR FREE from its
# deferred RC machinery:
#
# * Removing an edge enqueues the old value into `toDec` — and because the
#   dec is deferred, the rc word keeps counting the removed reference until
#   the *next* collection's merge: deletions can only make the captured
#   graph look MORE alive, never less.
# * Stack copies enqueue into `toInc` (buffered incs).
# * Direct rc mutations (`nimAsgnYrc`'s incRef, queue drains, overflow
#   incs) are atomic RMWs — globally visible when they retire, which the
#   commit-time rc validation relies on.
#
# So the commit-time validation is:
#   1. Any cell sitting in a `toInc`/`toDec` queue had its reference set
#      changed during capture: its SCC is "dirty" and must not be freed
#      this round (the entries stay queued; the next merge re-registers
#      them as candidate roots).
#   2. Any dead-classified member whose rc word changed since capture saw a
#      direct incRef: a mutator published a new reference to it. Abort.
# Everything else was garbage when the collection started, and garbage is
# stable: nothing can reach it, so nothing can resurrect or mutate it.
# Aborted SCCs cost nothing (capture never writes to the heap) and are
# re-registered for the next round.
#
# ## The Collection Algorithm
#
# Instead of the classic trial-deletion three-pass dance (markGray / scan /
# collectWhite) which mutates the rc words in place, collection is split
# into three phases that leave the heap untouched until the outcome is
# decided:
#
# 1. Capture: one Tarjan SCC traversal over everything reachable from the
#    candidate roots. Node -> dense index lookup is O(1) without hashing:
#    the spare `rootIdx` header word (a full int64 on every target so the
#    concurrent claim and epoch-stamp packing work identically on 32-bit
#    archs) is CAS-claimed with the collection's tag packed with the
#    discovery index; stale tags of retired collections never need
#    clearing. Per-cell data lives in one record array indexed by that
#    discovery index; per-SCC data in one record array indexed by SCC id.
#
# 2. Deadness: pure array work on the captured SCC condensation, no heap
#    access. An SCC is garbage iff it has no references beyond its internal
#    ones and no live SCC points to it:
#       external(S) = sum(refcounts of members) - internal edges - edges
#                     from garbage SCCs
#    Tarjan emits SCCs sinks-first, so one linear scan in reverse emission
#    order settles every SCC (sources before their targets).
#
# 3. Validate & commit: after validation (dirty peek + rc recheck, with
#    demotions propagated to captured cross targets) and a grace period
#    (foreign captures may still hold stale slot snapshots), only members
#    of dead SCCs are touched. Every slot of a dead member is nil'ed;
#    slots pointing at survivors decrement the survivor's rc for real
#    (edges inside the dead group die with the group). Then the members
#    are destroyed and freed — the slots are nil by the time destructors
#    run, so destructors cannot re-enter the decRef machinery for the
#    already-processed edges. When everything captured died and no
#    cross-collection or pruned edge was seen, nil+free fuse into a
#    single pass.
#
# This structure visits each edge at most twice (capture + commit of the
# dead subset) instead of up to three times, and — because the outcome is
# decided on captured data and the heap is only written in commit —
# capture runs OPTIMISTICALLY, concurrent with mutators and with other
# collections, with the validation above as the safety net.
#
# ## Generational Epoch Stamps
#
# Commit re-stamps the cells it PROVED live with the current epoch and
# their survival age (same rootIdx word, in a namespace disjoint from the
# claim tags). Within that epoch, captures treat a stamped DESCENDANT of
# promoted age as an opaque live external and do not descend: long-lived
# structures are traced once per epoch instead of once per collection,
# while die-young data — never promoted — is never deferred. Roots always
# bypass stamps (every death has a dec-witness that gets registered, and
# registered cells are always scanned as roots), and explicit full
# collects advance the epoch first, staying exhaustive.
#
# Young→old edges are generational: when commit frees a dead cell and
# `trialDec`s a stamped survivor, it does NOT re-root that survivor for the
# current epoch unless the dec drove its RC to zero (a true death blow).
# Live old graphs just lose the young reference and stay pruned. An old
# *cycle* whose last external refs were young is remembered in the
# thread's `gCtx.genSuspects` buffer and promoted to the root set when the
# epoch advances — the major-collection half of the generational scheme.
# That buffer is a candidate buffer like `gLocalRoots` and takes the same
# `inRootsFlag` token: it both dedupes the entry and keeps the cell alive
# (forced live if captured, refused by `free`) until the flush. Marking the
# stamp word instead does not work — `claimCell` CASes the whole word to
# its tag on capture, losing the mark while the list entry survives.
# Floating garbage is thus bounded by ~1 epoch.
#
# ## Why No Lost Objects
#
# The collector only frees *closed cycles* — subgraphs where every
# reference to every member comes from within the group, with zero external
# references. To mutate the graph a mutator must hold a reference to some
# object; every way of obtaining or dropping such a reference leaves a
# trace the commit validation observes: a direct atomic incRef (rc-delta
# check), a buffered inc/dec in the stripe queues (dirty check), or a heap
# edge that capture traversed (classified live). Snapshot-garbage is
# unreachable, leaves no such traces, and is freed on the first attempt.

{.push raises: [].}

include cellseqs_v2

when not defined(nimony): # nimony's system brings a spinning Lock/Cond
  import std/locks

const
  NumStripes = 64
  QueueSize {.intdefine.} = 256   # override with -d:QueueSize=N

  # rc-word flag bits, layout shared with ORC. YRC does no tricolor
  # marking; colorMask survives only for the debug printout.
  maybeCycle = 0b100
  inRootsFlag = 0b1000
  regLostFlag = 0b001
    ## A registration attempt found `inRootsFlag` held by a slice in flight
    ## (`inSliceFlag`): the slice keeps the flag only until its capture ends,
    ## and its capture may have read the rc from before the change this
    ## registration reports. The slice's owner turns the mark back into a
    ## registration (see `releaseSliceFlags`).
  inSliceFlag = 0b010
    ## `inRootsFlag` is held by a stolen slice whose capture has not ended.
    ## A resting buffer loses nothing to a failed registration: its cells
    ## are captured with a fresh rc later. Marking those too made a kept
    ## cell re-mark itself every round, and GC_runOrc never went quiet.
  colorMask = 0b011
  logOrc = defined(nimArcIds)

type
  TraceProc = proc (p, env: pointer) {.nimcall, gcsafe, raises: [].}

# Direct atomic incRefs are the default: `nimAsgnYrc` already increments that
# way, and commit-time rc validation observes them. Define `nimYrcIncQueue`
# to also buffer incRefs in the stripe queues (matching deferred decs); the
# collector then peeks `toInc` at commit. `nimYrcDirectIncs` is kept as an
# explicit alias for the default.
const useIncQueue = defined(nimYrcIncQueue) and not defined(nimYrcDirectIncs)

# With lock-free ref assignments, rc words are mutated concurrently with the
# collector (direct atomic incRefs), so all collector-side rc accesses must
# be atomic whenever threads exist.
const useAtomicRc = not useIncQueue or hasThreadSupport

when useAtomicRc:
  template color(c: Cell): int = atomicLoadN(addr c.rc, ATOMIC_ACQUIRE) and colorMask
  template loadRc(c: Cell): int = atomicLoadN(addr c.rc, ATOMIC_ACQUIRE)
  template trialDec(c: Cell) =
    discard atomicFetchAdd(addr c.rc, -rcIncrement, ATOMIC_ACQ_REL)
  template trialInc(c: Cell) =
    discard atomicFetchAdd(addr c.rc, rcIncrement, ATOMIC_ACQ_REL)
  template rcClearFlag(c: Cell; flag: int) =
    block:
      var expected = atomicLoadN(addr c.rc, ATOMIC_RELAXED)
      while true:
        let desired = expected and not flag
        if atomicCompareExchangeN(addr c.rc, addr expected, desired, true,
                                   ATOMIC_ACQ_REL, ATOMIC_RELAXED):
          break
  template rcTestSetFlag(c: Cell; flag: int): bool =
    ## Atomically set `flag`; evaluates to true iff THIS call set it (it
    ## was clear). Candidate registration must win this race so that a
    ## cell sits in at most one candidate buffer.
    block:
      var expected = atomicLoadN(addr c.rc, ATOMIC_RELAXED)
      var won = false
      while (expected and flag) == 0:
        if atomicCompareExchangeN(addr c.rc, addr expected, expected or flag,
                                   true, ATOMIC_ACQ_REL, ATOMIC_RELAXED):
          won = true
          break
      won
  template rcSetFlag(c: Cell; flag: int) =
    discard atomicFetchOr(addr c.rc, flag, ATOMIC_ACQ_REL)
  template rcRegisterOrMarkLost(c: Cell): bool =
    ## `rcTestSetFlag(c, inRootsFlag)`, except that losing the race to a
    ## slice in flight sets `regLostFlag` in the SAME CAS: a separate store
    ## could land after the slice released the flag, losing the mark too.
    block:
      var expected = atomicLoadN(addr c.rc, ATOMIC_RELAXED)
      var won = false
      while true:
        let desired = if (expected and inRootsFlag) == 0: expected or inRootsFlag
                      elif (expected and inSliceFlag) != 0: expected or regLostFlag
                      else: expected
        if desired == expected: break
        if atomicCompareExchangeN(addr c.rc, addr expected, desired, true,
                                   ATOMIC_ACQ_REL, ATOMIC_RELAXED):
          won = (expected and inRootsFlag) == 0
          break
      won
  template rcReleaseSliceFlag(c: Cell): bool =
    ## Give up a slice entry's `inRootsFlag` unless a registration was lost
    ## to it meanwhile; then keep the flag (true) and only drop the mark.
    ## ONE CAS: a registration landing between two separate stores would
    ## find the flag still set, mark the cell, and then lose that mark too.
    block:
      var expected = atomicLoadN(addr c.rc, ATOMIC_RELAXED)
      while true:
        let desired = if (expected and regLostFlag) != 0:
                        expected and not (regLostFlag or inSliceFlag)
                      else: expected and not (inRootsFlag or inSliceFlag)
        if atomicCompareExchangeN(addr c.rc, addr expected, desired, true,
                                   ATOMIC_ACQ_REL, ATOMIC_RELAXED):
          break
      (expected and regLostFlag) != 0
else:
  template color(c: Cell): int = c.rc and colorMask
  template loadRc(c: Cell): int = c.rc
  template trialDec(c: Cell) = c.rc = c.rc -% rcIncrement
  template trialInc(c: Cell) = c.rc = c.rc +% rcIncrement
  template rcClearFlag(c: Cell; flag: int) = c.rc = c.rc and not flag
  template rcTestSetFlag(c: Cell; flag: int): bool =
    block:
      let won = (c.rc and flag) == 0
      if won: c.rc = c.rc or flag
      won
  template rcSetFlag(c: Cell; flag: int) = c.rc = c.rc or flag
  template rcRegisterOrMarkLost(c: Cell): bool =
    block:
      let won = (c.rc and inRootsFlag) == 0
      if won: c.rc = c.rc or inRootsFlag
      elif (c.rc and inSliceFlag) != 0: c.rc = c.rc or regLostFlag
      won
  template rcReleaseSliceFlag(c: Cell): bool =
    block:
      let kept = (c.rc and regLostFlag) != 0
      c.rc = c.rc and not (inSliceFlag or (if kept: regLostFlag else: inRootsFlag))
      kept

const
  optimizedOrc = false

# ---------------- side structure for capture ----------------

type
  RawSeq[T] = object
    ## growable array of plain scalars, allocation idiom as in CellSeq
    len, cap: int
    d: ptr UncheckedArray[T]

proc resize[T](s: var RawSeq[T]; minCap: int) =
  s.cap = max(minCap, s.cap div 2 +% s.cap)
  let newSize = s.cap *% sizeof(T)
  when compileOption("threads"):
    s.d = cast[ptr UncheckedArray[T]](reallocShared(s.d, cast[Natural](newSize)))
  else:
    s.d = cast[ptr UncheckedArray[T]](realloc(s.d, cast[Natural](newSize)))

proc add[T](s: var RawSeq[T]; v: T) {.inline.} =
  if s.len >= s.cap: resize(s, s.len +% 1)
  s.d[s.len] = v
  s.len = s.len +% 1

proc addUnchecked[T](s: var RawSeq[T]; v: T) {.inline.} =
  ## `add` without the capacity branch; the caller guarantees the room.
  ## Used by `claimCell`, which reserves for all four of its arrays at once.
  s.d[s.len] = v
  s.len = s.len +% 1

proc pop[T](s: var RawSeq[T]): T {.inline.} =
  s.len = s.len -% 1
  result = s.d[s.len]

proc init[T](s: var RawSeq[T]; cap: int = 256) =
  s.len = 0
  s.cap = cap
  when compileOption("threads"):
    s.d = cast[ptr UncheckedArray[T]](allocShared(cast[Natural](s.cap *% sizeof(T))))
  else:
    s.d = cast[ptr UncheckedArray[T]](alloc(cast[Natural](s.cap *% sizeof(T))))

proc deinit[T](s: var RawSeq[T]) =
  if s.d != nil:
    when compileOption("threads"):
      deallocShared(s.d)
    else:
      dealloc(s.d)
    s.d = nil
  s.len = 0
  s.cap = 0

proc setLenZeroed[T](s: var RawSeq[T]; n: int) =
  if s.cap < n: resize(s, n)
  s.len = n
  zeroMem(s.d, n *% sizeof(T))

type
  TraceEntry = object
    ## (slot, value) snapshot taken at trace time. The value is read exactly
    ## once: `nimTraceRefDyn` derives the type descriptor from it, so using
    ## the snapshot everywhere guarantees descriptor and value always match
    ## even when a mutator concurrently overwrites the slot.
    slot: ptr pointer
    val: pointer

  TarjanFrame = object
    u: int32     # dense index of the cell this frame belongs to
    ebase: int32 # edges.len when this cell's frame was pushed
    base: int    # traceStack.len before this cell's trace ran

  CaptureRec = object
    ## per captured cell, position == Tarjan discovery index; one record so
    ## a node costs a single append during the DFS. Kept at 32 bytes: this
    ## is the hottest array in the capture DFS, so cold data that is read at
    ## most once per survivor (e.g. the survival age) stays in a side array.
    cell: Cell
    desc: PNimTypeV2
    rcWord: int               # rc word as captured
    lowlink: int32
    selfRefs: int32           # self edges, folded out of the edge array

  SccRec = object
    ## per SCC of the condensation; the deadness pass reads all of these
    ## fields together, so one record per SCC beats parallel arrays. The
    ## array carries a sentinel record at [nScc]: memStart/crossOff are
    ## prefix offsets, an SCC's slice is [s]..<[s+1].
    sumRefs: int              # sum of member reference counts
    internal: int             # number of intra-SCC edges
    deadIn: int               # number of edges from dead SCCs
    memStart: int32           # offset into sccMembers
    crossOff: int32           # offset into crossTgt (cross edges by source)
    flags: uint8

  CaptureBufs = object
    ## side structure of a collection; per collector thread (gCap is a
    ## threadvar) and persistent across collections, so that frequent
    ## small collections don't pay per-collection allocations
    recs: RawSeq[CaptureRec]
    sccIdx: RawSeq[int32]     # per captured cell: its SCC, -1 while the cell
                              # is on the Tarjan stack. Deliberately NOT a
                              # CaptureRec field: it is read once per captured
                              # EDGE, and a 4-byte stride keeps that array
                              # L1-resident where a 32-byte record stride would
                              # miss on almost every edge.
    tstack: RawSeq[int32]
    frames: RawSeq[TarjanFrame]
    edges: RawSeq[int32]      # PENDING out-edge targets (dense indices) of the
                              # SCCs still being built. An SCC's edges are
                              # classified and dropped the moment it is emitted
                              # (see `capture`), so this stays proportional to
                              # the DFS frontier, not to the captured graph.
    sccs: RawSeq[SccRec]
    sccMembers: RawSeq[int32]
    crossTgt: RawSeq[int32]
    crossPend: CellSeq[Cell]  # our cells with an edge into another active collection
    prunedSrc: RawSeq[int32]  # dense indices of cells with pruned out-edges
    prunedTgt: CellSeq[Cell]  # epoch-stamped targets we did not descend into
    ages: RawSeq[int32]       # per captured cell: captures survived so far
    slots: RawSeq[ptr pointer]
      ## Field addresses seen in capture. The allDead commit path nils these
      ## without re-tracing (dead cells are immutable, so the snapshot is
      ## exact). The mixed path still re-traces — it needs live target
      ## classification, and keeping full (slot,tgt,desc) logs in the DFS
      ## hot path cost more than the re-trace saved.

  GcEnv = object
    traceStack: CellSeq[TraceEntry]
    toFree: CellSeq[Cell]
    nScc: int
    nDeadScc: int
    nAborted: int
    freed, touched: int
    keepThreshold: bool

var gCap {.threadvar.}: CaptureBufs

const
  flagDead = 1'u8
  flagForcedLive = 2'u8
  flagDirty = 4'u8   # a member's reference set changed during capture
  flagPruned = 8'u8  # an out-edge was pruned via an epoch stamp: a "live"
                     # verdict may lean on stale stamps, keep it examinable

when defined(nimony):
  # Nimony's type descriptor is a single compiler-generated "cell operation":
  # `desc(cell, env)` traces the payload into `env`, `desc(cell, nil)` destroys
  # the payload and frees the cell.
  proc trace(s: Cell; desc: PNimTypeV2; j: var GcEnv) {.inline.} =
    desc(s, addr(j))
else:
  proc trace(s: Cell; desc: PNimTypeV2; j: var GcEnv) {.inline.} =
    if desc.traceImpl != nil:
      var p = s +! sizeof(RefHeader)
      cast[TraceProc](desc.traceImpl)(p, addr(j))

# The spare rootIdx header word (unused by YRC's root registration, which
# relies on inRootsFlag) doubles as the capture claim: it packs the owning
# collection's tag with the cell's dense discovery index. Collections run
# CONCURRENTLY — one slot per collecting thread, see gParSlots — each
# capturing a disjoint partition of the heap: the first collection to CAS
# its tag into a cell owns it; everyone else treats the cell as an opaque
# survivor. Stale tags (from retired
# collections) never need clearing, they are simply reclaimable.
#
# The word does double duty a second time: commit re-stamps proven-live
# cells with the current EPOCH (high-word namespace disjoint from tags, so
# the claim protocol is unchanged). Within the same epoch a capture treats
# a stamped DESCENDANT as an opaque live external and does not descend —
# long-lived live structures are traced once per epoch instead of once per
# collection. Roots always bypass the stamp: every death has a dec-witness
# that gets registered, and registered cells are always scanned as roots.
type
  CollCtx = object
    ## This thread's collector context, in ONE threadvar rather than one per
    ## field. macOS resolves every `{.threadvar.}` access through a
    ## `tlv_get_addr` thunk — an indirect call, not a register-relative load
    ## — so N separate threadvars cost N calls in a function while N fields
    ## of one cost ONE. The hot collector paths hoist `addr gCtx` once and
    ## pass the pointer down; `claimCell` (entered once per captured cell)
    ## and `rememberGenSuspect` (once per young→old dec) resolve no TLS at
    ## all. Add new collector-thread state HERE rather than as a fresh
    ## threadvar, or that win is given straight back.
    ##
    ## `tag`/`slot`/`epochStamp`/`amSolo` are per-collection and set by
    ## `startCollection`; the rest persists across collections.
    tag: int64
    slot: int
    epochStamp: int64   ## this collection's epoch, as a stamp word
    amSolo: bool
    parked: bool        ## this collection parked its batch (keeps its tag)
    genSuspects: CellSeq[Cell]
      ## Stamped cells that received a young→old commit dec this epoch
      ## without an RC death blow. Not roots (so minor collects keep
      ## pruning); flushed into `gLocalRoots` when `gEpoch` advances — see
      ## `flushGenSuspects`. Holds `inRootsFlag` on every entry, which is
      ## what keeps the cells alive while listed.
    seenEpoch: int
      ## Last epoch for which this thread flushed `genSuspects`.
    genFlushReady: bool
      ## False until the first `flushGenSuspects` call (a zeroed context has
      ## `seenEpoch == 0 == gEpoch`, so the flag distinguishes "never
      ## flushed" from "already flushed epoch 0").

const
  MaxPar {.intdefine.} = 256
    ## CAPACITY of the slot table, not a tuning knob: a hard ceiling on
    ## concurrent collections, sized to stay out of the way (16 bytes of BSS
    ## per entry, and scans only ever run over `gParSlots`, below). Raise it
    ## only for programs with more than this many threads collecting AT ONCE.
  ParSlots = MaxPar

var
  gMergeLock: Lock                       # protects the tag slots + orphaned roots
  gActiveTags: array[ParSlots, int64]    # 0 = free slot
  gSlotPhase: array[ParSlots, int]       # 0 idle, 1 capturing, 2 committing
  gParSlots: int = 1
    ## How many slots are IN PLAY. Every scan below runs over this prefix
    ## rather than over the whole table, and it is raised (under gMergeLock,
    ## never lowered) exactly when a thread wants to collect and every slot
    ## already in play is busy. It therefore converges on the number of
    ## threads that actually collect CONCURRENTLY — one slot each — and then
    ## stops: the parallelism is auto-tuned to the workload instead of being
    ## a compile-time guess. A fixed bound throttled hard whenever the thread
    ## count exceeded it, because the surplus threads did not just collect
    ## later, they PARKED in `parkUntil(anySlotFree())` waiting for a slot
    ## (32 threads against 8 slots: 6.3s vs 2.6s with a slot each).
    ## Starting at 1 also means single-threaded programs scan one entry.
  gSoloCapture: int                      # a solo collection is in its capture phase
  gTagCounter: int64
  gCtx {.threadvar.}: CollCtx
  gEpoch: int                            # advanced every YrcEpochLen collections
  gCollectionCounter: int
  gWaitLock: Lock                        # pairs gWaitCond's wait/broadcast; leaf
  gWaitCond: Cond                        # signaled on capture-end and collection-finish

const
  SpinBeforePark = 4000
  YrcEpochLen {.intdefine.} = 64  # collections per epoch; bounds how long a
                                  # stale "proven live" stamp defers rescans.
                                  # Short epochs (≲ 4) resonate with the
                                  # adaptive threshold: pruned collections are
                                  # cheap, so collections speed up — and with
                                  # them the epoch clock, forcing full re-traces
                                  # MORE often than no stamps at all. 64 sits
                                  # clear of that. A WORK-based clock (advance
                                  # per N cells traced, decoupled from the
                                  # collection count) was tried to kill the
                                  # resonance at its root; it lost on webbench
                                  # at every threshold — both slower (~65-90 vs
                                  # ~50 ms) and ~30% more float — because
                                  # pruning shrinks trace work, so the clock
                                  # stalls exactly when a long-lived web should
                                  # be re-examined. The resonance only bites
                                  # below ~4, which 64 already avoids, so there
                                  # was no live problem to trade float for.
  YrcPromoteAge {.intdefine.} = 3 # captures a cell must survive before its
                                  # stamp prunes. Die-young data must never
                                  # be deferred: torcbench-style lists are
                                  # traced ~2x per lifetime (the second trace
                                  # is usually the last), so promoting at 2
                                  # doubles worker maxMem via death floats;
                                  # at 3 the floats vanish while long-lived
                                  # webs (traced >> 3x) keep the full win
  epochBase = 0x40000000          # stamp namespace: tags stay below this
  epochMask = 0x3FFFFFFF

# Every packed word in this file squeezes two 32-bit fields into one int64 as
# `(hi shl 32) or lo`. The claim word (a cell's `rootIdx`, see above) is either
#   hi = owning collection's tag,   lo = the cell's dense capture index
#   hi = epochBase|epoch (a stamp), lo = the cell's survival age
# and a `PendingBatch.watch` entry is hi = slot, lo = tag. The high half is read
# with a plain `shr 32` — every value stored there is below 2^31, so the shift
# keeps it positive and needs no mask. The low half is the one that needs
# masking: `shl 32` left the high half sitting above it, and `and 0xFFFFFFFF`
# is what clears those bits back out.
template loWord(w: int64): int64 = w and 0xFFFFFFFF

template epochStamp(e: int): int64 = int64(epochBase or (e and epochMask)) shl 32
template stampAge(w: int64): int = int(loWord(w))
template isEpochStamp(w: int64): bool = (w shr 32) >= epochBase

template parkUntil(cond: untyped) =
  ## Bounded spin (collections transition in microseconds when the system is
  ## healthy), then block on gWaitCond. `cond` must only read atomics, and
  ## every write that can make it true is followed by collectorEvent().
  var spins {.inject.} = 0
  while not (cond):
    inc spins
    if spins >= SpinBeforePark:
      acquire gWaitLock
      while not (cond):
        wait(gWaitCond, gWaitLock)
      release gWaitLock
      break

proc collectorEvent() {.inline.} =
  ## Wake every parked collector after a slot/phase/solo transition. The
  ## broadcast happens under gWaitLock so that a waiter that saw the old
  ## state is already inside wait() by the time we broadcast.
  acquire gWaitLock
  broadcast gWaitCond
  release gWaitLock

proc slotsInPlay(): int {.inline, ensures: (0 <= result and result <= MaxPar).} =
  ## Must be loaded AFTER whatever claim word the caller is validating: a
  ## slot is put in play before the collection owning it can tag any cell,
  ## so a load ordered after reading a tagged word is guaranteed to cover
  ## the slot that wrote the tag. `gParSlots` only ever grows, so a scan
  ## over this prefix can never shrink under a reader.
  result = atomicLoadN(addr gParSlots, ATOMIC_ACQUIRE)
  {.assume: 0 <= result and result <= MaxPar.} # raised only under gMergeLock, capped there

proc anySlotFree(): bool {.inline.} =
  result = false
  for sl in 0 ..< slotsInPlay():
    if atomicLoadN(addr gActiveTags[sl], ATOMIC_ACQUIRE) == 0:
      return true

template isStamped(c: Cell; ctx: ptr CollCtx): bool =
  # "stamped" means: claimed by THIS collection. A relaxed load suffices:
  # only this thread ever stores ctx.tag, and any stale read of a foreign
  # value routes into claimCell which re-validates with acquire + CAS.
  (atomicLoadN(addr c.rootIdx, ATOMIC_RELAXED) shr 32) == ctx.tag
template denseIdx(c: Cell): int32 =
  int32(loWord(atomicLoadN(addr c.rootIdx, ATOMIC_RELAXED)))

proc isActiveTag(t: int64): bool {.inline.} =
  result = false
  if t != 0:
    for s in 0 ..< slotsInPlay():
      if atomicLoadN(addr gActiveTags[s], ATOMIC_ACQUIRE) == t:
        return true

type
  Stripe = object
    consumerLock: Lock
      ## consumers (drains) exclude each other; producers and the
      ## validation peek are lock-free
    toIncLen: int     # reservation counters; may exceed QueueSize under
    toDecLen: int     # overflow — reservations past QueueSize never write
    toInc: array[QueueSize, Cell]
      ## produced lock-free: reserve via fetch-add, publish the cell with
      ## an atomic EXCHANGE (non-nil = ready; globals start zeroed and the
      ## consumer nils consumed slots). The publish must be an RMW, not a
      ## release store: a queued inc means the rc word UNDER-counts a live
      ## reference, so the validation peek must reliably observe every
      ## entry of a completed barrier — an RMW is globally ordered when it
      ## retires, a release store could still sit in a store buffer.
    toDec: array[QueueSize, (Cell, PNimTypeV2)]
      ## produced lock-free: reserve via fetch-add, store the cell, then
      ## publish by storing the desc with release order (desc != nil =
      ## ready). A plain release suffices here: a pending dec leaves the
      ## target's rc with an unexplained surplus that forces it live even
      ## if a peek misses the entry.

type
  PreventThreadFromCollectProc* = proc(): bool {.nimcall, gcsafe, raises: [].}
    ## Callback run before this thread runs the cycle collector.
    ## Return `true` to allow collection, `false` to skip (e.g. real-time thread).
    ## Invoked lock-free before this thread would start a collection;
    ## must not call back into YRC.

const
  YrcMaxPending {.intdefine.} = 4
    ## Parked batches per thread. With one, a collection whose predecessor's
    ## watched captures are still running must BLOCK until they end; at 16
    ## threads that wait was ~15% of collection time. With more, it only
    ## blocks once every entry is still waiting.

type
  PendingBatch = object
    cells: CellSeq[Cell]
    watch: RawSeq[int64]
      ## The captures the batch must outlive, packed as (slot shl 32) or tag.
    slot: int
      ## The parking collection's slot: its tag stays in `gActiveTags` until
      ## release, so a capture that reaches a parked cell through a stale
      ## snapshot sees it owned by an active collection and cannot claim it.

var
  roots: CellSeq[Cell]  # ORPHANED candidates only: spilled by exiting
                        # threads, adopted by the next collection on any
                        # thread. Guarded by gMergeLock.
  gLocalRoots {.threadvar.}: CellSeq[Cell]
    ## This thread's candidate roots. Only the owning thread touches it:
    ## draining this thread's stripe queue registers candidates here, and
    ## this thread's collections steal it as their slice — no lock, and
    ## collections keep the cache locality of thread-local data.
  gPending {.threadvar.}: array[YrcMaxPending, PendingBatch]
    ## Batches this thread committed dead — slots nil'ed, references already
    ## decremented — but has not handed back to the allocator yet, because a
    ## capture that was in flight at commit time may still hold a stale
    ## (slot, value) snapshot pointing at them. Entries `0 ..< gPendingLen`
    ## are parked, oldest first; see `releasePending`.
  gPendingLen {.threadvar.}: int
  gSpareRoots {.threadvar.}: CellSeq[Cell]
    ## The buffer a finished collection hands back, so that stealing
    ## `gLocalRoots` costs no allocation in steady state.
  gTraceBuf {.threadvar.}: CellSeq[TraceEntry]
  gFreeBuf {.threadvar.}: CellSeq[Cell]
    ## Storage for `GcEnv.traceStack` / `GcEnv.toFree`, kept across
    ## collections like the `gCap` arrays: both grow to the size of the
    ## captured graph, so re-allocating and re-growing them per collection
    ## was a memcpy of the whole trace frontier every time.
  stripes: array[NumStripes, Stripe]
  rootsThreshold: int = 128   # shared adaptive heuristic; races are benign
  defaultThreshold = when defined(nimFixedOrc): 10_000 else: 128
  gPreventThreadFromCollectProc: PreventThreadFromCollectProc = nil

proc GC_setPreventThreadFromCollectProc*(cb: PreventThreadFromCollectProc) =
  ##[ Can be used to customize the cycle collector for a thread. For example,
  to ensure that a hard realtime thread cannot run the cycle collector use:

  ```nim
  var hardRealTimeThread: int
  GC_setPreventThreadFromCollectProc(proc(): bool {.nimcall.} = hardRealTimeThread == getThreadId())
  ```

  To ensure that a hard realtime thread cannot by involved in any cycle collector activity use:

  ```nim
  GC_setPreventThreadFromCollectProc(proc(): bool {.nimcall.} =
    if hardRealTimeThread == getThreadId():
      writeStackTrace()
      echo "Realtime thread involved in unpredictable cycle collector activity!"
    result = false
  )
  ```
  ]##
  gPreventThreadFromCollectProc = cb

proc GC_getPreventThreadFromCollectProc*(): PreventThreadFromCollectProc =
  ## Returns the current "prevent thread from collecting proc".
  ## Typically `nil` if not set.
  result = gPreventThreadFromCollectProc

proc mayRunCycleCollect(): bool {.inline.} =
  if gPreventThreadFromCollectProc == nil: true
  else: not gPreventThreadFromCollectProc()

proc getStripeIdx(): int {.inline, ensures: (0 <= result and result < NumStripes).} =
  getThreadId() and (NumStripes - 1)

proc nimIncRefCyclic(p: pointer; cyclic: bool) {.compilerRtl, inl.} =
  let h = head(p)
  when optimizedOrc:
    if cyclic: h.rc = h.rc or maybeCycle
  when useIncQueue:
    # LOCK-FREE producer: reserve, then publish with an atomic exchange
    # (see the Stripe declaration for why an RMW and not a release store)
    let idx = getStripeIdx()
    let slot = atomicFetchAdd(addr stripes[idx].toIncLen, 1, ATOMIC_ACQ_REL)
    if slot < QueueSize:
      discard atomicExchangeN(addr stripes[idx].toInc[slot], h, ATOMIC_ACQ_REL)
    else:
      # queue full: apply the inc directly — it is atomic, so a running
      # collection observes it through the commit-time rc validation.
      # Buffering resumes once the next drain resets the queue.
      trialInc(h)
  else:
    discard atomicFetchAdd(addr h.rc, rcIncrement, ATOMIC_ACQ_REL)

when defined(nimOrcStats):
  var
    gStatRegFresh: int    # registrations of never-captured cells
    gStatRegRepeat: int   # re-registrations of cells that already survived a capture
    gStatRegCross: int    # registrations of cells claimed by a foreign ACTIVE collection
    gStatRegSelf: int     # re-registrations by the collection that holds the cell (demotions)
    gStatCapTotal: int    # cells claimed into captures (traced by the Tarjan DFS)
    gStatCapRepeat: int   # ...that had already been captured (and survived) before
    gStatCapPruned: int   # edges pruned via a current-epoch stamp

  template bumpStat(x: untyped) =
    discard atomicAddFetch(addr x, 1, ATOMIC_RELAXED)

proc registerLocal(c: Cell; desc: PNimTypeV2) {.inline.} =
  ## Register a candidate in THIS thread's buffer. The atomic test-and-set
  ## keeps the invariant that a cell sits in at most one candidate buffer:
  ## whoever wins the flag owns the registration. Buffered cells are forced
  ## live by every collection (deadness checks the flag), so no buffer
  ## entry can ever dangle. Losing the race marks the cell `regLostFlag`:
  ## the flag's owner may be a collection that already captured `c` with
  ## the rc this registration was meant to report as changed.
  if rcRegisterOrMarkLost(c):
    when defined(nimOrcStats):
      let st = atomicLoadN(addr c.rootIdx, ATOMIC_RELAXED)
      if st == 0: bumpStat gStatRegFresh
      elif gCtx.tag != 0 and (st shr 32) == gCtx.tag: bumpStat gStatRegSelf
      elif isActiveTag(st shr 32): bumpStat gStatRegCross
      else: bumpStat gStatRegRepeat
    if gLocalRoots.d == nil: init(gLocalRoots)
    add(gLocalRoots, c, desc)

proc rememberGenSuspect(c: Cell; desc: PNimTypeV2;
                        ctx: ptr CollCtx) {.inline.} =
  ## Note a stamped cell that lost a young→old edge without an RC death
  ## blow. This IS a candidate buffer — just one that is not scanned until
  ## the epoch advances — so it takes the same ownership token as
  ## `gLocalRoots`: winning `inRootsFlag` is what keeps the cell in exactly
  ## one buffer AND what keeps it alive while listed (`computeDeadness`
  ## forces flagged cells live, and `free` refuses to dispose them).
  ##
  ## Marking the stamp word instead does NOT work: `claimCell` CASes the
  ## whole word to its tag when a later collection captures the cell, so
  ## the mark is lost while the list entry survives — and the cell is then
  ## freed under a list that still points at it.
  if rcRegisterOrMarkLost(c):
    if ctx.genSuspects.d == nil: init(ctx.genSuspects)
    add(ctx.genSuspects, c, desc)

proc spillGenSuspects(ctx: ptr CollCtx) {.inline.} =
  ## Move suspects into the root set (epoch advance, thread exit, or a
  ## forced major collect). The cells stay flagged; they merely change
  ## buffers, so the one-buffer invariant holds — same handover as
  ## `adoptOrphans`. Going through `registerLocal` would be wrong here: it
  ## would lose the test-and-set it already owns and drop every entry.
  if ctx.genSuspects.len == 0: return
  if gLocalRoots.d == nil: init(gLocalRoots)
  for i in 0 ..< ctx.genSuspects.len:
    add(gLocalRoots, ctx.genSuspects.d[i][0], ctx.genSuspects.d[i][1])
  ctx.genSuspects.len = 0

proc flushGenSuspects(ctx: ptr CollCtx) {.inline.} =
  ## Promote deferred young→old dec targets into the root set after an
  ## epoch advance (major collection). No-op while the epoch is stable.
  let e = atomicLoadN(addr gEpoch, ATOMIC_RELAXED)
  if ctx.genFlushReady and e == ctx.seenEpoch: return
  ctx.genFlushReady = true
  ctx.seenEpoch = e
  spillGenSuspects(ctx)

proc drainStripe(i: int) {.requires: (0 <= i and i < NumStripes).} =
  ## Apply the pending RC operations of one stripe queue; freshly
  ## dead-looking cells become THIS thread's candidates. rc mutations are
  ## atomic, so no global lock is needed: a running collection observes
  ## them through its commit-time validation (rc recheck / dirty peek).
  ## The consumerLock excludes other drains; producers run free. Each
  ## queue is consumed the same way: process published entries, wait out
  ## the (two-instruction) publication window of in-flight reservers,
  ## then close the batch with a CAS — a plain reset could orphan a slot
  ## a producer is publishing into. Reservations past QueueSize never
  ## wrote anything, so an overflowed counter is hard-reset.
  withLock stripes[i].consumerLock:
    when useIncQueue:
      # apply pending incs FIRST: an inc entry means the rc word
      # under-counts, so its cell must be raised before decs can free
      var consumedInc = 0
      while true:
        let reserved = atomicLoadN(addr stripes[i].toIncLen, ATOMIC_ACQUIRE)
        let n = min(reserved, QueueSize)
        for j in consumedInc ..< n:
          var c = atomicLoadN(addr stripes[i].toInc[j], ATOMIC_ACQUIRE)
          while c == nil:
            c = atomicLoadN(addr stripes[i].toInc[j], ATOMIC_ACQUIRE)
          trialInc(c)
          atomicStoreN(addr stripes[i].toInc[j], cast[Cell](nil),
                       ATOMIC_RELAXED)
        consumedInc = n
        if reserved >= QueueSize:
          discard atomicExchangeN(addr stripes[i].toIncLen, 0, ATOMIC_ACQ_REL)
          break
        else:
          var cur = reserved
          if atomicCompareExchangeN(addr stripes[i].toIncLen, addr cur, 0,
                                     false, ATOMIC_ACQ_REL, ATOMIC_RELAXED):
            break
    var consumed = 0
    while true:
      let reserved = atomicLoadN(addr stripes[i].toDecLen, ATOMIC_ACQUIRE)
      let n = min(reserved, QueueSize)
      {.assume: 0 <= consumed and n <= QueueSize.} # `consumed` only grows from 0
      for j in consumed ..< n:
        var desc = atomicLoadN(addr stripes[i].toDec[j][1], ATOMIC_ACQUIRE)
        while desc == nil:
          desc = atomicLoadN(addr stripes[i].toDec[j][1], ATOMIC_ACQUIRE)
        let c = stripes[i].toDec[j][0]
        # register BEFORE the dec: once the dec lands, `c` may be garbage,
        # and only the flag keeps a concurrent collection from freeing it
        # under the registration
        registerLocal(c, desc)
        trialDec(c)
        atomicStoreN(addr stripes[i].toDec[j][1], PNimTypeV2(nil),
                     ATOMIC_RELAXED)
      consumed = n
      if reserved >= QueueSize:
        discard atomicExchangeN(addr stripes[i].toDecLen, 0, ATOMIC_ACQ_REL)
        break
      else:
        var cur = reserved
        if atomicCompareExchangeN(addr stripes[i].toDecLen, addr cur, 0, false,
                                   ATOMIC_ACQ_REL, ATOMIC_RELAXED):
          break
        # new reservations arrived during processing: consume them too

proc drainAllStripes() =
  ## Full-collect path: apply every pending RC operation; every resulting
  ## candidate is adopted by the calling thread.
  for i in 0..<NumStripes:
    drainStripe(i)

proc adoptOrphans() =
  ## Adopt candidates spilled by exited threads. The cells stay flagged;
  ## they merely change buffers, so the one-buffer invariant holds.
  if roots.len > 0:               # racy peek; exact under the lock
    acquire gMergeLock
    if gLocalRoots.d == nil: init(gLocalRoots)
    for i in 0 ..< roots.len:
      add(gLocalRoots, roots.d[i][0], roots.d[i][1])
    roots.len = 0
    release gMergeLock

proc collectCycles()

when logOrc or orcLeakDetector:
  proc writeCell(msg: cstring; s: Cell; desc: PNimTypeV2) =
    when orcLeakDetector:
      cfprintf(cstderr, "%s %s file: %s:%ld; color: %ld; thread: %ld\n",
        msg, if desc != nil: desc.name else: cstring"(nil)", s.filename, s.line, s.color, getThreadId())
    else:
      # Guard nil desc/desc.name. Use cell pointer as id to avoid uninitialized s.refId (roots may have refId unset)
      let name = if desc != nil and desc.name != nil: desc.name else: cstring"(null)"
      cfprintf(cstderr, "%s %s %p isroot: %s; RC: %ld; color: %ld; thread: %ld\n",
        msg, name, s, (if (s.rc and inRootsFlag) != 0: "yes" else: "no"), s.rc shr rcShift, s.color, getThreadId())

proc free(s: Cell; desc: PNimTypeV2) {.inline.} =
  when traceCollector:
    cprintf("[From ] %p rc %ld color %ld\n", s, loadRc(s) shr rcShift, s.color)
  if (loadRc(s) and inRootsFlag) == 0:
    when logOrc: writeCell("free", s, desc)
    when defined(nimony):
      desc(s, nil)
    else:
      let p = s +! sizeof(RefHeader)
      if desc.destructor != nil:
        cast[DestructorProc](desc.destructor)(p)
      nimRawDispose(p, desc.align)

template orcAssert(cond, msg) =
  when logOrc:
    if not cond:
      cfprintf(cstderr, "[Bug!] %s\n", msg)
      rawQuit 1

proc graceSatisfied(b: ptr PendingBatch): bool =
  ## Has every capture recorded in `b.watch` finished? A capture that
  ## started later cannot hold a stale snapshot of the batch: it reads every
  ## slot fresh, and the batch's cells are unreachable by then.
  result = true
  for i in 0 ..< b.watch.len:
    let w = b.watch.d[i]
    let s = int(w shr 32)
    {.assume: 0 <= s and s < MaxPar.} # packed from a slot in play
    let tg = loWord(w)
    if atomicLoadN(addr gActiveTags[s], ATOMIC_ACQUIRE) == tg and
       atomicLoadN(addr gSlotPhase[s], ATOMIC_ACQUIRE) == 1:
      return false

proc buildPendingWatch(): bool =
  ## Record, in the next free `gPending` entry, the collections that are in
  ## their CAPTURE phase right now: they are the only ones that can hold a
  ## stale (slot, value) snapshot of the cells we are about to release.
  ## `false` (nothing capturing) is the common case below a handful of
  ## threads, and means the batch can be freed on the spot with no deferral
  ## and no destructor-timing change at all. `startCollection` guarantees a
  ## free entry.
  {.assume: 0 <= gPendingLen and gPendingLen < YrcMaxPending.}
  let b = addr gPending[gPendingLen]
  if b.watch.d == nil: init b.watch
  b.watch.len = 0
  for s in 0 ..< slotsInPlay():
    if s != gCtx.slot:
      let tg = atomicLoadN(addr gActiveTags[s], ATOMIC_ACQUIRE)
      if tg != 0 and atomicLoadN(addr gSlotPhase[s], ATOMIC_ACQUIRE) == 1:
        b.watch.add((int64(s) shl 32) or tg)
  result = b.watch.len > 0

proc parkPending() {.inline.} =
  ## The batch in `gPending[gPendingLen]` is filled: park it under this
  ## collection's slot.
  {.assume: 0 <= gPendingLen and gPendingLen < YrcMaxPending.} # see buildPendingWatch
  gPending[gPendingLen].slot = gCtx.slot
  inc gPendingLen
  gCtx.parked = true

proc freeBatch(b: ptr PendingBatch) =
  # Give the slot up FIRST: the batch is unreachable and no capture can hold
  # a snapshot of it any more, so the tag has nothing left to protect.
  b.watch.len = 0
  let slot = b.slot
  {.assume: 0 <= slot and slot < MaxPar.} # parked under a claimed slot
  atomicStoreN(addr gActiveTags[slot], 0, ATOMIC_SEQ_CST)
  collectorEvent()
  # Destructors run here. `Collecting` is the existing re-entrancy guard: a
  # destructor-driven dec that overflows a stripe must drain it, not start a
  # nested collection that would write into the batch we are walking.
  let prev = lockState
  lockState = Collecting
  for i in 0 ..< b.cells.len:
    when orcLeakDetector:
      writeCell("CYCLIC OBJECT FREED", b.cells.d[i][0], b.cells.d[i][1])
    free(b.cells.d[i][0], b.cells.d[i][1])
  b.cells.len = 0
  lockState = prev

proc releasePending(all = false) =
  ## Hand every parked batch whose watched captures have all finished back
  ## to the allocator, and give its slot up. Never waits while a free entry
  ## remains; with `all` (exhaustive collect, thread exit) or when every
  ## entry is taken, it waits for the oldest. That wait used to happen on
  ## EVERY collection whose predecessor parked, because there was a single
  ## entry — the commit path's old blocking grace wait, merely moved.
  var i = 0
  while i < gPendingLen:
    {.assume: gPendingLen <= YrcMaxPending.}
    let b = addr gPending[i]
    if graceSatisfied(b) or (i == 0 and (all or gPendingLen == YrcMaxPending)):
      if not graceSatisfied(b): parkUntil(graceSatisfied(b))
      freeBatch(b)
      {.assume: i < gPendingLen and gPendingLen <= YrcMaxPending.} # freeBatch leaves gPending alone
      # keep the entries in park order; rotate the emptied buffers to the end
      let last = gPendingLen - 1 # a store to `gPending` is a store to a global
      let done = gPending[i]
      for k in i ..< last:
        gPending[k] = gPending[k + 1]
      gPending[last] = done
      dec gPendingLen
    else:
      inc i

proc nimTraceRef(q: pointer; desc: PNimTypeV2; env: pointer) {.compilerRtl, inl.} =
  when defined(nimony): {.enableTrace.} # tells nimony to lift `=trace` hooks
  let p = cast[ptr pointer](q)
  # read the slot exactly once: mutators may exchange it concurrently.
  # Aligned pointer loads do not tear on supported targets.
  let v = p[]
  if v != nil:
    var j = cast[ptr GcEnv](env)
    j.traceStack.add(TraceEntry(slot: p, val: v), desc)

proc nimTraceRefDyn(q: pointer; env: pointer) {.compilerRtl, inl.} =
  let p = cast[ptr pointer](q)
  let v = p[]
  if v != nil:
    var j = cast[ptr GcEnv](env)
    j.traceStack.add(TraceEntry(slot: p, val: v), cast[ptr PNimTypeV2](v)[])

# ---------------- phase 1: capture ----------------

proc prepareCapture() =
  if gCap.recs.d == nil:
    init gCap.recs
    init gCap.sccIdx
    init gCap.tstack
    init gCap.frames
    init gCap.edges
    init gCap.sccs
    init gCap.sccMembers
    init gCap.crossTgt
    init gCap.crossPend
    init gCap.prunedSrc
    init gCap.prunedTgt
    init gCap.ages
    init gCap.slots
  else:
    gCap.recs.len = 0
    gCap.sccIdx.len = 0
    gCap.tstack.len = 0
    gCap.frames.len = 0
    gCap.edges.len = 0
    gCap.sccs.len = 0
    gCap.sccMembers.len = 0
    gCap.crossTgt.len = 0
    gCap.crossPend.len = 0
    gCap.prunedSrc.len = 0
    gCap.prunedTgt.len = 0
    gCap.ages.len = 0
    gCap.slots.len = 0

proc growCaptureArrays(cap: ptr CaptureBufs) {.noinline.} =
  ## `recs`, `sccIdx`, `ages` and `tstack` are appended to together, and only
  ## by `claimCell` — one entry each per claimed cell. So they are grown
  ## together and ONE capacity check on `recs` covers all four: `recs` drives
  ## the growth, the other three are topped up to at least its capacity.
  ## `tstack` is popped as SCCs are emitted, so its length only ever trails
  ## `recs.len`; matching capacities keeps its appends unchecked too.
  ## Marked `noinline` to keep the cold resize path out of `claimCell`.
  resize(cap.recs, cap.recs.len +% 1)
  let n = cap.recs.cap
  if cap.sccIdx.cap < n: resize(cap.sccIdx, n)
  if cap.ages.cap < n: resize(cap.ages, n)
  if cap.tstack.cap < n: resize(cap.tstack, n)

# rc is captured without the flag bits: the collector itself toggles
# inRootsFlag between capture and commit, which must not look like a
# mutation to the commit-time rc validation.
proc claimCell(c: Cell; desc: PNimTypeV2; cap: ptr CaptureBufs;
               ctx: ptr CollCtx; pruneLive: bool; old0: int64): int32 =
  ## Dense index if this collection owns `c` (claiming and registering it
  ## if it was unclaimed), -1 if another ACTIVE collection owns it, or
  ## -2 if `pruneLive` and the cell was proven live in the current epoch
  ## (treat as an opaque live external, don't descend).
  ##
  ## `old0` is `c`'s claim word as the caller already read it (acquire): the
  ## DFS reads it to test ownership, and re-reading it here would be a second
  ## dependent load of the same cold header word on every traversed edge.
  if ctx.amSolo:
    # no other collection is (or can start) capturing: plain stores.
    # This recovers the sequential capture speed of the single-collector
    # design whenever collections do not actually overlap.
    let old = old0
    if (old shr 32) == ctx.tag:
      return int32(loWord(old))
    if pruneLive and (old shr 32) == (ctx.epochStamp shr 32) and
        stampAge(old) >= YrcPromoteAge:
      return -2
    let idx = cap.recs.len
    c.rootIdx = (ctx.tag shl 32) or int64(idx)
    when defined(nimOrcStats):
      bumpStat gStatCapTotal
      if old != 0: bumpStat gStatCapRepeat
    if idx >= cap.recs.cap: growCaptureArrays(cap)
    cap.recs.addUnchecked CaptureRec(cell: c, desc: desc,
                             rcWord: loadRc(c) and not rcMask,
                             lowlink: int32(idx), selfRefs: 0'i32)
    cap.sccIdx.addUnchecked -1'i32
    cap.ages.addUnchecked int32(if isEpochStamp(old): min(stampAge(old), 1000) else: 0)
    cap.tstack.addUnchecked int32(idx)
    return int32(idx)
  var old = old0
  while true:
    if (old shr 32) == ctx.tag:
      return int32(loWord(old))
    if pruneLive and (old shr 32) == (ctx.epochStamp shr 32) and
        stampAge(old) >= YrcPromoteAge:
      return -2
    # an epoch stamp is never a tag (tags are allocated below `epochBase`),
    # so the scan over the active-tag slots is skipped for the common
    # "cell survived an earlier collection" word
    if not isEpochStamp(old) and isActiveTag(old shr 32):
      return -1
    let idx = cap.recs.len
    if atomicCompareExchangeN(addr c.rootIdx, addr old,
                               (ctx.tag shl 32) or int64(idx), false,
                               ATOMIC_ACQ_REL, ATOMIC_RELAXED):
      when defined(nimOrcStats):
        bumpStat gStatCapTotal
        if old != 0: bumpStat gStatCapRepeat
      if idx >= cap.recs.cap: growCaptureArrays(cap)
      cap.recs.addUnchecked CaptureRec(cell: c, desc: desc,
                               rcWord: loadRc(c) and not rcMask,
                               lowlink: int32(idx), selfRefs: 0'i32)
      cap.sccIdx.addUnchecked -1'i32
      cap.ages.addUnchecked int32(if isEpochStamp(old): min(stampAge(old), 1000) else: 0)
      cap.tstack.addUnchecked int32(idx)
      return int32(idx)
    # a failed CAS leaves the fresh claim word in `old`; loop with it

proc capture(s: Cell; desc: PNimTypeV2; j: var GcEnv; cap: ptr CaptureBufs) =
  ## Iterative Tarjan SCC over everything reachable from `s`. A frame's
  ## pending out-edges are the traceStack entries above frame.base; a child
  ## pushes and drains its own segment above ours, so when the child's frame
  ## pops, the stack is back at our segment and we resume popping our edges.
  ##
  ## An SCC's out-edges are classified into internal/cross the moment the SCC
  ## is emitted, not in a later pass over a whole-graph edge list. That works
  ## because `cap.edges` is truncated back to a frame's `ebase` whenever that
  ## frame's cell turns out to be an SCC root: edges of already-emitted
  ## sub-SCCs are gone, so `edges[ebase(u) ..< len]` at u's emission holds
  ## exactly the out-edges of u's SCC. Every one of them targets either a
  ## member (u would not be an SCC root if a member pointed at a cell still
  ## on the stack below u) or an SCC emitted earlier, so `sccIdx` is final
  ## for all of them and the cross targets can be appended to `crossTgt`
  ## contiguously — which makes `crossOff` a prefix offset for free.
  # one TLS resolution for the whole traversal; `claimCell` and the per-edge
  # ownership tests below read the context through this pointer
  let ctx = addr gCtx
  let rootWord = atomicLoadN(addr s.rootIdx, ATOMIC_ACQUIRE)
  if (rootWord shr 32) == ctx.tag: return
  orcAssert(j.traceStack.len == 0, "capture: trace stack not empty")
  # roots never prune: a dec-witnessed suspicion overrides any epoch stamp
  let root = claimCell(s, desc, cap, ctx, pruneLive = false, old0 = rootWord)
  if root < 0:
    return   # another active collection owns this candidate; it handles it
  trace(s, desc, j)
  # The innermost frame is kept in `u`/`base` instead of being re-read from
  # `cap.frames` on every iteration: the loop body runs once per captured
  # EDGE, so reloading the frame there costs more than the frame stack itself.
  # `cap.frames` therefore only holds the ANCESTORS of `u`.
  var u = root
  var base = 0
  var ebase = 0'i32
  while true:
    if j.traceStack.len > base:
      # inlined pop: log every slot for commit (dead cells are immutable, so
      # the capture-time value is what commit must nil/dec), then classify.
      let last = j.traceStack.len -% 1
      j.traceStack.len = last
      let entry = j.traceStack.d[last][0]
      let tdesc = j.traceStack.d[last][1]
      let t = head(entry.val)
      # field address for the allDead nil pass (8 bytes; see CaptureBufs.slots)
      cap.slots.add entry.slot
      # one load of the target's claim word serves both the ownership test
      # and the dense-index extraction
      let cw = atomicLoadN(addr t.rootIdx, ATOMIC_ACQUIRE)
      if (cw shr 32) == ctx.tag:
        let v = int32(loWord(cw))
        if v == u:
          # A self edge is internal by construction and its reference is
          # already in `rcWord`, so it cancels out of `sumRefs - internal`
          # exactly. Counting it here keeps it out of the edge array and out
          # of the classification pass below.
          inc cap.recs.d[u].selfRefs
        else:
          cap.edges.add v
          if cap.sccIdx.d[v] < 0 and v < cap.recs.d[u].lowlink:
            cap.recs.d[u].lowlink = v
      else:
        let childBase = j.traceStack.len
        let v = claimCell(t, tdesc, cap, ctx, pruneLive = true, old0 = cw)
        if v == -1:
          # cross-collection edge: the owner sees our reference in the rc
          # word and classifies the target live. A garbage cycle split
          # across two concurrent collections survives both, so the SOURCE
          # is re-registered at commit (if it survives; a dead source decs
          # and registers the target itself). Never keep `t`: it is not
          # ours, and once our capture ends the grace period no longer
          # protects a bare pointer to it from its owner's next collection.
          let src = cap.recs.d[u].cell
          if cap.crossPend.len == 0 or
              cap.crossPend.d[cap.crossPend.len -% 1][0] != src:
            cap.crossPend.add(src, cap.recs.d[u].desc)
        elif v == -2:
          # target proven live this epoch: opaque live external, no descent.
          # Taint u's SCC — its own "live" verdict may lean on the stamp.
          # The list is only ever read as a set (and for its emptiness), and
          # one cell's out-edges are consumed consecutively, so suppressing a
          # repeat of the previous entry removes nearly every duplicate a
          # multi-pruned cell would otherwise contribute.
          if cap.prunedSrc.len == 0 or
              cap.prunedSrc.d[cap.prunedSrc.len -% 1] != u:
            cap.prunedSrc.add u
          # If the stamped target itself looks RC-dead, keep it examinable
          # (roots bypass stamps). Do NOT register live stamped targets:
          # that would force a full re-trace of the long-lived web every
          # collection and defeat epoch pruning. Survivors that may be
          # pinned by phantom edges from a dead stamped cell are handled
          # in demoteTouchedDead.
          #
          # `t` is NOT owned by this collection (it is stamped, i.e. claimable
          # by anyone), so parking a bare pointer until commit is unsafe: the
          # grace period only watches collections in their CAPTURE phase
          # (`buildPendingWatch`), so once we reach phase 2 another thread may
          # capture `t`, find it dead and free it — under a list still holding
          # it. Winning `inRootsFlag` here makes `prunedTgt` a proper candidate
          # buffer: the cell is then forced live by any collection that
          # captures it and refused by `free`, so it survives to our commit.
          if (loadRc(t) and not rcMask) == 0 and rcTestSetFlag(t, inRootsFlag):
            cap.prunedTgt.add(t, tdesc)
          when defined(nimOrcStats):
            bumpStat gStatCapPruned
        else:
          cap.edges.add v
          trace(t, tdesc, j)
          cap.frames.add TarjanFrame(u: u, ebase: ebase, base: base)
          u = v
          ebase = int32(cap.edges.len)
          base = childBase
    else:
      let lowU = cap.recs.d[u].lowlink
      if lowU == u:
        # u is the root of an SCC: pop the members off the Tarjan stack
        let sid = int32(j.nScc)
        let memStart = int32(cap.sccMembers.len)
        var sum = 0
        while true:
          let m = cap.tstack.pop()
          cap.sccIdx.d[m] = sid
          cap.sccMembers.add m
          # `- selfRefs`: a self edge counts in both `sumRefs` and `internal`
          # and was folded out of the edge array in the loop above
          sum = sum +% (cap.recs.d[m].rcWord shr rcShift) +% 1 -%
                cap.recs.d[m].selfRefs
          if m == u: break
        # classify this SCC's out-edges now that every target's SCC is final
        let crossOff = int32(cap.crossTgt.len)
        var internal = 0
        for i in ebase ..< int32(cap.edges.len):
          let sv = cap.sccIdx.d[cap.edges.d[i]]
          if sv == sid: inc internal
          else: cap.crossTgt.add sv
        cap.edges.len = ebase
        cap.sccs.add SccRec(sumRefs: sum, internal: internal,
                            memStart: memStart, crossOff: crossOff)
        inc j.nScc
      if cap.frames.len == 0: break
      let pi = cap.frames.len -% 1
      cap.frames.len = pi
      let pu = cap.frames.d[pi].u
      if lowU < cap.recs.d[pu].lowlink:
        cap.recs.d[pu].lowlink = lowU
      u = pu
      ebase = cap.frames.d[pi].ebase
      base = cap.frames.d[pi].base

# ---------------- phase 2: deadness, side arrays only ----------------

proc computeDeadness(j: var GcEnv; cap: ptr CaptureBufs) =
  let nScc = j.nScc
  # append the sentinel record ([nScc]) that closes the last SCC's member and
  # cross-edge slices; capture left deadIn/flags zero-initialized and filled
  # sumRefs/internal/memStart/crossOff in already, so the condensation is
  # complete the moment the DFS ends.
  cap.sccs.add SccRec(memStart: int32(cap.sccMembers.len),
                      crossOff: int32(cap.crossTgt.len))
  # pruned out-edges taint the source SCC: pruning cannot cause a false
  # "dead" (an untraced target only ever ADDS unexplained external refs),
  # but a "live" verdict may lean on a stamp that went stale within the
  # epoch, so validate re-registers surviving pruned SCCs
  for i in 0 ..< cap.prunedSrc.len:
    let s = cap.sccIdx.d[cap.prunedSrc.d[i]]
    cap.sccs.d[s].flags = cap.sccs.d[s].flags or flagPruned
  # cells that stay registered as roots (partial collection) count as
  # externally referenced: the roots buffer itself points at them.
  # Scanned over `recs` rather than over `sccMembers`: every claimed cell is
  # pushed to the Tarjan stack once and popped into `sccMembers` once, so the
  # two cover exactly the same set, and the SCC comes from `sccIdx` either
  # way. Going through `sccMembers` would only add a random 32-byte-stride
  # gather in front of a load that already misses on the cell header.
  for m in 0 ..< cap.recs.len:
    if (loadRc(cap.recs.d[m].cell) and inRootsFlag) != 0:
      let s = cap.sccIdx.d[m]
      cap.sccs.d[s].flags = cap.sccs.d[s].flags or flagForcedLive
  # deadness over the condensation. Tarjan emits sinks first, so higher SCC
  # ids are sources and every cross edge goes from a higher id to a lower
  # one: one reverse scan settles everything.
  for s in countdown(nScc - 1, 0):
    let ext = cap.sccs.d[s].sumRefs -% cap.sccs.d[s].internal -% cap.sccs.d[s].deadIn
    when logOrc:
      cfprintf(cstderr, "[scc %ld] members %ld sumRefs %ld internal %ld deadIn %ld ext %ld forced %ld\n",
        s, cap.sccs.d[s+1].memStart - cap.sccs.d[s].memStart, cap.sccs.d[s].sumRefs,
        cap.sccs.d[s].internal, cap.sccs.d[s].deadIn, ext, int(cap.sccs.d[s].flags))
    if (cap.sccs.d[s].flags and flagForcedLive) == 0 and ext == 0:
      cap.sccs.d[s].flags = cap.sccs.d[s].flags or flagDead
      inc j.nDeadScc
      for k in cap.sccs.d[s].crossOff ..< cap.sccs.d[s+1].crossOff:
        inc cap.sccs.d[cap.crossTgt.d[k]].deadIn
    else:
      # a live SCC keeps everything it points to alive
      for k in cap.sccs.d[s].crossOff ..< cap.sccs.d[s+1].crossOff:
        let t = cap.crossTgt.d[k]
        cap.sccs.d[t].flags = cap.sccs.d[t].flags or flagForcedLive

# ---------------- phase 3: validate & commit ----------------

proc markDirtyFromQueues(j: var GcEnv; cap: ptr CaptureBufs) =
  ## The SATB half of the design: any cell with an inc or dec enqueued since
  ## the last drain had its reference set changed during capture. Peek
  ## (don't drain!) the stripe queues and taint the affected SCCs; the
  ## entries stay queued and the next merge re-registers them as candidates.
  let ctx = addr gCtx
  template taint(cp: Cell) =
    let c = cp
    if isStamped(c, ctx):
      let s = cap.sccIdx.d[denseIdx(c)]
      cap.sccs.d[s].flags = cap.sccs.d[s].flags or flagDirty
  for i in 0..<NumStripes:
    when useIncQueue:
      # lock-free peek. This one is LOAD-BEARING (an inc entry means the
      # rc word under-counts a live reference), which is why the producer
      # publishes with an RMW: every completed barrier's entry is globally
      # visible here. A nil slot is a barrier mid-publication — at most one
      # per thread, and the chain of custody for how that thread OBTAINED
      # the reference is older, completed and therefore observable.
      let incLen = min(atomicLoadN(addr stripes[i].toIncLen, ATOMIC_ACQUIRE),
                       QueueSize)
      for k in 0..<incLen:
        let c = atomicLoadN(addr stripes[i].toInc[k], ATOMIC_ACQUIRE)
        if c != nil: taint c
    # lock-free peek: skip slots whose publish has not landed yet. Sound:
    # a pending deferred dec leaves the target's rc counting a ref whose
    # edge the capture no longer traverses — an unexplained +1 that forces
    # the target live no matter what (deletions only make the captured
    # graph look MORE alive). The taint here is belt and braces.
    let decLen = min(atomicLoadN(addr stripes[i].toDecLen, ATOMIC_ACQUIRE),
                     QueueSize)
    for k in 0..<decLen:
      if atomicLoadN(addr stripes[i].toDec[k][1], ATOMIC_ACQUIRE) != nil:
        taint stripes[i].toDec[k][0]

proc demoteTouchedDead(j: var GcEnv; cap: ptr CaptureBufs) =
  ## One descending demotion pass. Descending ids = the deadness scan's
  ## order (sources before sinks): a demotion must propagate to the SCC's
  ## dead cross targets, whose deadIn had explained the edges away only
  ## under the assumption that this SCC dies with them. The demoted SCC
  ## survives with its slots intact, so any target left dead would be
  ## freed under a surviving reference. Targets have lower ids, so
  ## tainting them here demotes them (transitively) later in this loop.
  for s in countdown(j.nScc - 1, 0):
    if (cap.sccs.d[s].flags and flagDead) != 0:
      var ok = (cap.sccs.d[s].flags and flagDirty) == 0
      if ok:
        for mi in cap.sccs.d[s].memStart ..< cap.sccs.d[s+1].memStart:
          let m = cap.sccMembers.d[mi]
          let w = loadRc(cap.recs.d[m].cell)
          # A registration since computeDeadness is a change as well: the
          # drain that made it consumed its queue entry, so the peek cannot
          # see it, and the matching incRef may have restored the rc word
          # (incRef + store, store nil + drained dec = same rc, ABA).
          if (w and not rcMask) != cap.recs.d[m].rcWord or
              (w and inRootsFlag) != 0:
            ok = false
            break
      if not ok:
        cap.sccs.d[s].flags = cap.sccs.d[s].flags and not flagDead
        inc j.nAborted
        for k in cap.sccs.d[s].crossOff ..< cap.sccs.d[s+1].crossOff:
          let t = cap.crossTgt.d[k]
          if (cap.sccs.d[t].flags and flagDead) != 0:
            cap.sccs.d[t].flags = cap.sccs.d[t].flags or flagDirty
        let m = cap.sccMembers.d[cap.sccs.d[s].memStart]
        registerLocal(cap.recs.d[m].cell, cap.recs.d[m].desc)
    elif cap.prunedSrc.len > 0:
      # A prune happened somewhere in THIS collection, so every "live"
      # verdict it produced is suspect: a pruned cell is not traced, yet
      # its out-edges still count toward its targets' rc. If that pruned
      # cell is itself dead (promoted while live, died later this epoch),
      # its phantom references inflate unrelated SCCs' external counts.
      # Keeping ONE member of every survivor examinable is what catches
      # that. RC-dead stamped targets are additionally queued in prunedTgt
      # (roots bypass stamps).
      #
      # A SUSPECT, not a root: the epoch advance is the only thing that can
      # ever settle these. Re-examining a survivor without tracing the
      # pruned cell reproduces the same verdict, so as roots they are
      # captured, survive, and re-register every single collection — a loop
      # that cannot converge and that grows the captured set without bound
      # in exactly the workloads pruning is meant to speed up (on the
      # generational bench, 56% of all captures and 84% of the repeats).
      # The suspect buffer keeps the cell just as findable: same
      # inRootsFlag ownership, forced live by computeDeadness and refused
      # by free while listed, spilled into the root set by the epoch
      # advance, by thread exit and by GC_fullCollect (which loops until
      # quiet). Dropping the registration ENTIRELY instead is unsound and
      # leaks: a survivor that is neither root nor suspect is invisible
      # forever, and no later full collect can find it again.
      let m = cap.sccMembers.d[cap.sccs.d[s].memStart]
      rememberGenSuspect(cap.recs.d[m].cell, cap.recs.d[m].desc, addr gCtx)

proc validateDead(j: var GcEnv; cap: ptr CaptureBufs) =
  ## Demote every dead SCC that a mutator touched during capture: dirty via
  ## the queues, or a direct incRef visible as a changed rc word. Demoted
  ## SCCs become ordinary survivors (so committed neighbors decrement into
  ## them correctly) and one member is re-registered as a candidate root so
  ## the SCC is re-examined by the next collection.
  ##
  ## ONE peek before the rc rechecks suffices; there is no peek→commit
  ## TOCTOU. To enqueue an op on X a mutator must HOLD X, and its chain of
  ## custody regresses to evidence this validation already checks: a ref
  ## counted at capture (X was never classified dead), a direct incRef
  ## since capture (rc-word recheck, which runs AFTER the peek), or a
  ## buffered stack inc — still queued (this peek saw it) or drained
  ## (rc word changed before the recheck). New entries after the peek
  ## carry no new information about X's deadness. See "Why No Lost
  ## Objects" above and yrc_proof.lean §3–§4.
  ##
  ## The one gap in that chain is a DRAINED dec whose incRef restored the
  ## rc word (rc read, `x.f = x`, slot read, `x.f = nil`, drain): queue and
  ## rc word are both back to their capture-time state. The drain still
  ## registered X, so the recheck also treats a set `inRootsFlag` as a
  ## change; a drain that ran before the slice flags were released left
  ## `regLostFlag` instead, which became a registration there.
  markDirtyFromQueues(j, cap)
  demoteTouchedDead(j, cap)

proc commitDead(j: var GcEnv; cap: ptr CaptureBufs) =
  validateDead(j, cap)
  let ctx = addr gCtx
  # pruned (epoch-stamped) targets: roots bypass stamps, so a later
  # collection will capture a target that has since died and clear the
  # phantom edges that would otherwise pin unrelated survivors. Capture
  # already won `inRootsFlag` on these (see the `prunedTgt.add` site), so
  # they only change buffers here — `registerLocal` would lose the
  # test-and-set it already holds and drop every one of them.
  if cap.prunedTgt.len > 0:
    if gLocalRoots.d == nil: init(gLocalRoots)
    for i in 0 ..< cap.prunedTgt.len:
      add(gLocalRoots, cap.prunedTgt.d[i][0], cap.prunedTgt.d[i][1])
  template deadCell(w: int64): bool =
    ## `w` is the target's claim word, read once by the caller
    (w shr 32) == ctx.tag and
      (cap.sccs.d[cap.sccIdx.d[int32(loWord(w))]].flags and flagDead) != 0
  # cells of ours with an edge into another active collection: a garbage
  # cycle split across the two partitions survives both of them, so the
  # surviving sources are re-examined later. Dead sources need nothing:
  # their commit re-trace decrements and registers the foreign target.
  for i in 0 ..< cap.crossPend.len:
    let src = cap.crossPend.d[i][0]
    if not deadCell(atomicLoadN(addr src.rootIdx, ATOMIC_RELAXED)):
      registerLocal(src, cap.crossPend.d[i][1])
  # Grace period: a collection still in its CAPTURE phase may hold stale
  # (slot, value) snapshots referencing our dead cells; disposing them now
  # could hand reused memory to its traversal. This used to BLOCK here until
  # every such capture ended, which serialized each committing collector
  # against every capturing one — and did so while holding the GC fence, so
  # mutators doing seq operations spun for the duration too. Instead the
  # batch is parked (an entry of `gPending`) together with the set of
  # captures it must outlive, and `releasePending` frees it at the start of
  # a later collection of this thread, once those captures have ended. Our
  # tag stays in `gActiveTags` until then, so a capture that reaches a
  # parked cell through a stale snapshot still sees it as owned by an
  # active collection and cannot claim — and free — it.
  # The batch's destructors therefore run one collection later than they
  # used to; nothing else observes the delay, since the cells are
  # unreachable, their slots are nil and their references already dropped.
  template parkBatch(): bool = (if cap.recs.len == 0: false else: buildPendingWatch())
  template holdOrFree(c: Cell; d: PNimTypeV2; deferred: bool) =
    if deferred:
      {.assume: 0 <= gPendingLen and gPendingLen < YrcMaxPending.} # buildPendingWatch's entry
      gPending[gPendingLen].cells.add(c, d)
    else:
      when orcLeakDetector:
        writeCell("CYCLIC OBJECT FREED", c, d)
      free(c, d)
  # A dead cell's reference to another active collection's cell must still
  # be decremented (the target survives this round), so the all-dead fast
  # path additionally requires that no cross-collection edge was seen.
  # pruned edges also disable the fused path: its nil-without-dec would
  # leak rc on the stamped targets (those still need trialDec)
  let allDead = j.nDeadScc == j.nScc and j.nAborted == 0 and
                cap.crossPend.len == 0 and cap.prunedSrc.len == 0
  if allDead:
    # Everything captured dies and no slot can point outside the dead set:
    # nil from the capture-time slot log (no re-trace) and free. Freeing
    # cell A before nil-ing a later cell B's slot that points at A is fine:
    # nobody reads B's slots in between (mutators cannot reach the closed
    # dead set, foreign captures never traverse our tagged cells, and a
    # parked batch is not touched until its watch list is clear).
    let deferred = parkBatch()
    {.assume: 0 <= gPendingLen and gPendingLen < YrcMaxPending.} # buildPendingWatch's entry
    if deferred and gPending[gPendingLen].cells.d == nil:
      init gPending[gPendingLen].cells
    for i in 0 ..< cap.slots.len:
      cap.slots.d[i][] = nil
    for m in 0 ..< cap.recs.len:
      holdOrFree(cap.recs.d[m].cell, cap.recs.d[m].desc, deferred)
    j.freed = cap.recs.len
    if deferred: parkPending()
  else:
    if gFreeBuf.d == nil: init gFreeBuf
    gFreeBuf.len = 0
    j.toFree = gFreeBuf
    for s in 0 ..< j.nScc:
      if (cap.sccs.d[s].flags and flagDead) != 0:
        for mi in cap.sccs.d[s].memStart ..< cap.sccs.d[s+1].memStart:
          let m = cap.sccMembers.d[mi]
          let cell = cap.recs.d[m].cell
          let desc = cap.recs.d[m].desc
          j.toFree.add(cell, desc)
          # nil every slot so the destructor cannot dec these edges again;
          # references to survivors are decremented for real, references into
          # the dead group die with the group (already accounted by deadIn).
          # The dead cells must all outlive this pass: deadCell reads the
          # TARGET's header, so no fusing with the free loop here.
          orcAssert(j.traceStack.len == 0, "commitDead: trace stack not empty")
          trace(cell, desc, j)
          while j.traceStack.len > 0:
            let (entry, tdesc) = j.traceStack.pop()
            let t = head(entry.val)
            entry.slot[] = nil
            let tw = atomicLoadN(addr t.rootIdx, ATOMIC_RELAXED)
            if not deadCell(tw):
              if not isEpochStamp(tw):
                # A survivor losing a reference may now be garbage, and its
                # verdict may rest on an rc captured before this dec (another
                # collection's capture, or ours from a stale slot read):
                # register it, BEFORE the dec, as a drain would.
                registerLocal(t, tdesc)
              trialDec(t)
              # Stamped target: not analyzed by THIS collection. Generational
              # young→old — re-root immediately only on a true RC death blow
              # (refcount encoding: (rc shr rcShift) + 1 == #refs). Otherwise
              # remember the cell as a suspect; epoch advance flushes
              # suspects into the root set (major collection).
              if isEpochStamp(tw):
                if (loadRc(t) shr rcShift) < 0:
                  registerLocal(t, tdesc)
                else:
                  rememberGenSuspect(t, tdesc, ctx)
    # epoch-stamp what this collection PROVED live, carrying the survival
    # age: only cells that keep surviving get promoted to ages where
    # captures prune them, so die-young data is never deferred. Demoted
    # (dirty) and pruned SCCs stay unproven — leave their stale tags
    # claimable. Our tag is still active, so no foreign claim can race
    # these stores.
    #
    # The age is the SCC's, not the cell's: the whole SCC gets the age of
    # its YOUNGEST member, so promotion is all-or-nothing. A per-cell age
    # lets one member of an SCC promote ahead of its own SCC-mates; the
    # next capture then prunes that INTERNAL edge, which taints the SCC as
    # flagPruned, which stops it from ever being stamped again — freezing
    # every member's age at its current value and re-tracing the whole
    # structure on every collection from then on. Members age at different
    # rates whenever a structure is built incrementally (a list appended to
    # across several collections), so this is the common case, not a corner
    # one. Taking the minimum can only delay a promotion, never hasten one,
    # so it cannot widen the floating-garbage bound.
    for s in 0 ..< j.nScc:
      if (cap.sccs.d[s].flags and (flagDead or flagDirty or flagPruned)) == 0:
        let memStart = cap.sccs.d[s].memStart
        let memEnd = cap.sccs.d[s+1].memStart
        var age = high(int32)
        for mi in memStart ..< memEnd:
          let a = cap.ages.d[cap.sccMembers.d[mi]]
          if a < age: age = a
        let stamp = ctx.epochStamp or int64(age +% 1)
        for mi in memStart ..< memEnd:
          atomicStoreN(addr cap.recs.d[cap.sccMembers.d[mi]].cell.rootIdx,
                       stamp, ATOMIC_RELAXED)
    j.freed = j.toFree.len
    if j.toFree.len > 0 and buildPendingWatch():
      # park the whole batch by swapping buffers: the collection keeps the
      # (now empty) buffer the previous batch used, so neither side allocates
      {.assume: 0 <= gPendingLen and gPendingLen < YrcMaxPending.} # buildPendingWatch's entry
      let spare = gPending[gPendingLen].cells
      gPending[gPendingLen].cells = j.toFree
      j.toFree = spare
      j.toFree.len = 0
      parkPending()
    else:
      for i in 0 ..< j.toFree.len:
        when orcLeakDetector:
          writeCell("CYCLIC OBJECT FREED", j.toFree.d[i][0], j.toFree.d[i][1])
        free(j.toFree.d[i][0], j.toFree.d[i][1])
      j.toFree.len = 0
    gFreeBuf = j.toFree

proc startCollection(minRoots, keepBelow: int; slice: var CellSeq[Cell];
                     wait: bool; drainAll = false): bool =
  ## Drain pending RC operations (own stripe; all stripes for a full
  ## collect) and try to become a collector over THIS THREAD's candidates:
  ## claim a tag slot — the only step still under gMergeLock — and steal
  ## the thread-local buffer as this collection's slice, lock-free. When
  ## there is enough work but the slot table is full (more than MaxPar
  ## threads collecting at once), `wait` decides between parking until a
  ## slot frees and giving up. Either way the drain happened,
  ## so the caller's overflowing queue has room again.
  result = false
  releasePending()   # last collection's batch: its watch list is long clear
  if drainAll: drainAllStripes()
  else: drainStripe(getStripeIdx())
  adoptOrphans()
  flushGenSuspects(addr gCtx)  # epoch advanced ⇒ suspects become roots
  while gLocalRoots.len >= minRoots and gLocalRoots.len > keepBelow and
      mayRunCycleCollect():
    acquire gMergeLock
    var slot = -1
    let inPlay = gParSlots
    {.assume: 0 <= inPlay and inPlay <= ParSlots.} # only raised here, capped
    for sl in 0 ..< inPlay:
      if atomicLoadN(addr gActiveTags[sl], ATOMIC_RELAXED) == 0:
        slot = sl
        break
    if slot < 0 and inPlay < ParSlots:
      # Every slot in play is busy and the table has room: widen the pool
      # instead of throttling this thread. Publishing the wider bound before
      # the tag lands in the new slot is what makes `slotsInPlay` safe.
      slot = inPlay
      atomicStoreN(addr gParSlots, inPlay +% 1, ATOMIC_SEQ_CST)
    if slot < 0:
      release gMergeLock
      if not wait: break
      # the table itself is full (more than MaxPar threads collecting at
      # once): park until one finishes (finishCollection broadcasts)
      # instead of burning a core
      parkUntil(anySlotFree())
      drainStripe(getStripeIdx())   # the world moved while we waited
      adoptOrphans()
    else:
      {.assume: slot < ParSlots and gParSlots <= ParSlots.} # a free slot in play, or the new one
      let parSlots = gParSlots # the stores to the globals below leave it alone
      gTagCounter = (gTagCounter +% 1) and int64(epochBase - 1)  # tags below the stamp namespace
      if gTagCounter == 0: gTagCounter = 1
      gCtx.tag = gTagCounter
      gCtx.slot = slot
      gCtx.epochStamp = epochStamp(atomicLoadN(addr gEpoch, ATOMIC_RELAXED))
      var othersActive = false
      for sl in 0 ..< parSlots:
        if sl != slot and atomicLoadN(addr gActiveTags[sl], ATOMIC_RELAXED) != 0:
          othersActive = true
      gCtx.amSolo = not othersActive
      if gCtx.amSolo:
        atomicStoreN(addr gSoloCapture, 1, ATOMIC_RELEASE)
      atomicStoreN(addr gSlotPhase[slot], 1, ATOMIC_RELEASE)
      atomicStoreN(addr gActiveTags[slot], gCtx.tag, ATOMIC_SEQ_CST)
      release gMergeLock
      # our buffer, our slice: no lock needed
      if keepBelow == 0:
        slice = gLocalRoots     # steal the whole buffer
        if gSpareRoots.d != nil:
          gLocalRoots = gSpareRoots
          gLocalRoots.len = 0
          gSpareRoots = default(CellSeq[Cell])
        else:
          init(gLocalRoots)
      else:
        init(slice, max(gLocalRoots.len - keepBelow, 8))
        for i in keepBelow ..< gLocalRoots.len:
          slice.add(gLocalRoots.d[i][0], gLocalRoots.d[i][1])
        gLocalRoots.len = keepBelow
      # the slice is in flight from here until releaseSliceFlags: a
      # registration that loses to it now leaves a mark (before any rc read)
      for i in 0 ..< slice.len:
        rcSetFlag(slice.d[i][0], inSliceFlag)
      result = true
      break

proc finishCollection() =
  # The epoch bounds how many of a HEAP's own collections a stale stamp can
  # defer a rescan for. The counter is global, so with N collectors in play
  # it ticks N times per heap-collection; scale the period to match, or each
  # thread re-traces its whole old generation every YrcEpochLen/N collections.
  let inPlay = slotsInPlay()
  {.assume: 1 <= inPlay.} # gParSlots starts at 1 and only grows
  if atomicAddFetch(addr gCollectionCounter, 1, ATOMIC_RELAXED) mod
      (YrcEpochLen * inPlay) == 0:
    discard atomicAddFetch(addr gEpoch, 1, ATOMIC_RELAXED)
  {.assume: 0 <= gCtx.slot and gCtx.slot < MaxPar.} # claimed in startCollection
  if gCtx.parked:
    # A batch is parked under this collection's tag. Clear only the PHASE —
    # so nobody's grace check waits on us — and leave the tag in
    # `gActiveTags`: it is what stops a foreign capture from claiming, and
    # then freeing, a cell that is sitting in the batch. `releasePending`
    # gives the slot back.
    atomicStoreN(addr gSlotPhase[gCtx.slot], 0, ATOMIC_RELEASE)
  else:
    atomicStoreN(addr gActiveTags[gCtx.slot], 0, ATOMIC_SEQ_CST)
    atomicStoreN(addr gSlotPhase[gCtx.slot], 0, ATOMIC_RELEASE)
  gCtx.tag = 0
  gCtx.amSolo = false
  gCtx.parked = false
  collectorEvent()   # wake backpressure and grace waiters

proc releaseSliceFlags(slice: var CellSeq[Cell]) =
  ## From steal to here the slice owns its cells' `inRootsFlag`, so every
  ## registration attempt in between FAILED — a drain that took the last
  ## reference, a commit dec of another collection — while our capture may
  ## have read the rc from before it. Such cells (`regLostFlag`) stay
  ## registered: forced live now, re-examined by our next collection.
  ## Roots another active collection owned were not captured at all: that
  ## owner merely sees them flagged (forced live) and will not re-register
  ## them, so they stay registered as well.
  let tag = gCtx.tag
  for i in 0 ..< slice.len:
    let c = slice.d[i][0]
    if (atomicLoadN(addr c.rootIdx, ATOMIC_ACQUIRE) shr 32) != tag:
      rcClearFlag(c, regLostFlag or inSliceFlag)
      if gLocalRoots.d == nil: init(gLocalRoots)
      add(gLocalRoots, c, slice.d[i][1])
    elif rcReleaseSliceFlag(c):
      if gLocalRoots.d == nil: init(gLocalRoots)
      add(gLocalRoots, c, slice.d[i][1])

proc collectCyclesImpl(j: var GcEnv; slice: var CellSeq[Cell]) =
  # All destruction is deferred to collection time: plain rc==0 garbage in
  # the roots buffer forms singleton SCCs with external count 0 and is freed
  # by the same machinery as the cycles.
  let last = slice.len -% 1
  when logOrc:
    for i in countdown(last, 0):
      writeCell("root", slice.d[i][0], slice.d[i][1])

  if gTraceBuf.d == nil: init gTraceBuf
  gTraceBuf.len = 0
  j.traceStack = gTraceBuf
  prepareCapture()
  let cap = addr gCap   # hoist the TLS lookup out of the hot loops
  j.nScc = 0

  for i in countdown(last, 0):
    capture(slice.d[i][0], slice.d[i][1], j, cap)
  j.touched = cap.recs.len
  {.assume: 0 <= gCtx.slot and gCtx.slot < MaxPar.} # claimed in startCollection
  atomicStoreN(addr gSlotPhase[gCtx.slot], 2, ATOMIC_RELEASE)  # capture done
  if gCtx.amSolo:
    atomicStoreN(addr gSoloCapture, 0, ATOMIC_RELEASE)
  collectorEvent()   # wake solo-gate and grace waiters

  # Unregister the processed candidates before computing deadness: only
  # cells that STAY registered count as externally referenced by the roots
  # buffer. Doing this before freeing anything also ensures a nested
  # collectCycles() (triggered from a destructor) cannot access freed cells.
  releaseSliceFlags(slice)

  computeDeadness(j, cap)
  commitDead(j, cap)
  j.keepThreshold = j.freed == j.touched and j.touched > 0

  gTraceBuf = j.traceStack   # hand the (possibly grown) buffer back

proc runCollection(j: var GcEnv; slice: var CellSeq[Cell]) =
  ## Runs one collection over the stolen slice, concurrently with mutators
  ## AND with the other collecting threads over disjoint partitions.
  yrcGcFenceEnter()      # freeze seq structure mutations, not ref writes
  if not gCtx.amSolo:
    # a solo collection claims with plain stores; nobody else may claim
    # cells until its capture phase is over
    parkUntil(atomicLoadN(addr gSoloCapture, ATOMIC_ACQUIRE) == 0)
  let prev = lockState
  lockState = Collecting
  collectCyclesImpl(j, slice)
  lockState = prev
  yrcGcFenceExit()
  finishCollection()
  if gSpareRoots.d == nil and slice.d != nil:
    gSpareRoots = slice          # recycle it as the next steal's replacement
  else:
    deinit slice

when defined(nimOrcStats):
  var freedCyclicObjects {.threadvar.}: int

proc collectCycles() =
  when logOrc:
    cfprintf(cstderr, "[collectCycles] begin\n")
  if lockState == Collecting or lockState == HasMutatorLock:
    # Cannot start a nested collection:
    #   Collecting — destructor-driven decs during free can fill the
    #     stripe; re-entering would corrupt collector state. Returning
    #     without draining used to livelock the enqueue spin.
    #   HasMutatorLock — becoming a collector would fence-wait on our
    #     own gSeqActive counter (self-deadlock).
    # Just make room in the overflowing queue; a later dec outside this
    # context triggers the actual collection.
    drainStripe(getStripeIdx())
    return
  var slice = default(CellSeq[Cell])
  if startCollection(rootsThreshold, 0, slice, wait = true):
    let nRoots = slice.len
    var j = GcEnv()
    runCollection(j, slice)
    block:
      when not defined(nimStressOrc):
        if j.keepThreshold:
          discard
        elif j.freed *% 2 >= j.touched:
          when not defined(nimFixedOrc):
            rootsThreshold = max(rootsThreshold div 3 *% 2, 16)
          else:
            rootsThreshold = 0
        elif rootsThreshold < high(int) div 4:
          rootsThreshold = (if rootsThreshold <= 0: defaultThreshold else: rootsThreshold)
          rootsThreshold = rootsThreshold div 2 +% rootsThreshold
          # Cost-aware: if this run was expensive (large graph), raise threshold more so we don't run again too soon
          if j.touched > nRoots *% 4:
            rootsThreshold = rootsThreshold div 2 +% rootsThreshold
          rootsThreshold = min(rootsThreshold, defaultThreshold *% 16)
          rootsThreshold = min(rootsThreshold, nRoots *% 2)
      when logOrc:
        cfprintf(cstderr, "[collectCycles] end; freed %ld new threshold %ld\n", j.freed, rootsThreshold)
      when defined(nimOrcStats):
        inc freedCyclicObjects, j.freed

when defined(nimOrcStats):
  type
    OrcStats* = object
      freedCyclicObjects*: int
      regFresh*, regRepeat*, regCross*, regSelf*: int
      capTotal*, capRepeat*, capPruned*: int
  proc GC_orcStats*(): OrcStats =
    # freedCyclicObjects is per-thread; the registration/capture counters
    # are process-global (instrumentation for the epoch-stamp decision)
    result = OrcStats(freedCyclicObjects: freedCyclicObjects,
      regFresh: atomicLoadN(addr gStatRegFresh, ATOMIC_RELAXED),
      regRepeat: atomicLoadN(addr gStatRegRepeat, ATOMIC_RELAXED),
      regCross: atomicLoadN(addr gStatRegCross, ATOMIC_RELAXED),
      regSelf: atomicLoadN(addr gStatRegSelf, ATOMIC_RELAXED),
      capTotal: atomicLoadN(addr gStatCapTotal, ATOMIC_RELAXED),
      capRepeat: atomicLoadN(addr gStatCapRepeat, ATOMIC_RELAXED),
      capPruned: atomicLoadN(addr gStatCapPruned, ATOMIC_RELAXED))

proc releaseCollectorScratch() =
  ## Drop TLS collector scratch (capture side structure, trace/free buffers,
  ## suspect list). Persistent across ordinary collections so small captures
  ## don't reallocate; released on thread exit and after `GC_runOrc` so a
  ## single large capture cannot pin tens of MB for the process lifetime.
  ## `deinit` nils `d`, which is the sentinel `prepareCapture` tests.
  deinit(gCtx.genSuspects)
  deinit(gSpareRoots)
  deinit(gTraceBuf)
  deinit(gFreeBuf)
  {.assume: 0 <= gPendingLen.}
  let firstEmpty = gPendingLen # `deinit` is a call that leaves it alone
  for i in firstEmpty ..< YrcMaxPending:  # only the empty entries
    deinit(gPending[i].cells)
    deinit(gPending[i].watch)
  deinit(gCap.recs)
  deinit(gCap.sccIdx)
  deinit(gCap.tstack)
  deinit(gCap.frames)
  deinit(gCap.edges)
  deinit(gCap.sccs)
  deinit(gCap.sccMembers)
  deinit(gCap.crossTgt)
  deinit(gCap.crossPend)
  deinit(gCap.prunedSrc)
  deinit(gCap.prunedTgt)
  deinit(gCap.ages)
  deinit(gCap.slots)

proc GC_runOrc* =
  if lockState == Collecting: return
  # an explicit collect must be exhaustive: age out every liveness stamp
  # so nothing is pruned, and young→old suspects become roots. Commit of
  # one round may `rememberGenSuspect` further cells (e.g. a dying bridge
  # dropping its last edge into a stamped web), so loop until quiet.
  discard atomicAddFetch(addr gEpoch, 1, ATOMIC_RELAXED)
  var slice = default(CellSeq[Cell])
  while true:
    spillGenSuspects(addr gCtx)
    if not startCollection(1, 0, slice, wait = true, drainAll = true):
      break
    var j = GcEnv()
    runCollection(j, slice)
    when defined(nimOrcStats):
      # collectCycles updates this; GC_runOrc must too (tests/benches read it)
      inc freedCyclicObjects, j.freed
    # every root was owned by another active collection and stays
    # registered (releaseSliceFlags): retrying cannot progress while that
    # collection, possibly a parked batch of an idle thread, holds its tag
    if j.touched == 0: break
  releasePending(all = true)   # GC_fullCollect must not leave a batch parked
  # A single large capture (e.g. reclaiming an 80k-node stamped web after
  # epoch advance) otherwise leaves tens of MB of TLS RawSeq capacity
  # resident for the rest of the process. Partial collects keep the
  # buffers; only an exhaustive collect drops them. Spill first so a
  # last-round suspect is not discarded with the list.
  spillGenSuspects(addr gCtx)
  releaseCollectorScratch()
  # note: aborted SCCs and cross-collection targets legitimately leave
  # re-registered roots behind; other RUNNING threads' local candidates
  # are theirs to collect (exiting threads spill to the orphan buffer)

proc GC_enableOrc*() =
  when not defined(nimStressOrc):
    rootsThreshold = 0

proc GC_disableOrc*() =
  when not defined(nimStressOrc):
    rootsThreshold = high(int)

proc GC_prepareOrc*(): int {.inline.} =
  drainAllStripes()
  adoptOrphans()
  result = gLocalRoots.len

proc GC_partialCollect*(limit: int) =
  if lockState == Collecting: return
  var slice = default(CellSeq[Cell])
  if startCollection(limit + 1, limit, slice, wait = true):
    var j = GcEnv()
    runCollection(j, slice)

proc GC_fullCollect* =
  GC_runOrc()

proc nimYrcThreadTeardown() =
  ## Called when a thread exits (threadimpl): drain our stripe so nothing
  ## of ours is stranded in a queue no other thread hashes to, then spill
  ## our candidate buffer to the global orphan buffer, where the next
  ## collection on any thread adopts it.
  releasePending(all = true)   # nobody else can release this thread's parked batches
  drainStripe(getStripeIdx())
  # Suspects → roots before the orphan spill, otherwise young→old dec
  # targets on this thread would die with the TLS list.
  spillGenSuspects(addr gCtx)
  if gLocalRoots.len > 0:
    acquire gMergeLock
    if roots.d == nil: init(roots)
    for i in 0 ..< gLocalRoots.len:
      add(roots, gLocalRoots.d[i][0], gLocalRoots.d[i][1])
    release gMergeLock
  if gLocalRoots.d != nil:
    deinit(gLocalRoots)
    gLocalRoots.d = nil
    gLocalRoots.len = 0
  releaseCollectorScratch()

proc GC_enableMarkAndSweep*() = GC_enableOrc()
proc GC_disableMarkAndSweep*() = GC_disableOrc()

const acyclicFlag = 1

when optimizedOrc:
  template markedAsCyclic(s: Cell; desc: PNimTypeV2): bool =
    (desc.flags and acyclicFlag) == 0 and (s.rc and maybeCycle) != 0
elif defined(nimony):
  template markedAsCyclic(s: Cell; desc: PNimTypeV2): bool =
    desc != nil # nimony passes nil for a type that cannot form a cycle
else:
  template markedAsCyclic(s: Cell; desc: PNimTypeV2): bool =
    (desc.flags and acyclicFlag) == 0

proc enqueueDec(cell: Cell; desc: PNimTypeV2) {.inline.} =
  ## LOCK-FREE producer for the deferred-dec queue: reserve a slot with a
  ## fetch-add, store the cell, then publish by storing the desc (release;
  ## desc != nil is the ready marker consumers wait for/skip). A reservation
  ## past QueueSize never writes anything — the reserver drains our stripe
  ## to make room and only starts a full collection when the candidate set
  ## is already at threshold (bursty allocators otherwise paid a collect
  ## on every overflow even when a plain drain would suffice).
  let idx = getStripeIdx()
  while true:
    let slot = atomicFetchAdd(addr stripes[idx].toDecLen, 1, ATOMIC_ACQ_REL)
    {.assume: 0 <= slot.} # a reservation counter, reset to 0 only
    if slot < QueueSize:
      stripes[idx].toDec[slot][0] = cell
      atomicStoreN(addr stripes[idx].toDec[slot][1], desc, ATOMIC_RELEASE)
      break
    drainStripe(idx)
    if gLocalRoots.len >= rootsThreshold:
      collectCycles()

proc nimDecRefIsLastCyclicDyn(p: pointer): bool {.compilerRtl, inl.} =
  result = false
  if p != nil:
    enqueueDec(head(p), cast[ptr PNimTypeV2](p)[])

proc nimDecRefIsLastDyn(p: pointer): bool {.compilerRtl, inl.} =
  ## ACYCLIC ref: prompt reclamation, exactly as under --mm:arc. This used to
  ## forward to `nimDecRefIsLastCyclicDyn`, which enqueued the dec and so
  ## dragged every `.acyclic` type through capture/deadness/commit -- the
  ## precise opposite of what the annotation asks for.
  ##
  ## No grace period is needed here, and that is not an accident: the
  ## collector has no way to be holding this cell. It cannot reach it by
  ## traversal, because liftdestructors only emits `nimTraceRef` for fields
  ## whose type is cyclic; and it cannot hold it as a capture root, because
  ## roots come only from `registerLocal` on a drained dec, and an acyclic
  ## dec is never queued now that `nimAsgnYrc` is gated on `canFormAcycle`.
  ## Both halves must stay true together -- prompt reclamation here is only
  ## sound while nothing else puts an acyclic cell into the collector.
  result = false
  if p != nil:
    when hasThreadSupport:
      result = atomicDec(head(p).rc, rcIncrement) == -rcIncrement
    else:
      let cell = head(p)
      if (cell.rc and not rcMask) == 0: result = true
      else: cell.rc = cell.rc -% rcIncrement

proc nimDecRefIsLastCyclicStatic(p: pointer; desc: PNimTypeV2): bool {.compilerRtl, inl.} =
  result = false
  if p != nil:
    enqueueDec(head(p), desc)

proc unsureAsgnRef(dest: ptr pointer, src: pointer) {.inline.} =
  dest[] = src
  if src != nil: nimIncRefCyclic(src, true)

proc yrcDec(tmp: pointer; desc: PNimTypeV2) {.inline.} =
  if desc != nil:
    discard nimDecRefIsLastCyclicStatic(tmp, desc)
  else:
    discard nimDecRefIsLastCyclicDyn(tmp)

template yrcSwapSlot(dest: ptr pointer; src: pointer; desc: PNimTypeV2) =
  when hasThreadSupport:
    let tmp = atomicLoadN(dest, ATOMIC_RELAXED)
    atomicStoreN(dest, src, ATOMIC_RELEASE)
  else:
    let tmp = dest[]
    dest[] = src
  if tmp != nil: yrcDec(tmp, desc)

proc nimAsgnYrc(dest: ptr pointer; src: pointer; desc: PNimTypeV2) {.compilerRtl.} =
  ## YRC write barrier for ref copy assignment. LOCK-FREE: the deferred dec
  ## of the old value doubles as the snapshot-at-the-beginning log (the
  ## collector peeks the toDec queues at commit time), and the direct atomic
  ## incRef of the new value is exactly the rc mutation the collector's
  ## commit-time rc validation observes.
  ##
  ## The slot is read and written with a plain load and a release store, not
  ## an atomic exchange: the collector only ever writes slots of cells it
  ## has proven dead (unreachable, so no mutator can store into them), and
  ## two mutators storing into the same slot without synchronization is a
  ## data race in the program, not something the barrier has to arbitrate.
  ## The release orders the incRef of `src` before its publication, so a
  ## capture that reads `src` from the slot also sees its rc.
  if src != nil: increment head(src)
  yrcSwapSlot(dest, src, desc)

proc nimSinkYrc(dest: ptr pointer; src: pointer; desc: PNimTypeV2) {.compilerRtl.} =
  ## YRC write barrier for ref sink (move). No incRef on source.
  yrcSwapSlot(dest, src, desc)

proc nimMarkCyclic(p: pointer) {.compilerRtl, inl.} =
  when optimizedOrc:
    if p != nil:
      let h = head(p)
      h.rc = h.rc or maybeCycle

# Initialize locks at module load.
initLock(gMergeLock)
initLock(gWaitLock)
initCond(gWaitCond)
for i in 0..<NumStripes:
  initLock(stripes[i].consumerLock)

{.pop.}
