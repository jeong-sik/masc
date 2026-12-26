(** Workspace lifecycle hook registry.

    Atomic refs filled at boot by the runtime so the workspace layer
    can call back into keeper / agent
    subsystems without a static dependency. Default values are
    no-ops; the runtime overrides each ref via the wiring in
    [lib/workspace.ml]. *)

type activity_entity = { kind: string; id: string }

type operator_actor_source =
  | Other_actor
  | Browser_admin

type operator_pending_confirm_request = {
  confirm_token : string;
  trace_id : string;
  actor : string;
  actor_source : operator_actor_source;
  action_type : string;
  target_type : string;
  target_id : string option;
  payload : Yojson.Safe.t;
  delegated_tool : string;
  created_at : string;
  expires_at : string option;
}

type task_terminal_delivery =
  | Task_terminal_delivered
  | Task_terminal_delivery_degraded of { kind : string; detail : string }

type task_terminal_actor =
  | Task_terminal_agent of string
  | Task_terminal_operator of string
  | Task_terminal_system of string
(** Provenance authenticated by the transition caller, kept distinct even when
    an operator or system identity has the same spelling as a Keeper lane. *)

val activity_emit_fn : (Workspace_utils_backend_setup.config ->
            actor:activity_entity ->
            ?subject:activity_entity ->
            kind:string ->
            payload:Yojson.Safe.t -> tags:string list -> unit -> unit)
           Atomic.t
val runtime_agents_fn :
  (Workspace_utils_backend_setup.config -> Masc_domain.agent list) Atomic.t

(** Publishes one new Skill package for a Keeper through the Skill editor.
    The server installs it at boot; the default refuses with
    [Workspace_skill_publish.Not_installed]. *)
val keeper_skill_publish_fn :
  (Workspace_utils_backend_setup.config ->
   Workspace_skill_publish.request ->
   (Workspace_skill_publish.outcome, Workspace_skill_publish.error) result)
    Atomic.t

(** Replaces the body of one already-published Skill through the same editor,
    refusing a stale expected content revision before any write. The server
    installs it at boot; the default refuses with
    [Workspace_skill_update.Not_installed]. *)
val keeper_skill_update_fn :
  (Workspace_utils_backend_setup.config ->
   Workspace_skill_update.request ->
   (Workspace_skill_update.outcome, Workspace_skill_update.error) result)
    Atomic.t

(** Whether a schedule keeper_wake target has durable keeper metadata.
    [Ok true] = registered, [Ok false] = absent, [Error] = read failure.
    Default allows every target; the runtime installs the
    durable-metadata reader at boot so the tool layer keeps no static
    keeper dependency. *)
val schedule_wake_target_registered_fn :
  (Workspace_utils_backend_setup.config -> string -> (bool, string) result) Atomic.t

(** Whether the server has an account that can read the GitHub run or commit a
    schedule waits for. [Error] says why no read can succeed until runtime.toml
    changes; a reader that is only not ready this time is [Ok]. Default allows
    every watch; the server installs its reader at boot
    ([Server_github_run_reader.install]). *)
val schedule_github_reader_fn :
  (Workspace_utils_backend_setup.config -> (unit, string) result) Atomic.t
val hebbian_on_task_done_fn : (Workspace_utils_backend_setup.config ->
            assignee:string -> active_agents:string list -> unit)
           Atomic.t
val hebbian_on_task_cancelled_fn : (Workspace_utils_backend_setup.config ->
            agent_name:string -> active_agents:string list -> unit)
           Atomic.t
val observe_agent_session_bound_fn : (Workspace_utils_backend_setup.config ->
            agent_id:string -> details:Yojson.Safe.t -> unit)
           Atomic.t
(** A Task change one backlog commit made. The commit returns it as a value;
    {!Workspace_task_observation.with_backlog_lock} hands it to
    {!observe_task_fn} after the backlog lock is released, in commit order for
    each Task. *)
type task_observation =
  | Task_moved of
      { task_id : string
      ; agent_name : string
          (** The agent the move is told under. A verdict's [Done] names the
              producer; the authority that decided is [authority]. *)
      ; action : Masc_domain.task_action
      ; from_status : Masc_domain.task_status
      ; to_status : Masc_domain.task_status
      ; notes : string option
      ; reason : string option
      ; handoff : Masc_domain.task_handoff_context option
          (** The handoff this move wrote, or [None] when it wrote none. *)
      ; duration_ms : int option
          (** Milliseconds since the work in [from_status] started, on a move
              that completes or cancels the Task. *)
      ; authority : Masc_domain.completion_authority option
          (** Set only on a move a completion verdict made. *)
      }

(** Called once for each {!task_observation}, outside the backlog lock. *)
val observe_task_fn :
  (Workspace_utils_backend_setup.config -> task_observation -> unit) Atomic.t

(** What a committed verdict decided. A rejection that named flaws carries
    the progress of the row its commit appended to the Task (RFC
    a-production-template-brings-qualified-desks-and-typed-checks D5). *)
type decision_outcome =
  | Decided_approval
  | Decided_rejection
  | Decided_flaw_rejection of Masc_domain.Flaw_rejection.progress

type patchbay_task_observation =
  | Transition of task_observation
  | Creation of { task : Masc_domain.task; goal_id : string option }
  | Decision of
      { task_id : string
      ; producer : string
      ; verification_id : string
      ; authority : Masc_domain.completion_authority
      ; outcome : decision_outcome
      ; details : (string * Yojson.Safe.t) list
      }

val prepare_patchbay_task_source_fn :
  (Workspace_utils_backend_setup.config -> patchbay_task_observation ->
   (Patchbay_task_input.intent * (Patchbay_task_input.committed -> unit)) option) Atomic.t
(** Freeze the actual invocation before a Task commit. The callback observes
    its accepted row immediately after primary persistence and performs no I/O. *)

val prepare_task_publication_fn :
  (Workspace_utils_backend_setup.config -> task_observation -> (unit -> unit)) Atomic.t
(** Capture a committed observation in its originating invocation and commit order.
    The returned function is run after the backlog lock is released. *)

val prepare_task_observation :
  Workspace_utils_backend_setup.config -> task_observation -> unit -> unit

(** Called once for each Task a creation commits, after every lock the
    creation held is released: the backlog lock, and the Goal store's lock
    for a creation under a Goal. [created_by] is the creator the Task records
    and [goal_id] the Goal it was linked to. Task creation logs an exception
    an observer raises and still returns the Task; a cancellation
    propagates. *)
val observe_task_created_fn : (Workspace_utils_backend_setup.config ->
            created_by:string option ->
            task_id:string ->
            goal_id:string option -> unit)
           Atomic.t

(** Called after what the Goal readers project changes: Goal rows or audit
    events commit, a verification ledger or measurement write, or the goal
    verifier's observations. Runtime wiring drops the planning cache and
    announces the Goal projection. Observers must not yield or re-enter the
    Goal store. *)
val on_goal_projection_mutation_fn : (base_path:string -> unit) Atomic.t

(** Confirm a direct Keeper intake from the transcript when the workspace
    receipt alone cannot establish its owner. A context copy is insufficient.
    Unavailable evidence returns [Error] without attempting delivery. *)
val confirm_workspace_mention_fn :
  (base_path:string -> recipient:Keeper_id.Keeper_name.t -> request_id:string ->
   (unit, string) result) Atomic.t

val operator_pending_confirm_trace_id_fn : (string -> string) Atomic.t

val operator_pending_confirm_upsert_fn :
  (Workspace_utils_backend_setup.config ->
   operator_pending_confirm_request ->
   (unit, string) result)
    Atomic.t

val operator_pending_confirm_read_result_fn :
  (Workspace_utils_backend_setup.config ->
   (operator_pending_confirm_request list, string) result)
    Atomic.t

val operator_pending_confirm_remove_fn :
  (Workspace_utils_backend_setup.config -> string -> (unit, string) result) Atomic.t

val distributed_lock_acquire_failed_fn :
  (key:string -> Masc_domain.System_error.lock_refusal -> unit) Atomic.t
val tool_assigned_fn : (agent_id:string ->
            profile:string ->
            tool_list:string list ->
            ?config_hash:string -> ?reason:string -> unit -> string)
           Atomic.t
(** Fires once per successful [Workspace_broadcast.broadcast] commit, with the wall-clock
    duration of the broadcast body (next_seq + agent.json read +
    msg.json write + activity emit + on_broadcast_mention).  Wired at
    startup ([lib/workspace.ml]) to a Otel_metric_store histogram
    [masc_workspace_broadcast_duration_seconds] labelled by [msg_type] so
    operators can compare regular broadcasts against
    [cache_invalidated] / mention follow-ups. Authoritative write failures are
    excluded rather than merged into the success latency distribution. *)
val workspace_broadcast_observed_fn :
  (msg_type:string -> elapsed_s:float -> unit) Atomic.t

val cache_desync_cleared_fn :
  (Workspace_utils_backend_setup.config ->
   module_name:string -> task_id:string -> status:string -> unit) Atomic.t

(** Admitted [\[runtime.exact_output_lanes.verifier_exact\]] slot ids and kinds in frozen
    declaration order for the completion-authority evaluator.
    Wired to [Runtime_verifier_lane.verifier_exact_lane_slots] at startup; the unconnected
    default is an explicit [Error], so test contexts that drive a review must
    install their own slot list rather than inherit a silent runtime default. *)
val get_verifier_exact_lane_slots_fn : (unit -> ((string * Types_core.verifier_slot_kind) list, string) result) Atomic.t

(** Record a Task terminal lifecycle observation. Approval is not external
    acceptance and does not move a Goal or replace human Goal confirmation. *)
val record_task_metric_fn :
  (Workspace_utils_backend_setup.config ->
   agent_id:string ->
   task_id:string ->
   started_at:float ->
   completed_at:float option ->
   terminal:Task_outcome_measurement.terminal ->
   error_message:string option ->
   collaborators:string list ->
   handoff_from:string option ->
   handoff_to:string option ->
   unit) Atomic.t

val push_task_event_fn :
  (event_type:string -> details:(string * Yojson.Safe.t) list -> unit) Atomic.t

val task_terminal_committed_fn :
  (Workspace_utils_backend_setup.config ->
   actor:task_terminal_actor ->
   task:Masc_domain.task ->
   task_terminal_delivery) Atomic.t
(** Immutable Task and typed actor captured by its committing transaction.
    Ordinary transitions invoke this after releasing the canonical backlog
    acquisition, including a returned post-write projection error. Consumers
    must use this snapshot rather than re-read a deleted or reassigned Task. *)

(** Persists the immutable verification request used by the system LLM
    completion-authority lane. [task] is the current transitioned snapshot,
    including its submission handoff; the same value is committed and passed
    to [verification_notify_submit_fn]. It runs under the backlog lock, and
    the evidence it stores was read before. *)
type verification_request_writer = task:Masc_domain.task -> (unit, string) result

(** Reads what [claim] submits, for the request [verification_id] of
    [assignee]. A producer's files can take minutes to read, so the backlog
    lock is not held. The writer it answers with is called once the Task is
    decided under that lock, and not at all when the submission is refused
    there. The default returns an explicit not-installed error until the
    runtime fills it at boot. *)
val verification_prepare_request_fn :
  (Workspace_utils_backend_setup.config ->
   task_id:string ->
   assignee:string ->
   verification_id:string ->
   claim:Masc_domain.verification_claim ->
   (verification_request_writer, string) result) Atomic.t

(** Deletes a verification request that no Task will point at, with the
    evidence stored for it: its submission was refused or was not committed, or
    a newer submission replaced it. A request that was never written is not an
    error. The default returns an explicit not-installed error until the
    runtime fills it at boot. *)
val verification_delete_request_fn :
  (Workspace_utils_backend_setup.config ->
   verification_id:string ->
   (unit, string) result) Atomic.t

(** Publishes the submitted-verification notification after persistence.
    [task] is the same immutable value used for preparation and the commit.
    A missing runtime adapter is logged explicitly by the default. *)
val verification_notify_submit_fn :
  (Workspace_utils_backend_setup.config ->
   task:Masc_domain.task ->
   assignee:string ->
   verification_id:string ->
   claim:Masc_domain.verification_claim ->
   unit) Atomic.t

(** Tell the system LLM completion-authority lane that a submission may have
    been saved. It is called once the save has begun, however the steps after it
    end, so the lane reviews only what it finds awaiting in the backlog. A save
    that answers an error calls nothing. [task] is the same immutable submission
    snapshot used for preparation, commit and producer notification. The backlog
    lock is held and the caller may already be cancelled, so the callback must
    not wait for anything. It must not be a Keeper wake-up or a Keeper task
    action either; it only schedules the typed out-of-band authority review. *)
val verification_submitted_fn :
  (Workspace_utils_backend_setup.config ->
   task:Masc_domain.task ->
   assignee:string ->
   verification_id:string ->
   unit) Atomic.t

(** Tell the goal verifier lane that a review may be waiting for it: a request
    committed its [Proof_pending] row, or a repeated request ended after it may
    have kept the next attempt. The lane reviews only what it finds pending. The
    goal-side analogue of {!verification_submitted_fn}: the callback only
    schedules the out-of-band review; it is never a Keeper wake-up. The caller
    may already be cancelled, so the callback must not wait for anything. *)
val goal_verification_pending_fn :
  (Workspace_utils_backend_setup.config -> goal_id:string -> unit) Atomic.t

(** Schedule the separate creation-time success-criterion reviewer after its
    request is durable. This grants neither proof nor human-confirmation authority. *)
val goal_criterion_review_pending_fn :
  (Workspace_utils_backend_setup.config -> goal_id:string -> unit) Atomic.t

(** Tell the goal verifier lane that a Drop, a Reopen or a criterion edit moved
    a Goal, so a review still running for it is cancelled and its claim
    released. A verdict such a review would deliver is refused anyway, because
    the Goal no longer takes it. With no lane installed there is no review to
    cancel, and the default does nothing. *)
val goal_verification_abandoned_fn :
  (Workspace_utils_backend_setup.config -> goal_id:string -> unit) Atomic.t

(** Publishes the completion-verdict notification after the task status
    commit. A missing runtime adapter is logged explicitly by the default.
    [producer] is the evidence author whose verdict this is — the identity a
    runtime adapter needs to route the approval wake to its queue. *)
val verification_notify_verdict_fn :
  (Workspace_utils_backend_setup.config ->
   task_id:string ->
   producer:string ->
   authority:Masc_domain.completion_authority ->
   verification_id:string ->
   decision:[ `Approve of string | `Reject of string ] ->
   unit) Atomic.t

(** Acceleration hint for either verdict. It is called as the call that began to
    save the verdict ends, so the delivery takes only what it finds pending in
    the backlog. The caller may already be cancelled, so the callback must not
    wait for anything. The runtime owns retries; an absent callback never loses
    the obligation. *)
val rejection_delivery_requested_fn :
  (Workspace_utils_backend_setup.config -> unit) Atomic.t
