type verifier_slot_kind = Catalog_slot | Cli_slot | Explicit_runtime

type verifier_execution_reference =
  | Native_execution of {call_id:string}
  | Official_session
(** A native call has a canonical journal locator. An official client owns its
    existing session beneath the original's stable Keeper namespace; that
    session alone is not a replay permission or a recoverable verdict. *)
(** A completion review retains this admission kind while its acquired lane runs. *)

(** MASC MCP core domain types. *)

include module type of struct
  include Ids
end

val now_iso : unit -> string
val parse_iso8601_opt : string -> float option

type agent_status =
  | Active
  | Busy
  | Listening
  | Inactive
[@@deriving show { with_path = false }]

val agent_status_to_string : agent_status -> string

val agent_status_of_string_opt : string -> agent_status option
val agent_status_to_yojson : agent_status -> Yojson.Safe.t
val agent_status_of_yojson : Yojson.Safe.t -> (agent_status, string) result

type agent_meta =
  { session_id : string
  ; agent_type : string
  ; pid : int option [@default None]
  ; hostname : string option [@default None]
  ; tty : string option [@default None]
  ; parent_task : string option [@default None]
  ; keeper_name : string option [@default None]
  ; keeper_id : string option [@default None]
  }
[@@deriving yojson { strict = false }, show]

type agent =
  { id : Agent_id.t option
  ; name : string
  ; agent_type : string
  ; status : agent_status
  ; capabilities : string list
  ; current_task : string option
  ; session_bound_at : string
  ; last_seen : string
  ; meta : agent_meta option
  }
[@@deriving show]

(** The agent's stored record while it holds the given Task, or none: a Task
    makes it [Busy] and no Task makes it [Active]. Every write of
    [current_task] goes through here, so the two fields agree. *)
val agent_with_task : agent -> string option -> agent

val agent_to_yojson : agent -> Yojson.Safe.t
val agent_of_yojson : Yojson.Safe.t -> (agent, string) result
val iso8601_of_unix_seconds : float -> string

(** Actions an *agent* may drive. A completion verdict is not among them; a
    trusted operator or judge caller constructs its authority provenance
    outside this surface. *)
type task_action = Shared_types.Task_action.t =
  | Claim
  | Start
  | Done_action
      (** Not parsed from tool input. A verdict that produces Done records its
          transition observation under this action. *)
  | Cancel
  | Release
  | Submit_for_verification
[@@deriving show]

(** Rejects ["approve"] / ["reject"] with an explanation naming
    [completion_authority], rather than reporting them as unknown actions. *)
val task_action_of_string : string -> (task_action, string) result

val task_action_to_string : task_action -> string
val all_task_actions : task_action list
val valid_task_action_strings : string list

(** Verdict provenance. Constructors do not authenticate their string payload;
    a trusted operator or the system LLM agent boundary must construct the
    value. The system LLM agent is not a Keeper and does not participate in
    the Keeper task-action or lifecycle surfaces. *)
type completion_authority =
  | Human_operator of { operator_id : string }
  | System_llm_agent of { agent_run_id : string }
[@@deriving show, eq]

type completion_verdict =
  | Verdict_approved
  | Verdict_rejected of
      { reason : string
      ; flaws : Rejection_flaws.t option
            (** [None] when the rejection names no flaws, as an operator's
                never does. *)
      }
[@@deriving show]

(** The verdict's kind without its reason, and the one word event rows and
    payloads carry for it. *)
module Completion_verdict_tag : sig
  type t =
    | Approved
    | Rejected

  val all : t list
  val equal : t -> t -> bool
  val to_string : t -> string

  val of_string : string -> t option
  (** [None] for a word that names no verdict. *)
end

val completion_verdict_tag : completion_verdict -> Completion_verdict_tag.t

val completion_authority_actor : completion_authority -> string
val completion_authority_kind : completion_authority -> string
val completion_authority_has_identity : completion_authority -> bool
(** Whether the provenance carries a non-empty authenticated identity. *)

(** A rejection that named flaws, as its Task keeps it (RFC
    a-production-template-brings-qualified-desks-and-typed-checks D5). A
    Task's rows are oldest first and form its chain of such rejections: a
    release keeps them, and only deleting the Task removes them.
    {!Flaw_rejection_chain} adds a row. *)
module Flaw_rejection : sig
  (** How the row's flaws compare with the chain's baseline: the latest
      earlier row that is not [Not_shrinking]. *)
  type progress =
    | First  (** No earlier row was the baseline. *)
    | Shrunk  (** The ids are a proper subset of the baseline's. *)
    | Not_shrinking of { previous : Rejection_flaws.t }  (** The baseline's flaws. *)
  [@@deriving show, eq]

  type t =
    { verification_id : string
    ; authority : completion_authority
    ; flaws : Rejection_flaws.t
    ; progress : progress
    ; rejected_at : string
    }
  [@@deriving show, eq]

  val list_to_yojson : t list -> Yojson.Safe.t

  (** Refuses a row that does not read and a verification id named twice. *)
  val list_of_yojson : Yojson.Safe.t -> (t list, string) result
end

(** What the producer places before the authority: the evidence references
    of work it believes is finished. The request record the authority reads
    carries it. *)
type verification_claim =
  | Completion_evidence of { evidence_refs : string list }

type task_status =
  | Todo
  | Claimed of { assignee : string; claimed_at : string }
  | InProgress of { assignee : string; started_at : string }
  | AwaitingVerification of
      { assignee : string
      ; started_at : string
      ; submitted_at : string
      ; verification_id : string
      }
      (** No verifier binding. [started_at] preserves the producer's original
          work start across submission and rejection; [verification_id] joins
          to the evidence record the authority reads. *)
  | Done of { assignee : string; completed_at : string; notes : string option }
  | Cancelled of { cancelled_by : string; cancelled_at : string; reason : string option }
[@@deriving show, eq]

(** A {!task_status} constructor without its payload: what a status filter
    names. *)
module Task_status_tag : sig
  type t =
    | Todo
    | Claimed
    | In_progress
    | Awaiting_verification
    | Done
    | Cancelled

  val all : t list
  val equal : t -> t -> bool
  val to_string : t -> string

  val of_string : string -> t option
  (** The tag whose {!to_string} is exactly the input. *)
end

val task_status_tag : task_status -> Task_status_tag.t
val task_status_to_string : task_status -> string
val string_of_task_status : task_status -> string
val task_status_icon : task_status -> string
val task_display_assignee : task_status -> string
(* [task_actor] and [task_actor_of_status] stay inside this module. They exist
   so the three questions below cannot disagree about [Done] and [Cancelled] --
   each is a total match over the same sum -- and that job is done entirely
   here. Nothing outside ever named the type or its constructors, so exporting
   them offered a second vocabulary for "who acted on a Task" beside the three
   answers that are actually asked for. [task_actor_name] had no caller at all
   and is gone. *)

(** Who owes work now. [Done] and [Cancelled] owe nothing. *)
val task_assignee_of_status : task_status -> string option

(** Who did or is doing the work, including after completion. [Cancelled]
    answers [None]: its canceller ended the work rather than performing it. *)
val task_performer_of_status : task_status -> string option
val task_status_is_terminal : task_status -> bool
val task_status_is_done : task_status -> bool
(** Wire names from the same closed vocabulary used by the status parser. *)
val valid_task_status_strings : string list
val task_status_to_yojson : task_status -> Yojson.Safe.t
val task_status_of_yojson : Yojson.Safe.t -> (task_status, string) result
(** Every lifecycle timestamp ([claimed_at], [started_at], [submitted_at],
    [completed_at], [cancelled_at]) must be present and RFC 3339. A missing or
    malformed value is an [Error], never an empty or substituted time. A
    [notes] or [reason] that is neither a string nor null is an [Error] too. *)

(** Latest recorded execution references. A Keeper session is the trace;
    direct operations can change within one trace. A batch records its
    execution owner, through which the operation store lists the members.
    Fields are independent and are not a per-Task usage ledger. *)
type task_execution_links =
  { operation_id : string option [@default None]
  ; session_id : string option [@default None]
  }
[@@deriving show, yojson { strict = true }, eq]

(** No producer has been linked yet. A task starts here and stays here until a
    runtime records the operation or session that carried it out. *)
val no_execution_links : task_execution_links

type task_contract =
  { completion_contract : string list [@default []]
  ; required_evidence : string list [@default []]
  ; inspect_gate_evidence : string list [@default []]
  ; verify_gate_evidence : string list [@default []]
  }
[@@deriving show, yojson { strict = false }, eq]

type task_handoff_context =
  { summary : string [@default ""]
  ; reason : string option [@default None]
  ; next_step : string option [@default None]
  ; failure_mode : string option [@default None]
  ; evidence_refs : string list [@default []]
  ; updated_at : string option [@default None]
  ; updated_by : string option [@default None]
  }
[@@deriving show, yojson { strict = false }, eq]
(** [evidence_refs] contains evidence-reference wire values, not Task or
    verification correlation IDs. Rejected verification identity belongs to
    the typed verdict/outbox/event records. *)

(** A handoff context as a task stores it. [Handoff_unreadable] keeps the
    stored JSON value the current decoder refused, with the refusal, and
    {!task_to_yojson} writes [raw] back unchanged: a backlog rewrite for an
    unrelated mutation does not erase it (#38219). *)
type stored_handoff_context =
  | Handoff_decoded of task_handoff_context
  | Handoff_unreadable of { raw : Yojson.Safe.t; reason : string }
[@@deriving show, eq]

val stored_handoff_context_of_yojson : Yojson.Safe.t -> stored_handoff_context
val stored_handoff_context_to_yojson : stored_handoff_context -> Yojson.Safe.t

(** A stored [Handoff_unreadable] that a transition overwrote with a new
    note. The transition's log row carries it, so the replaced value is
    recorded rather than dropped by the replacement (#38219). *)
type replaced_unreadable_handoff =
  { replaced_raw : Yojson.Safe.t
  ; replaced_reason : string
  }
[@@deriving show, eq]

(** [{"raw": <stored value>, "reason": <decoder refusal>}]. *)
val replaced_unreadable_handoff_to_yojson : replaced_unreadable_handoff -> Yojson.Safe.t

(** The "why" behind a transition that stopped work, from whichever argument
    carried it. [transition_task_r] takes an explicit [reason];
    [release_task_r] takes none and forwards only a handoff context.
    [task_handoff_context.reason] is the same concept under a different
    argument, so it is read when the explicit one is blank, then
    [task_handoff_context.summary].

    Single definition on purpose: the committed broadcast and the author wake
    both answer "why did this stop", and resolving it separately let them
    disagree about the same cancellation. [None] when neither carries a
    non-blank reason. An unreadable stored handoff states no reason; the
    note's own display names it unreadable. *)
val stated_reason :
  reason:string option -> handoff_context:stored_handoff_context option -> string option

type task =
  { id : string
  ; title : string
  ; description : string
  ; task_status : task_status
  ; priority : int
  ; files : string list
  ; created_at : string
  ; created_by : string option
  ; predecessor_task_id : string option
        (** write-once lineage pointer to the terminal task this
            one re-runs. Set only at creation; transitions carry it through. *)
  ; released_rejection_verification_id : string option
        (** The rejection whose delivery ended on release of this Task.
            Claims, starts and further releases keep the ID for the next
            submission. Submitting or cancelling clears it. It grants no
            delivery rights and carries no previous owner's evidence. *)
  ; contract : task_contract option
  ; execution_links : task_execution_links
        (** Runtime identifiers attached after creation by whichever execution
            picks the task up. Separate from [contract] so linking them never
            rewrites what counts as done. *)
  ; handoff_context : stored_handoff_context option
  ; cycle_count : int
  ; flaw_rejections : Flaw_rejection.t list
        (** The rejections that named flaws, oldest first. *)
  }
[@@deriving show, eq]

(** When the Task last changed state, from the timestamp its status carries.
    [Todo] falls back to creation. Defined once: two byte-identical copies
    lived in the execution and goals projections, one per surface. *)
val task_last_transition_at : task -> string

val task_to_yojson : task -> Yojson.Safe.t

val released_rejection_fields : string option -> (string * Yojson.Safe.t) list
(** Shared by Task listings and claim receipts. [None] omits the key. *)

(** Listing row without the task body: [id], [title], [priority], [created_at],
    any released rejection ID and the status fields ([status], [assignee], timestamps). Completion
    [notes] are omitted; [task_to_yojson] preserves the full record. *)
val task_compact_to_yojson : task -> Yojson.Safe.t

(** Reads what {!task_to_yojson} writes. A field that is missing or has another
    type is an [Error]: no value is put in its place, because the next write
    of the whole backlog would store it. *)
val task_of_yojson : Yojson.Safe.t -> (task, string) result

(** The task-status fact that prevents an agent claim. *)
type task_claim_block =
  | Claim_block_pending_verdict of { verification_id : string }
  | Claim_block_not_todo of task_status

type task_claim_decision =
  | Claim_available
  | Claim_unavailable of task_claim_block

val task_claim_decision_for_status :
  task_status -> task_claim_decision
(** Claim admission derived only from the persisted task status. This is the
    status-level SSOT used by both the full-task projection and lifecycle
    transitions. *)

val task_claim_decision :
  task -> task_claim_decision
(** Deterministic claim decision for queue/admission surfaces. An
    [AwaitingVerification] task is unavailable to agents until a completion
    authority commits its verdict. *)

val task_claim_next_action_is_claimable :
  task -> bool

type message_mention_delivery =
  | Mention_passive
  | Mention_pending
  | Mention_accepted
  | Mention_rejected
[@@deriving yojson, show]

(** The kinds of message this codebase writes. {!message.msg_type} stays the
    string on disk; read it with {!message_kind_of_string}. *)
type message_kind =
  | Msg_broadcast
  | Msg_session_bound
  | Msg_cache_invalidated

val message_kind_to_string : message_kind -> string

(** [None] for a type this build does not write. *)
val message_kind_of_string : string -> message_kind option

(** Where the broadcast was submitted, established by its producer. An
    external request can use a Keeper's credential without being its runtime. *)
type broadcast_sender_origin =
  | Keeper_runtime
  | External_request
  | Authenticated_operator

(** How to interpret a message's [mention], including on outbox replay.
    [Resolve_mentions] carries any additional addresses for context only.
    [Exact_keeper] names the Keeper selected by the producer. An alias must
    never redirect its receipt or its transcript row to another Keeper.
    [Routing_unrecorded] denotes a stored row with no routing field. Even
    a single ordinary address now writes [Resolve_mentions []] explicitly. *)
type broadcast_routing =
  | Routing_unrecorded
  | Resolve_mentions of string list
  | Exact_keeper

type message =
  { request_id : string
  ; seq : int
  ; from_agent : string [@key "from"]
  ; sender_origin : broadcast_sender_origin option [@default None]
  ; msg_type : string [@key "type"] [@default "broadcast"]
  ; content : string
  ; mention : string option [@default None]
  ; routing : broadcast_routing [@default Routing_unrecorded]
  ; workspace_only : bool [@default false]
      (** An external notice published without a recipient. This decision
          precedes any task-cache rewrite and survives delivery retries.
          Older rows keep the policy they were published under. *)
  ; mention_delivery : message_mention_delivery
  ; timestamp : string
  ; trace_context : string option [@default None]
  ; expires_at : float option [@default None]
  }
[@@deriving yojson { strict = false }, show]

type workspace_state =
  { protocol_version : string
  ; project : string
  ; started_at : string
  ; message_seq : int
  ; active_agents : string list
  }
[@@deriving yojson { strict = false }, show]

(** A delivery obligation owned by the same commit as its rejected verdict. *)
type pending_completion_rejection =
  { task_id : string
  ; verification_id : string
  ; producer : string
  ; reason : string
  ; authority : completion_authority
  ; committed_at : string
  }
[@@deriving show]

(** Approval delivery is committed with the completed Task. *)
type pending_completion_approval =
  { task_id : string
  ; verification_id : string
  ; producer : string
  ; authority : completion_authority
  ; committed_at : string
  }
[@@deriving show]

type task_deletion_phase = Cleanup_required of string list | Cleanup_verified
[@@deriving show]

type task_deletion_task_id = private string
[@@deriving show, eq]

val task_deletion_task_id_of_string :
  string -> (task_deletion_task_id, string) result
(** Validated task identity for durable deletion receipts. Delegates to
    {!Validation.Task_id.validate} so both write paths and backlog
    decoding enforce one exact identity contract. *)

val task_deletion_task_id_to_string : task_deletion_task_id -> string

type task_deletion_receipt =
  { deletion_id : string
  ; deleted_task_id : task_deletion_task_id
  ; requested_at : string
  ; phase : task_deletion_phase
  }
[@@deriving show]

val task_deletion_receipt_to_yojson : task_deletion_receipt -> Yojson.Safe.t

type task_creation_request_id = private string
[@@deriving show, eq]

val task_creation_request_id_of_string :
  string -> (task_creation_request_id, string) result
(** Non-blank opaque client identity. Preserves the original bytes; neither a
    title nor a deduplication key, credential or authority to repeat an effect. *)
val task_creation_request_id_to_string : task_creation_request_id -> string

type task_creation_receipt = {
  creation_request_id : task_creation_request_id;
  created_task_id : string;
}
[@@deriving show]
(** A creation fact committed in the same backlog replacement as its Task.
    Repeated request identities remain separate facts, never suppress creation. *)

(** Task backlog snapshot. [version] is the monotonic commit revision —
    stamped +1 per commit by [Workspace_backlog.write_backlog_result] (the
    single commit point; callers never hand-bump). It is the
    optimistic-concurrency token for task transitions. OCaml's 63-bit [int]
    serves as the monotonic integer. The field is required by the current
    contract; absent, malformed, or non-positive values fail the decode
    (fail-closed — corruption must not silently rewind the revision).
    [last_updated] is stamped at the same commit point; display only —
    never an ordering input. *)
type backlog =
  { tasks : task list
  ; patchbay_task_inputs : Patchbay_task_input.t
  ; pending_completion_rejections : pending_completion_rejection list
  ; delivered_completion_rejections : pending_completion_rejection list
    (** Current relation after delivery ACK. Its complete record has the same
        strict codec as pending delivery. Each Task appears at most once across
        the two sets; lifecycle changes retire both atomically. Both wire
        fields are required: a Task in neither set has no rejection left to
        answer, and a queued row for one is obsolete. Absent, malformed,
        duplicate or overlapping state refuses the whole backlog. *)
  ; pending_completion_approvals : pending_completion_approval list
    (** Optional empty delivery set on the wire; an explicitly malformed or
        duplicate field/identity is rejected, never interpreted as empty. *)
  ; task_deletion_receipts : task_deletion_receipt list
  ; task_creation_receipts : task_creation_receipt list
  ; last_updated : string
  ; version : int
  }
[@@deriving show]

val empty_patchbay_task_inputs : Patchbay_task_input.t

val backlog_to_yojson : backlog -> Yojson.Safe.t
val public_backlog_to_yojson : backlog -> Yojson.Safe.t
(** The ordinary backlog and routing metadata with private frozen Task content omitted. *)

val backlog_of_yojson : Yojson.Safe.t -> (backlog, string) result
(** Stored rows require exactly one nonblank string id and cannot repeat
    status, actor, lifecycle clock or verification id. Two rows with the
    same id remain visible to readers and the mutation target selector. *)

type tool_schema =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  }

type claim_next_result =
  | Claim_next_claimed of
      { task_id : string
      ; title : string
      ; priority : int
      ; description : string
      ; contract : task_contract option
      ; released_rejection_verification_id : string option
          (** Captured with the contract from the selected Task under the claim lock. *)
      ; message : string
      }
  | Claim_next_no_unclaimed
  | Claim_next_error of string
