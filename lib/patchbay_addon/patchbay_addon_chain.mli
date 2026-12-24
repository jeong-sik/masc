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
val completed_event_id : request_id:string -> (string, string) result
(** The id of the event a finished action publishes. The same request always
    gives the same id, so the event sent again names the row
    a receiver already took for it. *)

val request_of_completed_event : event_id:string -> (string, string) result
(** The request {!completed_event_id} made [event_id] from. [Error] for an id
    it did not make. *)

val observation_revision : instance_id:string -> seq:int -> string
(** The revision of one committed observation of one instance. Every output
    of the commit carries it, and the next commit is a new revision. *)

val observation_event_id :
  instance_id:string -> seq:int -> output_id:string -> string
(** The id of the event one output of that commit publishes. *)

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

(** {1 Crash-safe 4-phase Add-on chain receipt ledger} *)

type terminal_outcome =
  | Action_confirmed of { result_revision_digest : string }
  | Action_aborted of { reason : string }

val equal_terminal_outcome : terminal_outcome -> terminal_outcome -> bool

type chain_phase =
  | Preparing_dispatch
      (** Written before [Act] is sent. The worker may or may not hold the
          request. *)
  | Dispatched_to_worker  (** The worker answered that it holds the request. *)
  | Settled_pending_emit of
      { outcome : terminal_outcome
      ; settled_at : float
          (** Unix seconds when the outcome was first recorded. A later
              publish of the same completion names this time, so the Keeper
              queues are read back to the first attempt and a row already
              put is not put again. *)
      }
  | Emitted of terminal_outcome

val equal_chain_phase : chain_phase -> chain_phase -> bool

(** One dispatch. [instance_id] is the worker incarnation the request was
    fixed to before [Act] was sent (RFC rule 3). No function changes it, so a
    request is never moved to a newer incarnation. Values come only from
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
  ; input_revision_digest : string
  ; phase : chain_phase
  }

val equal_chain_receipt : chain_receipt -> chain_receipt -> bool
val chain_receipt_to_yojson : chain_receipt -> Yojson.Safe.t
val chain_receipt_of_yojson : Yojson.Safe.t -> (chain_receipt, string) result

val read_receipt :
  masc_dir:string -> request_id:string -> (chain_receipt option, string) result
(** [Ok None] when no receipt file exists. A file that cannot be opened, is
    not this schema, or names another request is [Error]. *)

type dispatch_admission =
  | Opened of chain_receipt
      (** This call wrote the receipt. The caller sends [Act] to its
          instance. *)
  | Held of chain_receipt
      (** The receipt was there. The caller sends nothing and moves it
          forward. *)

(** Asks [Patchbay_addon_chain_laws.claim_of] what this call does with the
    request. With no receipt for [request_id] it persists
    [Preparing_dispatch] fixed to [instance_id] and answers [Opened]. With one
    it answers [Held] and returns the stored receipt, whose [instance_id]
    stays the one first recorded even when this call names another. A stored
    receipt that names a different patch, cable, add-on, action, subject or
    input revision is an [Error].

    The read and the write are two steps with no lock between them. The
    caller runs the calls for one [request_id] one after another; two
    interleaved calls can both receive [Opened]. For the same instance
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
  input_revision_digest:string ->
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

(** {1 Moving a receipt forward}

    The laws Rocq extracts from [proofs/patchbay_addon_chain] into
    [Patchbay_addon_chain_laws] pick a receipt's next phase and what an open
    receipt owes. A function that moves a receipt reads it, asks them, and
    writes the phase they answer. [now] dates an outcome the call records. *)

(** Closes a [Preparing_dispatch] receipt as aborted. Use it only when the
    request had no effect on a worker: for example it could not be built, or
    the Lane turned [Act] down before storing anything. {!read_worker} closes
    such a receipt the same way when the instance holds no such request.
    Idempotent for the same [reason]. *)
val abort_before_worker :
  masc_dir:string ->
  now:float ->
  request_id:string ->
  reason:string ->
  (chain_receipt, string) result

type settlement_result =
  | Still_in_progress of chain_receipt
  | Settled_ready of chain_receipt

(** Applies a decoded {!lane_worker_state} that the receipt's instance
    answered. [instance_id] is that instance and must be the recorded one:
    another instance's state is an [Error] in every phase. A
    [Preparing_dispatch] receipt whose worker turns out to hold the request
    moves to [Dispatched_to_worker], or straight to the outcome the worker
    reports. [Worker_outcome_unknown] closes the receipt as aborted and is
    never retried. [now] becomes [settled_at] when this call records the
    outcome; a receipt that already holds the same outcome keeps its first
    time. *)
val settle_from_worker_state :
  masc_dir:string ->
  now:float ->
  request_id:string ->
  instance_id:string ->
  worker_state:lane_worker_state ->
  (settlement_result, string) result

(** What the Lane's store shows for one request under one instance. ['held]
    is the receipt: its JSON as the Lane answers it, or the
    {!lane_worker_state} decoded from it. *)
type 'held lane_reading =
  | Holds of 'held  (** The instance holds a receipt for the request. *)
  | Holds_none
      (** No receipt, and the instance's own record is on disk.
          [Lane_addon_runtime] stores a receipt before it queues an action.
          It removes an instance's receipts only after that record, or when
          a save of a scheduled action failed and nothing was queued.
          It saves the state of an instance it let go no more. So the instance
          never took the request, unless a receipt file was deleted by hand
          while the record stayed. *)
  | Records_gone
      (** No receipt and no record of the instance. Its records were
          removed, and a request it never took cannot be told from one whose
          receipt went with them. *)

(** Applies what the Lane's store showed for the receipt's instance.
    [instance_id] is the instance that was read and must be the recorded
    one.

    [Holds] moves a [Preparing_dispatch] or [Dispatched_to_worker] receipt
    as {!settle_from_worker_state} does. Without a Lane receipt the request
    is not sent again, and the chain receipt closes as aborted with one of
    three reasons:

    - [never_reached], for a [Preparing_dispatch] receipt and [Holds_none].
      This is the only one that says the request had no effect.
    - [outcome_unknown:<records_removed>], for a [Preparing_dispatch]
      receipt and [Records_gone].
    - [outcome_unknown:<no_longer_held>], for a [Dispatched_to_worker]
      receipt and either absence.

    A receipt that already holds its outcome stays as it is, whatever was
    read.

    The caller keeps the receipt from moving between the read and this
    call; the host holds one lock across both. A reading taken before the
    receipt moved would decide a phase it does not describe.

    A blank [never_reached] is an [Error]. *)
val read_worker :
  masc_dir:string ->
  now:float ->
  request_id:string ->
  instance_id:string ->
  never_reached:string ->
  no_longer_held:string ->
  records_removed:string ->
  lane_worker_state lane_reading ->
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
      (** Read the Lane's store for the receipt's instance and give the
          reading to {!read_worker}. *)
  | Poll_worker_status of chain_receipt
      (** The same, for a request the worker once held. *)
  | Reemit_action_completed of
      { receipt : chain_receipt
      ; out_jack : Patchbay_first_class.out_jack
      ; output_ref : Patchbay_first_class.payload_ref
      ; settled_at : float
      }
  | Finalize_aborted of chain_receipt
  | Unreadable_receipt of
      { file : string
      ; reason : string
      }
      (** A [.json] entry that is not a readable receipt: a name that is not
          64 hex characters, a read failure, broken JSON, another schema
          version, or a body naming another request. *)

(** What one receipt owes now: [None] once it is [Emitted], otherwise the
    step {!recover_all} lists for it. [Error] when the receipt's own fields do
    not make a valid completion pointer. *)
val owed_step : chain_receipt -> (recovery_action option, string) result

(** Scans [<masc_dir>/patchbay/addon-receipts] in sorted filename order,
    skipping dotfiles (including [Fs_compat] [.atomic_*.tmp]), non-[.json],
    [*.tmp.json], and [Emitted] receipts. An entry that cannot be read becomes
    {!Unreadable_receipt} and the others are still returned. [Error] means the
    directory itself could not be listed. *)
val recover_all : masc_dir:string -> (recovery_action list, string) result
