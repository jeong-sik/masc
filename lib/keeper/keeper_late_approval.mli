(** Remembers an operator's answer that arrived after its wait was gone, so
    the identical retried call is settled by it once instead of asking again.

    {2 Why a late answer is preserved}

    The decision an operator makes is about the call, and the call outlives
    the wait that first asked about it: a wait that times out blocks that one
    call and the Keeper carries on, the identical call comes back under a
    fresh tool call id, and the gate asks again. Without this module the
    operator's first answer is dropped and they answer the same question
    twice.

    {2 How this squares with the registry's design}

    {!Keeper_tool_approval_registry} declares that a call whose waiter is
    gone is not held for later, "because an approval that outlives the turn
    it was asked about would authorize a call nobody is making." Nothing
    here authorizes a call nobody is making: a remembered answer settles
    nothing by itself. The retry must match the workspace, Keeper, tool,
    canonical arguments and, for Slack, continuous owner registration.
    One such retry consumes the answer. A call the
    keeper never retries never runs, and a second identical call is asked
    about as usual.

    {2 Safety rules}

    - {!Keeper_approval_request_fingerprint.request_fingerprint} canonicalizes
      arguments. Slack calls incorporate the verified registration into a
      distinct fingerprint. The journal omits the raw registration.
    - Deny is remembered exactly like approve: a remembered refusal spares
      the operator the same question twice too.
    - One use consumes the memory. The operator approved this call once, not
      every call that looks like it.
    - The memory is bounded in time: a remembered answer counts for
      {!ttl_sec}, and an entry older than that is reaped on the next
      operation and treated as no memory — the call is asked about again.
      A 180-second-window human decision must not become a permanent
      credential: days later, the identical call arrives in a context the
      operator never saw. This is a safety bound on how long one decision
      can authorize, the class of bound the constitution's budget_gate
      prohibition explicitly exempts.
    - The age bound is also what makes the yolo stance safe to flip. While a
      keeper stands in [Yolo] the gate never asks and never consumes, so
      entries would pile up unconsumed; without the age check a memory
      banked before the flip would fire on the first gated call after the
      flip back. With it, a stale entry reads as no memory. *)

type t

val create : unit -> t

val bind_to_journal :
  ?now:float -> base_path:string -> t -> unit
(** Bind the store to the gate root's decision journal
    ({!Keeper_gate_path.late_approval_log}) and restore its view from the
    journal synchronously, before any turn can consult the store (design
    D2): a remembered answer must already stand when the first identical
    retry after a restart arrives, and a lazy restore could answer an ask
    the operator already settled.

    Restore validates every complete v3 row before replay. Rows carrying
    this schema's tag that violate its contract, or unavailable storage,
    fence mutations until a successful explicit restore. A complete row the
    schema cannot read at all — a foreign or future schema's line, or text
    that is not a JSON object — is replayed as nothing instead: it is
    counted by {!journal_skipped}, logged, and left in the journal, so one
    unreadable line cannot stop the whole store.
    A bound store durably appends every mutation; a known commit receipt
    survives cleanup failure, while an unconfirmed append fences the store. The server binds the shared
    store once at boot; tests bind per-store temp directories. Calling it
    twice rebinds and re-restores (the second read is the journal plus
    whatever the first bound period appended). The [?now] injection exists
    so tests can restore with a fixed clock, matching the other
    operations. *)

val restore : ?now:float -> base_path:string -> t -> unit
(** The explicit un-fence the fencing contract names: the same synchronous
    rebind-and-re-restore {!bind_to_journal} performs at boot, callable while
    the store is up. The operator-facing surface for this is the CanAdmin
    journal-restore endpoint (design D4); corrupt rows are never rewritten or
    skipped by the library — a moved-aside journal file is what a successful
    restore reads after {b Corrupt_journal}, and an again-readable journal is
    what it reads after {b Journal_unavailable}. *)

val journal_stats : t -> (int64 * int) option
(** [(bytes, rows)] of the bound journal file, read from the actual file so a
    fenced store still reports its size, or [None] when the store is unbound
    or the file cannot be stat'd. The bounded-boot-read observation the
    design's D4a promises: the fence never hides how big the journal has
    grown, so growth without a working lane is visible before the next boot
    pays for it. *)

type journal_error = Corrupt_journal of string | Journal_unavailable of string
val journal_error : t -> journal_error option
(** A restore error fences all journal mutations; no uncertain count establishes health. *)
val journal_skipped : t -> int
(** Complete journal rows the last [bind_to_journal] restore could not read
    under this schema — a foreign or future schema's line, text that is not
    JSON, or JSON that is not an object. They replay as nothing and are
    counted here so the skip stays observable; the journal file itself is
    never cleaned, so the skipped rows keep their durable evidence, and
    each skipped row is also logged. The count is per restore: it resets to
    0 on every [bind_to_journal]. Rows that carry this schema's tag but
    violate its contract do not count here — they fail the restore
    ({!journal_error}) instead. *)
type uncertain_attempt =
  { consume_id : string; base_path : string; keeper_name : string
  ; tool_name : string; args_fingerprint : string; consumed_at : float }
val uncertain_attempts : t -> base_path:string -> (uncertain_attempt list, journal_error) result
(** Authenticated workspace projection; every acknowledgement names one consume. *)

val journal_uncertain : t -> int
(** The count of consumed late answers whose deliver row is missing — the
    outcome-unknown window design D2 names. [take] attempts [op=deliver] before returning the decision; if
    that append fails it still returns, so consume-only evidence cannot
    establish whether the caller subsequently dispatched. Restores surface that window here, and health's
    [keeper_hitl_gate.late_uncertain] carries the count to the operator
    (acked by {!ack_uncertain}; an ack is a warning acknowledgement, never a
    re-authorization). Uncertain attempts do not expire with authorization TTL. *)

type ack_outcome =
  | Acked
      (** The named consume-only tail is now acknowledged; [journal_uncertain]
          drops by one and the ack stands in the journal across restarts. *)
  | Ack_not_journaled
      (** The journal append failed: the count is unchanged, so the tail
          keeps asking to be acknowledged. *)
  | Not_uncertain
      (** No consume-only tail stands for this identity — already delivered,
          already acked, or never consumed here. *)

val ack_uncertain :
  t ->
  ?now:float ->
  base_path:string ->
  keeper_name:string ->
  consume_id:string ->
  unit ->
  ack_outcome
(** Acknowledge one consume-only tail by authenticated workspace, Keeper and consume ID;
    tool/fingerprint are read from the stored attempt (design D4/§7): the operator has seen the outcome-unknown
    warning. An ack is a warning acknowledgement and never a
    re-authorization — nothing is re-applied, no remembered answer is
    restored, no new attempt is permitted by it, and the
    execution-ledger readback stays the only basis for any manual
    disposition. The ack is durably appended before the count drops, so it
    survives restarts the same way the consume it answers does. *)

val shared : unit -> t
(** The store the running server uses.

    One instance rather than an installed slot: the gate that records a
    timed-out ask, the HTTP handler that receives the late answer, and the
    next turn's gate that consumes it must all reach the same store.
    [create] stays for tests, which want an empty one per case. *)

val ttl_sec : float
(** How long a remembered answer still counts as the decision the operator
    just made: 900s.

    The live wait gives an operator 180s to answer (the server's
    [approval.wait_sec]); a remembered answer extends that
    same moment to the retry the operator already knows is coming. Fifteen
    minutes is that order — minutes past the live window, nowhere near
    days. Inside it, the identical call arriving is recognizably the retry
    that prompted the answer; past it, the conversation has moved on and
    the answer was about a moment that no longer holds. *)

val note_timed_out :
  t ->
  ?scope:Yojson.Safe.t ->
  ?now:float ->
  ?slack_registration:string ->
  ?slack_owner_registration:string ->
  base_path:string ->
  keeper_name:string ->
  tool_call_id:string ->
  approval_id:string ->
  tool_name:string ->
  args:Yojson.Safe.t ->
  unit ->
  unit
(** Record what a wait that ended unanswered was asking about, so a late
    answer can be attributed to its exact [approval_id]. Called by the gate when
    {!Keeper_tool_approval_registry.await} returns [Timed_out].
    [slack_registration] binds a retry to the admitted sender. The second
    binding, [slack_owner_registration], identifies the only reviewer
    allowed to answer after timeout. A Slack ask needs both. Only the
    fingerprints reach the journal. The description is taken
    from the ask itself, never from the answering
    client, so a late answer cannot attach itself to a call it was not
    shown.

    [base_path] is the asking workspace the gate runs under, part of the
    ask's identity: workspaces that share the gate root cannot have their
    asks answered by each other's operators (design D2). When the store is
    {!bind_to_journal}-bound, the record is durably appended first and the
    memory only holds what the journal acknowledged; an append failure
    keeps no memory, so the identical retry is asked about again.

    [now] defaults to the wall clock at this I/O boundary; the gate passes
    its own clock's reading so ages are measured against the same clock
    family the wait ran on, and tests inject it. *)

(** {1 Asked again} *)

val asked_again :
  t ->
  now:float ->
  base_path:string ->
  keeper_name:string ->
  Keeper_tool_question.call ->
  unit
(** The call is about to be asked about once more. Every earlier question about
    it that ended unanswered is withdrawn, so an answer to one of those finds
    {!No_matching_ask} and only the answer to the new question counts. A store
    that another process keeps hears of the new question by itself. *)

(** {1 A store that another process keeps}

    A Keeper that runs in a process of its own asks in that process, and the
    server alone writes the journal and takes the late answers. *)

type elsewhere =
  { take :
      Keeper_tool_question.call ->
      (Keeper_tool_approval_registry.decision * Outside_text_writer.identity option) option
  ; timed_out : Keeper_tool_question.ask -> unit
        (** Returns once the question is kept. *)
  }

val hold_elsewhere : t -> elsewhere -> unit
(** {!take_reviewed}, {!note_timed_out} and {!asked_again} of this store go
    there from now on. *)

val note :
  t -> now:float -> base_path:string -> keeper_name:string -> Keeper_tool_question.ask -> unit
(** {!note_timed_out} here, for a question asked in another process. *)

val take_here :
  t ->
  now:float ->
  base_path:string ->
  keeper_name:string ->
  Keeper_tool_question.call ->
  (Keeper_tool_approval_registry.decision * Outside_text_writer.identity option) option
(** {!take_reviewed} here, for a call made in another process. *)

val withdraw_earlier_asks :
  t -> now:float -> base_path:string -> keeper_name:string -> Keeper_tool_question.call -> unit
(** {!asked_again} here, for a question asked in another process. *)

(** What a late answer found. *)
type remember_outcome =
  | Reviewer_unauthorized  (** This actor cannot settle the pending question. *)
  | Review_pending  (** Retry when the app and account log can be verified. *)
  | Remembered of { tool_name : string }
      (** The call id named a wait that timed out here; the answer now
          stands for the next identical call. *)
  | No_matching_ask
      (** The call id was never held, was already answered, or timed out
          longer ago than {!ttl_sec}. Nothing is remembered: an answer that
          cannot be attributed to an ask this process made — recently — is
          discarded. *)

val remember_late :
  t ->
  ?reviewer:Outside_text_writer.identity ->
  ?claim:(unit -> bool) ->
  ?now:float ->
  base_path:string ->
  keeper_name:string ->
  tool_call_id:string ->
  approval_id:string ->
  actor:string ->
  Keeper_tool_approval_registry.decision ->
  unit ->
  remember_outcome
(** Attribute an answer whose wait is gone. For a Slack question the
    registered owner must match the original approval before [claim] can
    retire a button. A refused actor or unavailable authority leaves the
    question available. Reads and claims happen outside the store mutex. Only an ask that actually timed
    out here (recorded by {!note_timed_out}) under the same [base_path], and
    is no older than {!ttl_sec}
    matches, so the remembered decision always descends from a question the
    operator was really shown. Timed-out asks
    additionally require the immutable [approval_id] of the question shown
    to the operator, even when provider call IDs are reused. When
    bound, the decision is journaled before it
    stands; an append failure reports [No_matching_ask] so the caller tells
    the operator the answer could not be kept rather than silently dropping
    it.

    [actor] is the authenticated caller recorded at the HTTP boundary
    (task-1662) — who made this decision outlives the HTTP request, so it is
    threaded here rather than read back from the answering client. *)

val take_reviewed :
  t ->
  ?scope:Yojson.Safe.t ->
  ?now:float ->
  ?slack_registration:string ->
  base_path:string ->
  keeper_name:string ->
  tool_name:string ->
  args:Yojson.Safe.t ->
  unit ->
  (Keeper_tool_approval_registry.decision * Outside_text_writer.identity option) option
(** Consume one answer under the exact principal and writer scope.
    Supply the recorded transport identity for a fresh authority check. *)

val take :
  t ->
  ?now:float ->
  ?slack_registration:string ->
  base_path:string ->
  keeper_name:string ->
  tool_name:string ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_approval_registry.decision option
(** The remembered answer for this exact call under this [base_path] and
    [slack_registration], if one stands. An ordinary call cannot consume a
    Slack answer.
    A hit is removed: the operator approved this call once, not
    every call that looks like it.

    The consume is durably journaled before the decision is returned (design
    D2's order contract): an append failure reads as [None] and changes
    nothing, so a restart re-offers the decision rather than silently
    dropping it — the safe side of "duplicate authorization is worse than
    re-asking". Before returning the decision, an [op=deliver] row is attempted;
    a failure still returns the decision and leaves the consume in
    {!journal_uncertain}'s outcome-unknown window. Entries older than
    {!ttl_sec} are reaped before the lookup, so a stale memory reads as
    [None] — no memory — and the call is asked about again. *)

(** {1 Decision attribution}

    Who made a remembered decision. The stamp is taken from the
    authenticated HTTP caller, never from the answering client's own
    accounting of itself (task-1662): a self-reported identity would let the
    answering client write any name into the ledger. Consumed entries are
    gone by the time {!take} returns, so the stamp is visible only through
    the module's own log lines and for as long as the memory stands. *)

(* No [For_testing] seam here. The operator review of task-1665 removed the
   only one ([fail_next_deliver]): a store-internal mutable flag that a
   production append branch checked on every call is test-only state living
   in the shipped type. Tests now write consume-only tails straight to the
   journal file and restore, which is the real crash shape anyway. *)
