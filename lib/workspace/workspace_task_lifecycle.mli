(** Task lifecycle transition helper. Producers submit completion evidence
    for verification; the terminal verdict is issued by the configured system
    LLM agent at the [Masc_domain.completion_authority] boundary (or by an
    authenticated HITL operator), never by a Keeper action. *)

(** Look up a mutation target in the primary backlog under its lock.
    [Ok None] means the row is absent. The requested id must be valid.
    A second match or a whitespace alias is an invalid state. Read-only
    first-row indexes do not grant writes. *)
val find_for_update :
  task_id:string -> Masc_domain.task list -> Masc_domain.task option Masc_domain.masc_result

(** As [find_for_update], returning [NotFound] on absence. *)
val require_for_update :
  task_id:string -> Masc_domain.task list -> Masc_domain.task Masc_domain.masc_result

(** Install the selected task with its original id in that same snapshot.
    Every other row retains its contents and position. *)
val replace_task : Masc_domain.task -> Masc_domain.task list -> Masc_domain.task list

type invalid =
  | Verification_submission_required
  | Verification_pending_verdict
      (** Agent actions cannot resolve an [AwaitingVerification] obligation;
          the completion-authority entry point owns its verdict. *)
  | Current_owner_required of { current_assignee : string }
      (** A held task cannot be changed by another actor. The assignee comes
          from the same status snapshot as the transition decision. *)
  | Claim_required
      (** Completion evidence cannot be submitted from [Todo]. Claiming first
          establishes the producer whose evidence the authority will judge. *)
  | Invalid_transition

(** Why a verdict does not commit. Only the verdict path produces these, and
    it produces nothing else. *)
type verdict_invalid =
  | Verdict_authority_identity_required
  | Verdict_rejection_reason_required
  | Verification_id_mismatch of { expected : string; actual : string }
      (** The verdict names a submission the producer has since replaced. *)
  | Not_awaiting_verdict  (** The Task is not [AwaitingVerification]. *)

type decision =
  { new_status : Masc_domain.task_status
  ; set_current : string option
  }

type claim_resolution =
  | Worker_claim of
      { claimed_status : Masc_domain.task_status
      ; final_status : Masc_domain.task_status
      }
  | Start_owned of Masc_domain.task_status
  | Self_owned
  | Held_by_other of string
  | Held_terminal of Masc_domain.task_status
  | Held_pending_verdict of { verification_id : string }

(** A fresh claim carries both the intermediate observation and the state
    to persist. Auto-starting a prior claim owned by this actor emits only
    [Start_owned]. [Self_owned] never writes. A pending verdict blocks both. *)
val resolve_claim
  :  same_actor:(string -> bool)
  -> auto_start:bool
  -> agent_name:string
  -> now:string
  -> Masc_domain.task
  -> claim_resolution

val decide
  :  new_verification_id:(unit -> string)
  -> same_agent:(string -> bool)
  -> agent_name:string
  -> task_id:string
  -> task_status:Masc_domain.task_status
  -> action:Masc_domain.task_action
  -> now:string
  -> notes:string
  -> reason:string option
      (** The stated reason, [None] when the caller stated none. *)
  -> (decision, invalid) result

(** Cancel under an authenticated operator's authority. This decision does not
    authenticate the caller. It preserves the actual canceller, accepts all
    nonterminal states, and leaves Cancelled unchanged. Done cannot be
    cancelled. Agent [decide] ownership is unchanged. *)
val decide_operator_cancel :
  operator_id:string -> task_status:Masc_domain.task_status -> now:string ->
  reason:string option -> (decision, invalid) result

(** A verdict decision plus the typed authority provenance the caller records.
    The authority is returned as a sum rather than reconstructed from a
    free-form string, so a system-LLM judge or HITL operator cannot be
    projected as a Keeper/verifier. The producer and verification id are
    returned from the same [AwaitingVerification] snapshot, so downstream
    projections do not need an empty-value fallback. *)
type verdict_decision =
  { decision : decision
  ; authority : Masc_domain.completion_authority
  ; producer : string
  ; verification_id : string
  }

(** Terminal verdict on an [AwaitingVerification] obligation.

    [authority] carries provenance from a caller that authenticated an operator
    or accepted a typed system-LLM judge result. The type separates verdicts
    from Keeper actions; it does not perform authentication itself. An
    approval ends the Task as [Done]; a rejection returns it to its producer. *)
val decide_verdict
  :  authority:Masc_domain.completion_authority
  -> verdict:Masc_domain.completion_verdict
  -> task_id:string
  -> verification_id:string
  -> task_status:Masc_domain.task_status
  -> now:string
  -> notes:string
  -> (verdict_decision, verdict_invalid) result

(** Both delivery records need nonblank identities. A live submission
    cannot also have an approval queued for that Task. *)
val can_stage_verdict :
  task_id:string -> verdict_decision -> Masc_domain.pending_completion_approval list -> bool

(** Whether the action ends what the producer still had to answer. Its write
    then drops the Task's rejection relations, pending and delivered: a queued
    rejection without a relation is read as obsolete. *)
val retires_rejection : Masc_domain.task_action -> bool

(** What a look at a Task under the backlog lock does about the evidence that
    its move needs. Reading a producer's files can take minutes and one lock
    covers every Task, so the evidence is read between two looks, with no lock
    held. *)
type ('obligation, 'evidence) evidence_step =
      ('obligation, 'evidence) Workspace_task_lifecycle_laws.Reading.step =
  | Commit of ('obligation * 'evidence) option
      (** Write the move, with the request for this evidence when it needs one. *)
  | Read of 'obligation
      (** Write nothing, give the lock back and read this. *)
  | Overtaken
      (** Write nothing: the evidence was read for another obligation than this
          look decided. *)

(** [read] is what was read before this look and the obligation it was read
    for. [needed] is the obligation that this look decided. A move that needs
    evidence never commits without it, and a look that was given some asks for
    no more. *)
val evidence_step :
  same:('obligation -> 'obligation -> bool) ->
  read:('obligation * 'evidence) option ->
  needed:'obligation option ->
  ('obligation, 'evidence) evidence_step

(** Whether the backlog version that a caller named still stands.
    [unchanged] is [None] at the first look, which holds the caller to the
    version. At the second it says whether the Task is the one the first look
    saw: other Tasks may have moved the version while the evidence was read. *)
val version_stands : at_version:bool -> unchanged:bool option -> bool

(** The task the producer keeps as [current_task] once a rejection returns
    [rejected_task] to them. The rejected task takes the focus unless
    [current_task] names a different task in [tasks] that [producer] still
    holds as [Claimed] or [InProgress]: a verdict never moves the producer off
    work they started while it was pending. A [current_task] that is missing
    from [tasks], invalid, ambiguous, aliased, finished, awaiting a verdict
    or held by someone else does not keep the focus. The rejected task is
    [InProgress] for the producer either
    way and resumes from its rejection handoff. *)
val focus_after_rejection
  :  producer:string
  -> rejected_task:string
  -> current_task:string option
  -> tasks:Masc_domain.task list
  -> string

val valid_next_actions
  :  same_agent:bool
  -> task_status:Masc_domain.task_status
  -> Masc_domain.task_action list
