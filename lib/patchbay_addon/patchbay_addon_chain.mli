(** Add-on action chain for the patchbay: the receipt ledger and the
    [Lane_addon_runtime] wire adapter behind
    [addon:<run_id>/<installation_id>.in.act:<action_id>] ->
    [out.action_completed:<action_id>].

    The contract is the [in.act:<action_id>] execution contract of
    [docs/rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md] §2.
    The host dispatch layer turns one [Trigger_addon_act] effect into these
    calls.

    The library stays outside [masc.patchbay_stage] because it reads and
    writes files, and outside the main [masc] library so it links alone.

    @stability Evolving *)

(** Schema version stamped onto persisted Add-on chain receipt JSON files. *)
val schema_version : int

(** Lowercase 64-character hex SHA-256 digest of arbitrary bytes. *)
val sha256_hex : string -> string

(** {1 Pointer-only payload references (RFC §2.3)} *)

(** The pointer is {!Patchbay_first_class.payload_ref}: the same value the
    engine carries on a cable. *)

val validate_ref_owner : run_id:string -> installation_id:string -> (unit, string) result
(** Both segments must be unambiguous in the canonical add-on reference. *)

val validate_payload_ref :
  Patchbay_first_class.payload_ref -> (unit, string) result

val payload_ref_to_yojson : Patchbay_first_class.payload_ref -> Yojson.Safe.t

val payload_ref_of_yojson :
  Yojson.Safe.t -> (Patchbay_first_class.payload_ref, string) result

(** Canonical action-completion pointer:
    [id = run_id ^ "/" ^ installation_id ^ ":act:" ^ action_id].
    Rejects blank segments and ['/' | ':'] inside [run_id] or
    [installation_id]. *)
val make_action_completed_ref :
  run_id:string ->
  installation_id:string ->
  action_id:string ->
  revision_digest:string ->
  (Patchbay_first_class.payload_ref, string) result

(** Canonical observation-output pointer:
    [id = run_id ^ "/" ^ installation_id ^ ":" ^ output_id].
    Rejects [output_id] starting with ["act:"] so observation pointers never
    collide with action-completion pointers. *)
val make_observation_output_ref :
  run_id:string ->
  installation_id:string ->
  output_id:string ->
  revision_digest:string ->
  (Patchbay_first_class.payload_ref, string) result

(** {1 Request identity & colon-free receipt paths} *)

(** ["patchbay:"]. The request id itself is made once, by the engine, as RFC
    rule 2 says, and arrives here inside [Trigger_addon_act]. This library
    never derives a second one: it checks the shape and forwards the id
    verbatim to [Lane_addon_runtime] [Act] and [Action_status]. *)
val request_id_prefix : string

(** Validates ["patchbay:<64-lowercase-hex>"] and returns the 64-char hex
    stem used for the colon-free receipt filename. *)
val hex_digest_of_request_id : string -> (string, string) result
val request_of_receipt_file : string -> (string, string) result
(** The native request named by a canonical receipt filename. This does
    not attest to the contents or phase of the file. *)

val completed_event_id : request_id:string -> (string, string) result
val request_of_completed_event : event_id:string -> (string, string) result


(** [<masc_dir>/patchbay/addon-receipts]. Caller supplies resolved [.masc]. *)
val receipts_dir : masc_dir:string -> string

(** [<masc_dir>/patchbay/addon-receipts/<64-hex>.json] (no [':'] in basename). *)
val receipt_path :
  masc_dir:string -> request_id:string -> (string, string) result

(** {1 Reading [Lane_addon_runtime] answers} *)

(** Extracts sorted unique [instance_id] values from a [Lane_addon_runtime]
    [Inspect] snapshot where [runtime_presence = "live"], [run_id] matches, and
    [configuration.id = installation_id]. RFC rule 3: a dispatch goes ahead
    only when this list holds exactly one instance; with none or several the
    caller writes no receipt and sends no [Act]. *)
val resolve_live_instances :
  run_id:string ->
  installation_id:string ->
  Yojson.Safe.t ->
  (string list, string) result

(** Decoded state of a [Lane_addon_action.to_json] receipt. *)
type lane_worker_state =
  | Worker_queued
  | Worker_running
  | Worker_confirmed of
      { result_json : Yojson.Safe.t
      ; result_revision_digest : string
      }
  | Worker_failed_before_effect of string option
  | Worker_outcome_unknown of string option

val equal_lane_worker_state : lane_worker_state -> lane_worker_state -> bool

(** Strictly decodes a 10-field [Lane_addon_action.to_json] object, checking
    [instance_id = expected_instance_id], [incarnation = instance_id],
    [request_id = expected_request_id], and requiring a JSON object [result]
    when [state = "confirmed"]. *)
val decode_lane_action_receipt :
  expected_instance_id:string ->
  expected_request_id:string ->
  Yojson.Safe.t ->
  (lane_worker_state, string) result

(** {1 Add-on chain receipt ledger} *)

type terminal_outcome =
  | Action_confirmed of { result_revision_digest : string }
  | Action_aborted of { reason : string }

val equal_terminal_outcome : terminal_outcome -> terminal_outcome -> bool

type chain_phase =
  | Waiting_for_worker
      (** Lane confirmed that the selected worker retired before taking
          custody. Only the engine's original plan can resume this request. *)
  | Preparing_dispatch
      (** Written before [Act] is sent. The worker may or may not hold the
          request. *)
  | Dispatched_to_worker  (** The worker answered that it holds the request. *)
  | Settled_pending_emit of terminal_outcome
  | Emitted of terminal_outcome

val equal_chain_phase : chain_phase -> chain_phase -> bool

(** One dispatch. [instance_id] is fixed at preparation. Only a confirmed
    failure to acquire custody releases this selection. Values come only from
    {!acquire_dispatch} and {!chain_receipt_of_yojson}. *)
type chain_receipt = private
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; run_id : string
  ; installation_id : string
  ; instance_id : string
  ; action_id : string
  ; subject_key : string
  ; subject_ref : Patchbay_first_class.payload_ref option
      (** The input event's pointer to [subject_key], kept so the completion
          signal carries it. Its id is [subject_key]. *)
  ; subject_inputs : Patchbay_frozen_input.t list
      (** Private evidence for [subject_ref] only. Never part of the worker's Act request. *)
  ; input_revision_digest : string
  ; input_causes : Patchbay_causes.causal_root list option
      (** The original input roots at dispatch. Receipts written before this
          field existed have no recorded parents. *)
  ; phase : chain_phase
  }

val equal_chain_receipt : chain_receipt -> chain_receipt -> bool
val chain_receipt_to_yojson : chain_receipt -> Yojson.Safe.t
val chain_receipt_of_yojson : Yojson.Safe.t -> (chain_receipt, string) result

val read_receipt :
  masc_dir:string -> request_id:string -> (chain_receipt option, string) result
(** [Ok None] when no receipt file exists. A file that cannot be opened, is
    not this schema, or names another request is [Error]. *)

val matches_dispatch :
  chain_receipt -> request_id:string -> patch_id:string -> cable_id:string ->
  run_id:string -> installation_id:string -> action_id:string ->
  subject_key:string -> subject_ref:Patchbay_first_class.payload_ref option ->
  input_revision_digest:string -> bool
(** Check the immutable operation and target before resolving a worker,
    acquiring custody or using an earlier receipt. *)

type dispatch_admission =
  | Admit_prepare of chain_receipt
  | Already_in_flight of chain_receipt
  | Pending_terminal_settlement of chain_receipt
  | Skip_already_emitted of chain_receipt

(** With no receipt for [request_id], persists [Preparing_dispatch] fixed to
    [instance_id] and answers [Admit_prepare]: the caller then sends [Act] to
    that instance. [Waiting_for_worker] permits selecting a ready instance
    for the same request. Every other existing phase retains its instance
    even when this call names another. A different patch, cable,
    add-on, action, subject, subject pointer or input revision is an [Error].
    A [subject_ref] whose id is not [subject_key] is an [Error].

    The read and the write are two steps with no lock between them. The
    caller runs the calls for one [request_id] one after another; two
    interleaved calls can both receive [Admit_prepare]. For the same instance
    the worker still runs the action once, because [Lane_addon_runtime] keys
    its own receipt on [(instance_id, request_id)]. *)
val acquire_dispatch :
  masc_dir:string ->
  request_id:string ->
  patch_id:string ->
  cable_id:string ->
  run_id:string ->
  installation_id:string ->
  instance_id:string ->
  action_id:string ->
  subject_key:string ->
  subject_ref:Patchbay_first_class.payload_ref option ->
  subject_inputs:Patchbay_frozen_input.t list ->
  input_revision_digest:string ->
  input_causes:Patchbay_causes.causal_root list ->
  (dispatch_admission, string) result

(** {1 Exact [Lane_addon_runtime] requests} *)

(** Builds the closed 4-field [Lane_addon_runtime] [Act] argument object for
    the receipt's own instance: [instance_id], [expected_incarnation =
    instance_id], [request_id] and the standard [action] body of RFC rule 4,
    [{ action_id; refs; subject_key; source_event_id; patch_id; cable_id }].
    [source_event_id] is the [event_id] of the envelope that fired the
    cable. *)
val build_act_request :
  receipt:chain_receipt ->
  source_event_id:string ->
  refs:Patchbay_first_class.payload_ref list ->
  (Yojson.Safe.t, string) result

(** Builds the closed 2-field [Lane_addon_runtime] [Action_status] argument
    object ([instance_id], [request_id]) for the receipt's own instance. *)
val build_action_status_request : receipt:chain_receipt -> Yojson.Safe.t

(** {1 Moving a receipt forward} *)

val defer_before_admission :
  masc_dir:string -> request_id:string -> instance_id:string -> (unit, string) result
(** Only a typed refusal before any Lane receipt can release a matching
    [Preparing_dispatch] reservation. The original work and input stay fixed. *)

(** Records that the receipt's instance accepted [Act]. [instance_id] must be
    the recorded one. Idempotent. *)
val mark_dispatched_to_worker :
  masc_dir:string ->
  request_id:string ->
  instance_id:string ->
  (chain_receipt, string) result

(** Closes a [Preparing_dispatch] receipt as aborted. Use it only when the
    recorded instance does not hold the request: [Act] was refused, or
    [Action_status] answers that the request is unknown. [Lane_addon_runtime]
    stores its own receipt before it queues an action, so a request it does not
    know had no effect. Idempotent for the same [reason]. *)
val abort_before_worker :
  masc_dir:string ->
  request_id:string ->
  reason:string ->
  (chain_receipt, string) result

type settlement_result =
  | Still_in_progress of chain_receipt
  | Settled_ready of chain_receipt

(** Applies a decoded {!lane_worker_state} from [Act] or [Action_status].
    [instance_id] is the instance that answered and must be the recorded one:
    another instance's state is an [Error] in every phase. A [Preparing_dispatch]
    receipt whose worker turns out to hold the request moves forward the same
    way. [Worker_outcome_unknown] closes the receipt as aborted and is never
    retried. *)
val settle_from_worker_state :
  masc_dir:string ->
  request_id:string ->
  instance_id:string ->
  worker_state:lane_worker_state ->
  (settlement_result, string) result

(** Transitions [Settled_pending_emit] to [Emitted] after publishing the
    downstream signal (or closing an aborted receipt). Rejects
    [Preparing_dispatch] and [Dispatched_to_worker]. Idempotent once
    [Emitted]. *)
val mark_emitted :
  masc_dir:string -> request_id:string -> (chain_receipt, string) result

(** What a restart owes one receipt file. *)
type recovery_action =
  | Reconcile_preparing of chain_receipt
      (** Ask [Action_status] of the receipt's instance. A known request goes
          to {!settle_from_worker_state}; an unknown one to
          {!abort_before_worker}. *)
  | Poll_worker_status of chain_receipt
      (** Ask [Action_status] of the receipt's instance. *)
  | Reemit_action_completed of
      { receipt : chain_receipt
      ; out_jack : Patchbay_first_class.out_jack
      ; output_ref : Patchbay_first_class.payload_ref
      }
  | Finalize_aborted of chain_receipt
  | Unreadable_receipt of
      { file : string
      ; reason : string
      }
      (** A [.json] entry that is not a readable receipt: a name that is not
          64 hex characters, a read failure, broken JSON, another schema
          version, or a body naming another request. *)

(** What one receipt owes now. [None] for [Emitted] or [Waiting_for_worker]
    as the latter belongs to the engine. Otherwise the
    step {!recover_all} lists for it. [Error] when the receipt's own fields do
    not make a valid completion pointer. *)
val owed_step : chain_receipt -> (recovery_action option, string) result

(** Scans [<masc_dir>/patchbay/addon-receipts] in sorted filename order,
    skipping dotfiles (including [Fs_compat] [.atomic_*.tmp]), non-[.json],
    [*.tmp.json], [Waiting_for_worker] and [Emitted] receipts. An entry that cannot be read becomes
    {!Unreadable_receipt} and the others are still returned. [Error] means the
    directory itself could not be listed. *)
val recover_all : masc_dir:string -> (recovery_action list, string) result
