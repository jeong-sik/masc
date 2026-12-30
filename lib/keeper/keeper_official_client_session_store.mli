(** Durable current-owner state between one Keeper and one official subscription
    client session.

    This is not an AGENT_CORE checkpoint. The external client owns its transcript;
    MASC owns the exact claim, observation, recovery, and settlement phase needed
    to avoid silently duplicating an externally admitted turn. *)

type client_kind = Keeper_semantic_execution.official_client_kind =
  | Codex
  | Claude_code
  | Antigravity
  | Acp

type settlement =
  { session_id : string
  ; turn_id : string
  }

(** Why a turn refused for its size was not sent again with less.
    [Bootstrap_floor_exceeded]: the provider refused even the least input a
    start can send. [Effect_fenced]: the client had already answered or run a
    tool, so nothing says the least input would have been refused. *)
type input_rejection_reason =
  | Bootstrap_floor_exceeded
  | Effect_fenced

type vendor_session_activity = Keeper_internal_error.vendor_session_activity =
  | No_activity_observed
  | Activity_observed

(** The record goes back to the settlement the claim found, and the same turn
    can succeed later. {!release_transient} writes that. A turn the owner
    stopped may have sent its input, which the client's session then holds:
    when that session has no earlier settlement and the model had answered in
    it, {!release_answered_start} keeps the session instead. *)
type transient_failure =
  | Pre_dispatch_failed
      (** Local preparation or the client's startup failed before the session
          was asked for or the turn's input was sent. *)
  | Spawn_resources_busy
      (** The child could not start for a shortage that passes (descriptors,
          memory, process slots, a full spawn gate). *)
  | Owner_stopped_turn
      (** The owner stopped the turn itself and knows why, so there is nothing
          to find out about what the turn left behind (#28012). *)

(** Nothing says what the session holds now, or the same request fails again.
    {!require_recovery} records it, and the next claim opens a fresh session. *)
type recovery_failure =
  | Spawn_refused_same_input
      (** The child could not start and the same request fails again until
          someone changes it (#28072). *)
  | Spawn_failed_cause_unknown
      (** The forked child could not finish its setup (fchdir, dup2, execve)
          and reported the errno only as text, so whether the same request
          fails again is not known. A release would repeat the turn as if a
          retry were known to be safe: on 2026-08-10 one E2BIG execve ran 237
          times (#28072). The record keeps the child's text as its detail. *)
  | Transport_interrupted
  | Protocol_failed
  | Provider_rejected
  | Input_rejected of input_rejection_reason
  | Host_hook_failed
  | State_persistence_failed
  | Process_restarted
  | Vendor_session_full of vendor_session_activity
      (** A Gate continuation resumed its original session and the vendor
          refused it as full; the argument says whether a response or tool
          effect was observed first. Only that
          session may carry the continuation, so the continuation is over:
          {!validate_continuation} refuses it, and the next claim opens a
          fresh session, as after every other failure here. *)

type failure =
  | Transient of transient_failure
  | Recovery of recovery_failure

val failure_of_spawn_refusal : Process_eio.spawn_refusal -> failure

(** The words the records store. *)

val transient_failure_to_string : transient_failure -> string
val recovery_failure_to_string : recovery_failure -> string

type recovery_required =
  { recovery_id : string
  ; previous_settlement : settlement option
  ; observed_session_id : string option
  ; observed_turn_id : string option
  ; owner_epoch : string
  ; failure : recovery_failure
  ; detail : string
  ; required_at : float
  }

type phase =
  | Ready
  | Start of
      { owner_epoch : string
      ; previous_settlement : settlement option
      }
  | Active of
      { owner_epoch : string
      ; session_id : string
      ; previous_settlement : settlement option
      }
  | Turn_inflight of
      { owner_epoch : string
      ; session_id : string
      ; turn_id : string option
      ; previous_settlement : settlement option
      }
  | Recovery_required of recovery_required
  | Settled of settlement

type recovery_resolution = Restart_fresh

type recovery_resolution_record =
  { recovery_id : string
  ; failure : recovery_failure
  ; resolution : recovery_resolution
  ; resolved_by : string
  ; resolved_at : float
  }

type transient_release_record =
  { failure : transient_failure
  ; owner_epoch : string
  ; released_at : float
  }

(** Delivery provenance for canonical context. Prepared_start_context is the
    history a new vendor session was seeded with. Canonical_source_guard binds
    the pre-projection source used by a client without replacement support; it
    does not claim all source bytes were delivered. Held_by_vendor_session records a resume that sent none of
    the canonical snapshot: the vendor session holds the conversation and the
    system prompt it recorded at its first launch, and MASC sent in front of
    the user prompt only the composed per-turn context the session did not
    already hold ({!Keeper_official_client_host.resume_prompt}). Only
    [Canonical_source_guard] carries a canonical snapshot digest: the other
    deliveries record a message count and held-context receipts, without
    encoding or hashing the whole canonical history. No receipt asserts that
    the model understood its contents. *)
type context_delivery =
  | Prepared_start_context
  | Canonical_source_guard of { snapshot_sha256 : string }
  | Held_by_vendor_session

(** One piece of per-turn context a resume carries in front of its prompt,
    named by what composed it: one typed block of the context carrier, one
    World State section of its [Dynamic_context] block when the renderer's
    partition of that block is known, one row of such a section, one fact of
    the memory block when its division is known, the whole
    carrier when its blocks are not known, the Librarian working state, the
    historical task reference, or the standing Keeper System prompt sent to
    Codex as Developer context. *)
type carried_context =
  | Context_block of Prompt_block_id.t
      (** Codex also uses [Keeper_instructions], absent from carriers, for
          the exact issued base plus native posture delivery basis. Other
          blocks retain their exact source digests. *)
  | Context_section of Keeper_context_layers.source
      (** A whole section, or for a section with rows
          ({!Keeper_context_layers.Head_and_rows}) its head and tail. *)
  | Context_section_row of { section : Keeper_context_layers.source; row_sha256 : string }
      (** One row of a section with rows. A row has no other name that stays
          fixed while its section's window moves, so its digest names it and
          equals the held digest. A frontier lists a section's rows in the
          order they were sent, and a resume reads that order. *)
  | Context_memory_row of { memory_id : string }
      (** One fact the session's latest [Memory_os_recall] block lists, held
          under the digest of its row. *)
  | Context_carrier
  | Librarian_working_state
  | Tool_result_receipts
  | Historical_task_reference
  | Codex_system_prompt
      (** Exact Keeper System prompt plus the resolved native posture note.
          Start includes it in [developerInstructions]; Resume injects a
          changed or unacknowledged value before starting the next turn. *)

(** A carried context the vendor session holds, and the sha256 of the exact
    text it was sent. *)
type held_context =
  { context : carried_context
  ; sha256 : string
  }

(** In the persisted [masc.keeper.official-client-session.v2] object, every
    frontier has [message_count], [delivery], [acknowledged_turn] and
    [held_context]. Only [canonical_source_guard] also has [snapshot_sha256].
    Fields are exact: a non-guard frontier containing that digest is refused,
    as is a guard without it. *)
type context_frontier =
  { message_count : int
  ; delivery : context_delivery
  ; acknowledged_turn : settlement option
    (** None during claim/inflight. Only exact vendor settlement records Some. *)
  ; held_context : held_context list
    (** What of the carried context the vendor session holds once this turn
        is acknowledged: a start holds every context it composed, a resume
        adds what it sent to what the resumed session already held. It is
        read only through {!held_context_for_resume}, so an unacknowledged
        frontier is never taken as held. Empty when nothing is known to be
        held. *)
  }

type t =
  { client_kind : client_kind
  ; runtime_id : string
  ; phase : phase
  ; turn_count : int
  ; tool_surface_sha256 : Agent_core_sha256.t
  ; context_frontier : context_frontier option
  ; last_recovery_resolution : recovery_resolution_record option
    (** The last recovery that a fresh start or a claim resolved. A claim on a
        [Settled] binding or for another client kind or runtime id drops it, so
        on a binding that is not [Settled] it names a recovery no settled turn
        followed. *)
  ; last_transient_release : transient_release_record option
  ; updated_at : float
  }

val counter_checkpoint : t -> Agent_core_sha256.t option
(** Identifies the exact settled client turn and release history. A
    transient release can restore an older turn id after sending input.
    Comparing two checkpoints requires no timestamp ordering. *)

type context_admission_error = Context_frontier_missing | Canonical_context_changed

type claim_plan =
  { previous_settlement : settlement option
  ; turn_count : int
  ; required_tool_surface_sha256 : Agent_core_sha256.t option
  }

type claim_error =
  | Invalid_runtime_id
  | Turn_count_exhausted
  | Start_incomplete
  | Active_unsettled
  | Turn_already_inflight

val process_epoch : unit -> string
(** One UUID for the current MASC process. A durable incomplete claim owned by
    another epoch is a restart ambiguity, not an active same-process turn. *)

val path : base_path:string -> keeper_name:string -> (string, string) result

val tool_surface_sha256 :
  ?account_home:string -> ?account_revision:string -> ?native_cwd:string -> native_posture:Runtime_native_tools.posture -> Agent_core.Tool.t list ->
  Agent_core_sha256.t
(** Stable digest of what a client's conversation is bound to: the tools given
    here, the keeper's native-tool posture, and the official-client
    context-message schema. A client whose conversation may keep the tool list
    of its first request gives the tools it offers: Codex does keep it, and the
    ACP hosts are not known to read a changed one. Claude Code reads the list
    again at each start and gives none. Tool order, parameter order, and JSON
    object field order do not affect the digest; tool semantics, posture, and
    history framing do, and a change there starts a fresh provider
    conversation. A selected account home also enters the digest, so changing
    it never resumes another home's vendor session. An opaque account import
    revision also prevents reuse after the selected account signs in again; no
    credential digest is persisted. A client that keeps its sessions under the
    folder it ran in, or goes on in that folder, passes it as [native_cwd], so
    a session from another folder is not resumed. *)

type read_failure = { path : string; detail : string }

type read_error =
  | Invalid_path of string
  | Unreadable of read_failure
  | Invalid_json of read_failure
  | Not_current of read_failure

val read_error_to_string : read_error -> string
(** Diagnostic rendering only; recovery decisions match the constructors. *)

val load : base_path:string -> keeper_name:string -> (t option, read_error) result
(** Only filesystem absence is [Ok None]; lookup and read failures are
    [Unreadable]. Malformed, retired, or ambiguous state is an
    error and never degrades to a new session. *)

val load_for_runtime :
  base_path:string ->
  keeper_name:string ->
  client_kind:client_kind ->
  runtime_id:string ->
  (t option, read_error) result
(** Load the durable session state relevant to [(client_kind, runtime_id)].
    Returns the primary binding if it belongs to this runtime or holds an
    incomplete claim ([Start], [Active], [Turn_inflight]) that must be
    reconciled or rejected first; otherwise reads the per-runtime retained
    binding preserved across switches to other official-client runtimes or
    [Agent_core]. Pure read-only. *)

val retained_bindings : base_path:string -> keeper_name:string -> (t list, read_error) result
(** All retained per-runtime bindings currently preserved for [keeper_name],
    sorted deterministically by client kind and runtime identity. Reads only.
    A file found but unavailable at open makes the whole read fail. *)

type stored_binding =
  { keeper_name : string
  ; path : string
  ; decoded : (t, read_error) result
  }

val stored_bindings : base_path:string -> (stored_binding list, string) result
(** Every binding file under the keepers directory — both the primary
    [session.json] {!path} writes to and every retained [runtimes/*.json] copy —
    decoded with {!load}'s decoder, in keeper-name order (primary first, then
    sorted retained copies whose filenames match their decoded identity). Each
    entry is read the way a claim reads it, a linked keeper directory included;
    a keeper without a file is left out, and so is an entry whose name {!path}
    refuses, because this store never writes there. [Ok []] when the keepers
    directory does not exist; [Error] when it, a session directory, or a
    [runtimes] directory cannot be inspected or listed. Reads only. The deploy
    preflight and boot reconcile both read the store through this. *)

type move_error =
  | Move_read_failed of read_error
  | Binding_readable of string
  | Binding_missing of string
  | Lock_failed of File_lock_eio.durable_lock_error
  | Rename_failed of string

val move_error_to_string : move_error -> string

val move_aside :
  base_path:string ->
  keeper_name:string ->
  binding_path:string ->
  rejected_path:string ->
  (unit, move_error) result
(** Rename one rejected binding file ([binding_path] — either the keeper's
    primary [session.json] or a [.json] entry directly inside its [runtimes]
    directory) to [rejected_path] while holding the store lock every claim and
    transition takes. Any other [binding_path] returns
    [Error (Move_read_failed (Invalid_path _))]. The addressed file is read
    again under the lock (with retained filenames verified against their decoded
    identity); one that decodes now, or is gone, is left alone and the result
    is [Error]. An I/O or path failure from this fresh read is
    [Move_read_failed] and never authorizes a rename. Only [Invalid_json] or
    [Not_current] content rejection permits moving the file. A rename that
    completed stays [Ok] even when releasing the lock fails; that failure is
    logged. *)

val clear_then :
  base_path:string -> keeper_name:string -> (unit -> 'a) -> ('a, string) result
(** [clear_then ... after_clear] durably removes the current binding, then runs
    [after_clear] before releasing the same claim lock. New claims therefore
    cannot observe an absent binding until the caller's paired durable mutation
    has finished. [after_clear] must not take this claim lock again, and every
    other lock it takes is ordered under this one. Missing state still runs
    [after_clear] without creating the optional session-store directory or its
    sibling lock. A completed callback result survives a lock-release failure;
    that release failure is logged separately. A binding that cannot decode is
    not resumable, so clear warns and removes it under the lock instead of
    wedging the Keeper permanently. *)

module For_testing : sig
  val clear_then_with_release_failure :
    release_failure:File_lock_eio.durable_lock_error ->
    base_path:string ->
    keeper_name:string ->
    (unit -> 'a) ->
    ('a, string) result
end

val claim_error_to_string : claim_error -> string
val core_error_of_claim_error : claim_error -> Agent_core.Error.t
(** The configuration error a turn fails with when its claim is refused. *)

type superseded_input_rejection =
  | Not_superseding_input_rejection
  | Superseding_effect_fenced
  | Superseding_bootstrap_floor_exceeded
(** Whether a fresh {!plan_claim} on [(client_kind, runtime_id)] is
    auto-superseding a prior same-identity [Input_rejected] recovery on the
    next turn. [Superseding_effect_fenced] starts a fresh vendor session after
    the prior turn's effect fence prevented same-turn retry;
    [Superseding_bootstrap_floor_exceeded] rolls over into a minimal
    anchor-only fresh start instead of permanently bricking the binding. *)

val superseded_input_rejection :
  expected:t option ->
  client_kind:client_kind ->
  runtime_id:string ->
  superseded_input_rejection

type superseded_size_refusal =
  | Supersedes_no_size_refusal
  | Supersedes_size_refusal
(** Whether the vendor refused a turn of [(client_kind, runtime_id)] for its
    size, an [Input_rejected] recovery of either reason or
    [Vendor_session_full], and no turn has settled since. The refusal is read
    from a [Recovery_required] phase, or from [last_recovery_resolution] once a
    later claim took its place: that claim may itself be stopped, or end with
    the process, before it settles, and what the refused turn was sent is still
    unread then. A [Settled] binding, an open claim, and a record of another
    client kind or runtime id are [Supersedes_no_size_refusal]. *)

val superseded_size_refusal :
  expected:t option ->
  client_kind:client_kind ->
  runtime_id:string ->
  superseded_size_refusal

val plan_claim :
  expected:t option ->
  client_kind:client_kind ->
  runtime_id:string ->
  (claim_plan, claim_error) result
(** Pure claim planning shared by every official-client adapter. The plan is
    the SSOT for fresh versus resumed execution, the next turn ordinal, and
    whether the prepared tool surface must match a settled session. After any
    recovery the plan is a fresh session. *)

val reconcile_tool_surface : claim_plan -> tool_surface_sha256:Agent_core_sha256.t -> claim_plan
(** Fold a moved tool surface into the plan. A settled session whose stored
    digest differs from the prepared one is not resumable. Rather than
    refusing the turn, the plan becomes
    the fresh-session plan [plan_claim] already produces for a changed
    [client_kind] or [runtime_id]: what the prior session settled against no
    longer describes this execution. Every adapter must apply this before
    [claim], and [claim] applies it again so a caller cannot skip it. *)

val resume_place : rule:Keeper_receipt_wait_state_laws.Place.rule ->
  checkpoint:Keeper_semantic_execution.official_client_checkpoint ->
  expected:t option -> client_kind:client_kind -> runtime_id:string ->
  tool_surface_sha256:Agent_core_sha256.t ->
  (string, string) result
(** The turn at which a request that stopped at [checkpoint] goes on in the
    stored session [expected], as {!load_reconciled_for_runtime} reads it:
    {!load_for_runtime} can give a claim that a stopped process left open on
    another client. The error says what happened to the request's conversation,
    in words for the person who sent the request. What to do then depends on
    what the request waited for, so the caller adds it. *)

val validate_continuation : checkpoint:Keeper_semantic_execution.official_client_checkpoint ->
  expected:t option -> client_kind:client_kind -> runtime_id:string ->
  tool_surface_sha256:Agent_core_sha256.t ->
  (unit, string) result
(** Before model dispatch, bind a resume to the turn of [checkpoint] in its own
    native session: {!resume_place} under [At_its_own_turn]. *)

val validate_completed_continuation :
  checkpoint:Keeper_semantic_execution.official_client_checkpoint ->
  expected:t option -> (unit, string) result
(** After transmitted input settles, require a different turn in the captured
    session with the same runtime and tool surface. Admission still requires
    the original turn through [validate_continuation]. *)

val validate_unchanged_context : expected:t option -> snapshot_sha256:string ->
  (unit, context_admission_error) result
(** Compare only a [Canonical_source_guard] acknowledged by the exact settled
    turn. Other delivery provenance cannot prove unchanged canonical source. *)
val gate_context_refusal :
  context_admission_error -> Keeper_official_client_session_refusal.t
(** The refusal a Gate continuation ends with when
    {!validate_unchanged_context} refuses its session (#38402). *)

val held_context_for_resume : claim_plan -> expected:t option -> held_context list
(** The carried context the session a claim plan resumes already holds: the
    [held_context] of a frontier acknowledged by exactly that settlement.
    Anything else -- a fresh plan, a frontier the settlement did not
    acknowledge, or no frontier -- is [[]], so a resume that cannot show what
    the session holds re-sends every carried context. *)

val reconcile_context : claim_plan -> expected:t option -> snapshot_sha256:string -> claim_plan
(** Fold an unproven canonical source into the plan, as
    {!reconcile_tool_surface} does for a moved tool surface. A settled session
    resumes only when its acknowledged frontier matches the prepared canonical
    history and system prompt. When it differs, or no frontier was
    acknowledged so nothing shows what the session settled against, the plan
    becomes the fresh-session plan instead of refusing every later turn; what
    lived only in the superseded vendor conversation is not carried over.
    [claim_with_context_frontier] applies this again for
    [Canonical_source_guard]. A Gate continuation, bound to its original
    session, does not use this: it refuses with {!validate_unchanged_context}. *)

(** The vendor sessions one transition left unnamed.
    [Same_client] ids belong to the client and runtime that wrote [after], so
    that runtime can delete them. [Other_client] names the client and runtime
    the ids belong to; the runtime writing [after] cannot reach them. *)
type forgotten =
  | Same_client of string list
  | Other_client of
      { client_kind : client_kind
      ; runtime_id : string
      ; session_ids : string list
      }

val forgotten_sessions : before:t option -> after:t -> forgotten
(** The session ids [before]'s phase names and [after]'s phase does not, in
    [before]'s order without repeats. No [before] names none. A fresh claim
    forgets the settled or recovered session; a transient release to [Ready]
    forgets the session its fresh turn opened; a resume or a settlement of the
    same session forgets none. Nothing reads a forgotten id again. *)

val named_sessions :
  base_path:string ->
  keeper_name:string ->
  client_kind:client_kind ->
  (string list, read_error) result
(** Every session id that a stored binding of [client_kind], the primary or a
    retained one, names in whatever phase it is, sorted and without repeats.
    The Keeper resumes no other session of that client. [Error] when a binding
    cannot be read, since the ones it names are then unknown. *)

val claim_with_context_frontier :
  context_frontier:context_frontier option ->
  base_path:string ->
  keeper_name:string ->
  expected:t option ->
  client_kind:client_kind ->
  owner_epoch:string ->
  runtime_id:string ->
  tool_surface_sha256:Agent_core_sha256.t ->
  updated_at:float ->
  (t, string) result

val claim :
  base_path:string ->
  keeper_name:string ->
  expected:t option ->
  client_kind:client_kind ->
  owner_epoch:string ->
  runtime_id:string ->
  tool_surface_sha256:Agent_core_sha256.t ->
  updated_at:float ->
  (t, string) result
(** Claim the next exact turn. A terminal binding may start fresh when its
    declared client kind or runtime id changes. Resuming the same settled
    client/runtime requires an identical tool surface. A same-process Start,
    Active, or Turn_inflight phase rejects a concurrent claim. A claim over a
    completed failure observation supersedes it atomically with a fresh
    session. *)

val mark_active :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  session_id:string ->
  updated_at:float ->
  (t, string) result

val mark_turn_starting :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  session_id:string ->
  updated_at:float ->
  (t, string) result

val mark_turn_started :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  session_id:string ->
  turn_id:string ->
  turn_count:int ->
  updated_at:float ->
  (t, string) result
(** Record the identity the host acknowledged for the in-flight turn. *)

val settle :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  session_id:string ->
  turn_id:string ->
  updated_at:float ->
  (t, string) result
(** Settle the identified in-flight turn. *)

val settle_holding :
  held_context:held_context list ->
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  session_id:string ->
  turn_id:string ->
  updated_at:float ->
  (t, string) result
(** {!settle}, also replacing the frontier's [held_context] in the same
    durable write. A lane uses it when the turn changed what the vendor
    session holds after the claim was recorded, as when the client compacted
    the conversation and the copies it held are no longer there as sent. *)

val require_recovery :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  failure:recovery_failure ->
  detail:string ->
  required_at:float ->
  (t, string) result
(** Record why the exact incomplete claim ended. The next claim opens a fresh
    session in its place. *)

val release_transient :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  failure:transient_failure ->
  released_at:float ->
  (t, string) result
(** Release one exact incomplete claim and restore the previous settlement, if
    any, in the same write. [last_transient_release] keeps the failure. *)

val release_answered_start :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  turn_id:string ->
  released_at:float ->
  (t, string) result
(** Release the first turn of a conversation that the owner stopped after the
    model had answered. There is no earlier settlement to go back to, and
    {!release_transient} would forget the conversation, so this settles it at
    [turn_id], the turn that was stopped, and the next claim resumes it. The
    turn counts. The frontier holds no context, so the next resume sends its
    context again. [last_transient_release] records [Owner_stopped_turn].

    [expected] must be an in-flight turn without a previous settlement. *)

val revert_claim :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  restore:t ->
  reverted_at:float ->
  (t, string) result
(** Restore the exact pre-claim binding when the claimed turn left nothing a
    later turn can resume: it transmitted nothing provider-visible, or it ran
    in a session the client did not save (a Claude Code sessionless run).
    [expected] must be the incomplete claim this owner holds, and [restore]
    the quiescent binding {!load} returned before the claim, or a [Ready]
    binding with no turn and no frontier where it returned none. Only
    [updated_at] advances; phase, ordinal, frontier and host counts come back
    byte-identical so the next turn resumes the original conversation. It
    refuses a claim that is not incomplete, a restore target that is itself
    an incomplete claim, and a store that moved under this owner. Callers use
    it for setup-stage refusals (initialize, account) that must not disturb a
    settled session, and for the end of an unsaved run; failures after a
    thread request keep {!release_transient} or {!require_recovery}. *)

type process_restart_error =
  | Claim_held_by_current_epoch
      (** the incomplete claim belongs to this process epoch: another turn of
          this process holds it *)
  | Restart_recovery_unrecorded of string
      (** the claim belongs to an earlier epoch and its recovery could not be
          validated or written *)

val reconcile_process_restart :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  current_owner_epoch:string ->
  required_at:float ->
  (t, process_restart_error) result
(** Convert an incomplete claim owned by a different process epoch into
    [Recovery_required] with [Process_restarted]. Same-epoch claims remain
    occupied. *)

val load_reconciled_for_runtime :
  base_path:string ->
  keeper_name:string ->
  client_kind:client_kind ->
  runtime_id:string ->
  current_owner_epoch:string ->
  required_at:float ->
  (t option, Agent_core.Error.t) result
(** Load the session state for [(client_kind, runtime_id)], reconciling any
    incomplete claim left by an earlier process epoch first. If a reconciled
    crashed claim belonged to a different runtime, reloads the target runtime's
    retained binding after marking the crashed runtime for recovery. *)

val restart_fresh :
  base_path:string ->
  keeper_name:string ->
  expected:t ->
  resolved_by:string ->
  resolved_at:float ->
  (t, string) result
(** Ends the recovery [expected] waits for: the session is given up, and the
    next claim opens a new one at ordinal 1 with no refusal to supersede. An
    [Error] when [expected] waits for no recovery or is no longer the stored
    record. *)

(** Every phase change is a process-safe durable compare-and-swap followed by
    exact read-back. Any incomplete phase blocks a later automatic claim. *)
