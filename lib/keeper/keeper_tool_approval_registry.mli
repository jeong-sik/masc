(** Holds a keeper turn at a tool call until an operator answers, or the wait
    runs out.

    {!Agent_core.Hooks.tool_approval_callback} is synchronous and must return a
    closed decision: its contract says a caller needing a timeout enforces it
    itself and reports [Timed_out]. So the wait lives here — the turn's fiber
    blocks in [await] while the fiber serving the operator's decision calls
    [settle].

    {2 What this is not}

    Not a queue and not a scheduler. One tool call, one waiter, one answer.
    A call whose waiter is gone is not held for later: [settle] says the answer
    arrived too late rather than storing it, because an approval that outlives
    the turn it was asked about would authorize a call nobody is making. The
    answer itself is not lost, though: the HTTP handler passes it to
    {!Keeper_late_approval}, which can settle only the identical call made
    again — never a call nobody is making. *)

type t

val create : unit -> t

val shared : unit -> t
(** The registry the running server uses.

    One instance rather than an installed slot: the turn fiber that waits and
    the HTTP handler that answers have to reach the same waits, and a slot
    would add a state where one of them reaches nothing. [create] stays for
    tests, which want an empty one per case. *)

(** What an operator said about one tool call. *)
type decision =
  | Approve
  | Deny

val decision_to_string : decision -> string
val decision_of_string : string -> decision option

type verification = Outside_text_laws.verification = Slack_verification | Authority_snapshot

(** [Unauthorized] and [Verification_pending] leave the question open.
    [Obsolete] means no reviewer can authorize its original scope. *)
type reviewer_status = Outside_text_laws.reviewer_status =
  | Authorized
  | Unauthorized
  | Verification_pending of verification
  | Obsolete

type outcome =
  | Answered of decision
  | Timed_out
  | Invalidated
      (** The request changed and no answer could authorize the former call. *)
  | Displaced
      (** A second wait opened on the same tool call id and this one was
          dropped. Reported rather than merged: two waits mean the id is not
          identifying one call, and answering both from one decision would
          approve a call the operator never saw. *)

val await_reviewed :
  ?ask:Keeper_tool_question.ask ->
  ?base_path:string ->
  ?check_reviewer:(Outside_text_writer.identity -> reviewer_status) ->
  ?on_timed_out:(unit -> unit) ->
  ?timeout_sec:float ->
  t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  on_registered:(unit -> unit) ->
  keeper_name:string ->
  tool_call_id:string ->
  approval_id:string ->
  tool_name:string ->
  args:string ->
  question:string ->
  because:string ->
  outcome * Outside_text_writer.identity option
(** Return the authenticated reviewer of the answer which won settlement.
    [ask] is what a late answer to this question is matched with, for a process
    that shows the question elsewhere ({!questions}).
    An unauthorized answer leaves a current question open. An obsolete
    question ends with [Invalidated] and no reviewer. *)

val await :
  ?base_path:string ->
  ?on_timed_out:(unit -> unit) ->
  ?timeout_sec:float ->
  t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  on_registered:(unit -> unit) ->
  keeper_name:string ->
  tool_call_id:string ->
  approval_id:string ->
  tool_name:string ->
  args:string ->
  question:string ->
  because:string ->
  outcome
(** Register a wait and block until it settles.

    [base_path], when supplied, scopes displacement, listing, and settlement to
    the workspace that owns this keeper so two workspaces running a keeper with
    the same name never see or settle each other's waits.

    [on_registered] runs once after insertion, outside the registry mutex and
    inside this wait's cleanup scope. A publisher can expose the question and
    receive an immediate answer there. Raising or cancellation removes this
    wait. The timeout starts after the callback returns. When the callback
    returns, an answer already settled during publication remains the outcome.

    [on_timed_out], when supplied, runs once only if this wait actually timed
    out (never if a racing {!settle} or displacement won the wait). Any racing
    {!settle} for the same wait observes [false] only after [on_timed_out]
    finishes, so late-approval recording cannot race ahead of a late answer.

    [timeout_sec], when supplied as [Some sec], bounds how long the call
    waits. When omitted ([None]), the wait does not expire on wall-clock time
    and settles only on {!settle}, displacement, or fiber cancellation.

    [tool_name], [args], [question] and [because] describe the ask for
    {!pending}: a listing of bare call ids gave an operator nothing to decide
    on, so a wait only visible to the stream that opened it timed out
    unanswered whenever that stream's watcher was gone (masc#30034). They
    describe the call; [approval_id] identifies this exact wait independently
    of a recycled provider call ID. [because]
    is the policy's reason for asking rather than running; an operator reading
    the pending list has no other view of the policy table.

    The entry is removed before returning on every path, so a caller that
    raises through [await] — cancellation included — does not leave a waiter
    behind.

    Registering, a timeout and a wait ending with its turn each broadcast
    {!Keeper_tool_approval_broadcast.waits_changed}; a timeout and an ending
    turn broadcast it after the entry is removed. *)

type settlement =
  | Settled
  | Reviewer_unauthorized
  | Review_pending
  | Claim_lost
  | Question_obsolete
  | No_waiter

val settle_reviewed :
  ?base_path:string ->
  ?reviewer:Outside_text_writer.identity ->
  claim:(unit -> bool) ->
  t ->
  keeper_name:string ->
  tool_call_id:string ->
  approval_id:string ->
  decision ->
  settlement
(** [Reviewer_unauthorized] and [Review_pending] leave the question open
    without calling [claim].
    The reviewer check runs outside the registry lock. If the exact waiter
    is still present under the lock, [claim] may commit a prompt transition
    before this call wakes it. It must be atomic and must never perform I/O,
    block or re-enter the registry. A lost claim consumes nothing.
    [No_waiter] never calls [claim]. A timed-out question requires a
    separate check and claim in the late-answer store. *)

val settle :
  ?base_path:string ->
  ?reviewer:Outside_text_writer.identity ->
  t ->
  keeper_name:string ->
  tool_call_id:string ->
  approval_id:string ->
  decision ->
  bool
(** Answer the exact wait the operator saw. A wait with [check_reviewer] requires
    the authenticated [reviewer] to pass that check. An unauthorized answer
    leaves the wait open for the person who can settle it. The optional workspace [base_path],
    Keeper, provider call ID and immutable approval ID are compared under the
    registry lock before removal.
    Returns [false] for a replaced, obsolete, timed-out, answered or unknown wait. Callers report that
    rather than treating it as success, so an operator is not told a call was
    approved when nothing was listening. A settled wait broadcasts
    {!Keeper_tool_approval_broadcast.waits_changed} once it is removed. *)

(** One wait, for the operator-facing listing. The description fields say
    what is being asked; [approval_id] identifies the exact wait. [asked_at] is the
    registry clock's reading at registration, before [on_registered] publishes
    the question. It can precede publication and the timeout's start, so a
    consumer derives observation age, not an absolute deadline, from it. *)
type pending = Keeper_tool_question.pending =
  { keeper_name : string
  ; tool_call_id : string
  ; approval_id : string
  ; tool_name : string
  ; args : string
  ; question : string
  ; because : string
  ; asked_at : float
  ; timeout_sec : float option
  }

val is_pending :
  t -> base_path:string -> keeper_name:string -> tool_call_id:string -> approval_id:string -> bool
(** Check the exact workspace and question before displaying a new control.
    A timeout in progress and a remembered decision have no live waiter. *)

val pending : ?base_path:string -> t -> pending list
(** Every wait currently open (optionally scoped to [base_path]), oldest first. *)

val questions : t -> base_path:string -> keeper_name:string -> Keeper_tool_question.t list
(** The Keeper's open waits that were given an [ask], oldest first. *)

(** {1 Questions of a Keeper in a process of its own}

    The Keeper waits in its own process, and the server shows its questions and
    takes the answers. *)

type elsewhere =
  { questions : unit -> pending list  (** What that process says is open. *)
  ; settle :
      reviewer:Outside_text_writer.identity option ->
      tool_call_id:string ->
      approval_id:string ->
      decision ->
      settlement
        (** Waits for that process's {!settle_reviewed}. *)
  }

val ask_elsewhere : t -> base_path:string -> keeper_name:string -> elsewhere -> unit -> unit
(** From now on {!pending} and {!is_pending} hold those questions too, and
    {!settle_reviewed} of one goes there. Its [claim] runs after the answer has
    won. Returns the removal. *)

val timed_out_elsewhere : t -> unit
(** Counts one of them in {!outcome_totals}. *)

type outcome_totals =
  { answered_total : int
  ; timed_out_total : int
  }
(** Process-lifetime counts of how waits ended, for the health section's
    timeout measurement (design D3). [answered] counts every wait an
    operator decision released, including one settled as its timeout
    passed; [timed_out] counts only waits the timer ended. Displacements
    and cancellations are in neither — one is the registry refusing to
    guess, the other is the owner leaving. *)

val outcome_totals : t -> outcome_totals
(** The running totals under the registry lock. Every [create] starts at
    zero, so test registries measure only their own waits; per-process
    counters restart with the process and are labelled as such where they
    are surfaced. *)
