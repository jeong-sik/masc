(** Non-hierarchical HITL queue types and JSON serialization. *)

(** Model judgment attached to an exact Gate request. The queue itself never
    interprets it; Auto Judge may durably resolve [Approve]/[Deny], while
    [Require_human] remains pending for an explicit human resolution. *)
type advisory_judgment =
  | Approve
  | Deny
  | Require_human

type hitl_context_summary =
  { summary_version : int
  ; generated_at : float
  ; model_run_id : string
  ; context_summary : string
  ; key_questions : string list
  ; judgment : advisory_judgment
  ; rationale : string
  }

val current_hitl_context_summary_version : int

type summary_status =
  | Summary_not_requested
  | Summary_pending
  | Summary_available of hitl_context_summary
  | Summary_failed of { reason : string }

type exact_attempt_quarantine_cause =
  | Exact_flow_execution_failed
  | Exact_cancellation
  | Exact_attempt_replay
  | Exact_domain_invalid_output
  | Exact_terminal_persistence_failure

type exact_attempt_status =
  | Exact_dispatch_uncertain
  | Exact_released_before_dispatch
  (** The call this identity names is over and none is in flight: the slot
      failed, whether its provider was asked or not, and the judge goes on
      with the slots that remain. *)
  | Exact_released_recovery_required
  (** Install-only nonterminal latch. Only explicit operator recovery may
      return this identity to [Exact_unbound]. *)
  | Exact_quarantined of exact_attempt_quarantine_cause
  | Exact_restart_quarantined
  (** Install-only terminal projection for dispatch-uncertain work. *)
  | Exact_completed

type exact_attempt_binding = private
  { approval_id : string
  ; input_hash : string
  ; sequence : int
  ; slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  ; status : exact_attempt_status
  }

val make_exact_attempt_binding :
  approval_id:string ->
  input_hash:string ->
  sequence:int ->
  slot_id:string ->
  call_id:string ->
  plan_fingerprint:string ->
  request_body_sha256:string ->
  unit ->
  exact_attempt_binding

val exact_attempt_binding_with_status :
  exact_attempt_binding -> exact_attempt_status -> exact_attempt_binding

type exact_attempt_state =
  | Exact_unbound
  | Exact_bound of exact_attempt_binding

type summary_attempt_pre_worker_unavailable_code =
  | Summary_pre_worker_auto_judge_unavailable
  | Summary_pre_worker_mode_state_invalid
  | Summary_pre_worker_start_reserved

type summary_attempt_pre_worker_unavailable =
  { reason_code : summary_attempt_pre_worker_unavailable_code
  ; operator_detail : string
  }

type summary_attempt_disposition =
  | Summary_attempt_ready
  | Summary_attempt_in_flight
  | Summary_attempt_identity_unbound
  | Summary_attempt_persistence_uncertain
  | Summary_attempt_pre_worker_unavailable of
      summary_attempt_pre_worker_unavailable
  | Summary_attempt_settled

(** Closed HITL queue progression phase projected from the disposition, the
    exact attempt and the summary. Emitted as a typed single string on wire/SSE
    so clients do not guess it. *)
type approval_queue_phase =
  | Phase_queued
  | Phase_judging
  | Phase_human_required
  | Phase_blocked

val approval_queue_phase_to_string : approval_queue_phase -> string
val approval_queue_phase_to_yojson : approval_queue_phase -> Yojson.Safe.t

val phase_of_summary_attempt :
  disposition:summary_attempt_disposition ->
  exact_attempt:exact_attempt_state ->
  summary_status:summary_status ->
  approval_queue_phase
(** An attempt in flight whose bound identity is released has no call in
    flight. It reads as [Phase_blocked], as an attempt that has only reserved
    its start does, until the next slot is bound. *)

(** How the attempt to run a request boxed ended: the exit status
    the shim reported for a box it could not build. It is never the
    requested program's own status, because that program never started. *)
type observed_status =
  | Observed_exit of int
  | Observed_signal of int
  | Observed_stopped of int

(** Why the box could not be built, as the shim's typed acknowledgement
    names it (lib/exec_shim). In every case the requested program was never
    started, boxed or unboxed: the shim does not fall back to running
    without the box.
    - [Socket_rule_not_applied]: the child could not install its seccomp
      socket filter.
    - [Write_rule_not_applied]: the child could not install its Landlock
      write ruleset.
    - [Setup_failed]: the child failed before the box applied for a reason
      it did not attribute to either rule (for example its working
      directory or [no_new_privs]).
    - [Unattributed]: the shim refused before starting a child (a host that
      cannot build the box, a jail or configuration refusal), or a shim that
      does not name its refusal. *)
type observed_refusal_kind =
  | Socket_rule_not_applied
  | Write_rule_not_applied
  | Setup_failed
  | Unattributed

val observed_refusal_kinds : observed_refusal_kind list
(** Every kind once, in a fixed order. The list is walked through an
    exhaustive successor match, so a new constructor needs a successor arm
    before it compiles. The match alone does not keep it in the list: an arm
    that ends the walk early drops the kinds after it, and a back-edge loops.
    The contract tests pin the list against every constructor. *)

val observed_refusal_kind_to_string : observed_refusal_kind -> string

val observed_refusal_kind_of_string : string -> observed_refusal_kind option
(** [None] for any tag {!observed_refusal_kind_to_string} does not produce. *)

(** What the judge is shown of a refused observe run: why the box could not
    be built, the status, and the tail of what the shim wrote to stderr
    while giving up. [observed_stderr_omitted_bytes] is how many leading
    bytes the bound cut, so a reader can tell a short stderr from a clipped
    one. *)
type observed_refusal =
  { observed_refusal_kind : observed_refusal_kind
  ; observed_status : observed_status
  ; observed_stderr : string
  ; observed_stderr_omitted_bytes : int
  }

val observed_refusal :
  max_stderr_bytes:int ->
  refusal_kind:observed_refusal_kind ->
  status:observed_status ->
  stderr:string ->
  observed_refusal
(** The refusal with [stderr] bounded to its last [max_stderr_bytes], cut at a
    UTF-8 character boundary. The tail rather than the head: the reason the
    box could not be built is the last thing the shim reports. *)

val observed_refusal_to_yojson : observed_refusal -> Yojson.Safe.t
val observed_refusal_of_yojson : Yojson.Safe.t -> (observed_refusal, string) result
(** Closed decoder: [refusal_kind] must be one of
    {!observed_refusal_kind_to_string}'s tags, [status.kind] must be [exit],
    [signal] or [stopped], and every field is required. *)

(** Why the Patchbay's tool cable left a call to a person (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)
type cable_handover =
  | Patches_unread
      (** A patch file that may hold the Keeper's cable could not be read, so
          it is not known who judges the call. *)
  | Judge_asks of
      { patch_id : string
      ; judge_id : string
      ; note : string  (** What the judge wrote to the person. *)
      }

val cable_handover_to_yojson : cable_handover -> Yojson.Safe.t
val cable_handover_of_yojson : Yojson.Safe.t -> (cable_handover, string) result
(** {!cable_handover_to_yojson} read back. An unknown kind or field is an
    error. *)

(** A pending request never owns or suspends a Keeper lane. [sequence] is the
    durable queue-issued order identity; [requested_at] is observation only.
    [observation] is present when the Gate ran the request boxed before
    deferring it and carries why the box could not be built.
    [cable_handover] is present when the tool cable left the call to a person.
    The Auto Judge never answers such a row, whatever the Gate mode is. *)
type pending_approval =
  { id : string
  ; keeper_name : string
  ; tool_name : string
  ; input_hash : string
  ; input : Yojson.Safe.t
  ; sequence : int
  ; requested_at : float
  ; turn_id : int option
  ; origin : Keeper_approval_origin.t
  ; request_context : Yojson.Safe.t option
  ; observation : observed_refusal option
  ; cable_handover : cable_handover option
  ; task_id : string option
  ; goal_id : string option
  ; continuation_channel : Keeper_continuation_channel.t
  ; audit_base_path : string
  ; summary_status : summary_status
  ; exact_attempt : exact_attempt_state
  ; summary_attempt_disposition : summary_attempt_disposition
  }

(** Exact queue resolution. This is an outcome value, not a risk class,
    authorization hierarchy, or provider/tool policy. *)
module Decision : sig
  type t =
    | Approve
    | Reject of string
end

type decision = Decision.t

type decision_source = Keeper_approval_lifecycle.decision_source =
  | Always_allowed
  | Auto_judge
  | Human_operator

(** Which standing authority produced an [Always_allowed] decision.
    [decision_source] answers who decided; this answers under what. The four
    are not interchangeable: [Exact_always_rule] and [One_shot_resolution] are
    an operator acting on one request, while [Keeper_always_allow] and
    [Workspace_always_allow] are blanket permissions that were granted once and
    then applied to everything afterwards. Recording only [Always_allowed]
    leaves an audit reader unable to tell those apart. *)
type authorization_source =
  | One_shot_resolution
  | Exact_always_rule
  | Keeper_always_allow
  | Workspace_always_allow
  | Readonly_sandbox
  | Local_output
      (** The operation's effect lands only on the operator's own outputs:
          a speak plays on the operator's speakers and is appended to the
          keeper's own chat. [Auto_judge] allowed it without a judge. *)
  | Observed_in_box
      (** The request ran once inside the executor's box and exited 0;
          the kernel, not a table, said it had no effect. *)
  | Judged_by_cable
      (** The judge that a patch's tool cable names read the call and let it
          run. *)

(** An immutable exact Always Allowed rule. Its identity is the workspace-local
    Keeper, opaque operation identity, and complete normalized effect input;
    only JSON object-field order is canonicalized. Match observations belong in
    the append-only Gate audit log, so reading a rule never rewrites it.
    [expires_at] is an optional absolute Unix expiry: at and after that time
    the rule no longer authorizes. Expiry never deletes the rule; an operator
    removes it through the existing delete path. *)
type approval_rule =
  { id : string
  ; keeper_name : string
  ; tool_name : string
  ; request_fingerprint : string
  ; created_at : float
  ; created_by : string option
  ; source_approval_id : string option
  ; expires_at : float option
  }

type rule_match = { rule_id : string }

(** Exact rule lookup outcome. [Rule_match_expired] keeps the expired rule
    identity observable instead of collapsing it into an absent match. *)
type rule_lookup =
  | Rule_match_active of rule_match
  | Rule_match_expired of rule_match
  | Rule_match_absent

type rule_store_error =
  { path : string
  ; reason : string
  }

val advisory_judgment_to_string : advisory_judgment -> string
val advisory_judgment_values : string list
val advisory_judgment_of_string : string -> advisory_judgment option
val approval_decision_to_string : decision -> string
val decision_source_to_string : decision_source -> string
val decision_source_of_string : string -> decision_source option
val authorization_source_to_string : authorization_source -> string
val rule_match_to_yojson : rule_match -> Yojson.Safe.t

val rule_expired : now:float -> approval_rule -> bool
(** [rule_expired ~now rule] is [true] when [rule.expires_at] is set and lies
    at or before [now]. Pure and deterministic; [now] is injected. *)

val rule_store_error_to_string : rule_store_error -> string
val approval_rule_to_yojson : approval_rule -> Yojson.Safe.t
val hitl_context_summary_to_yojson : hitl_context_summary -> Yojson.Safe.t
val summary_status_to_yojson : summary_status -> Yojson.Safe.t
val exact_attempt_status_to_string : exact_attempt_status -> string
val exact_attempt_quarantine_cause_to_string :
  exact_attempt_quarantine_cause -> string
val is_lowercase_sha256 : string -> bool
val exact_attempt_state_to_yojson : exact_attempt_state -> Yojson.Safe.t
val summary_attempt_pre_worker_unavailable_code_to_string :
  summary_attempt_pre_worker_unavailable_code -> string
val summary_attempt_disposition_to_yojson :
  summary_attempt_disposition -> Yojson.Safe.t

val hitl_context_summary_of_yojson_with_error :
  Yojson.Safe.t -> (hitl_context_summary, string) Stdlib.result

val summary_status_of_yojson_with_error :
  Yojson.Safe.t -> (summary_status, string) Stdlib.result

val exact_attempt_state_of_yojson_with_error :
  Yojson.Safe.t -> (exact_attempt_state, string) Stdlib.result

val summary_attempt_disposition_of_yojson_with_error :
  Yojson.Safe.t -> (summary_attempt_disposition, string) Stdlib.result

val approval_rule_of_yojson_with_error :
  Yojson.Safe.t -> (approval_rule, string) Stdlib.result
(** Parse an approval rule, returning the first validation failure reason. *)

