(** Multi-stage Patchbay Add-on chain adapter, crash-safe receipt ledger, and
    plain-Korean workflow chain templates.

    Provides the standalone building block that replaces the log-only
    [Trigger_addon_act] stub and enables end-to-end Add-on workflow chains
    ([in.act:<action_id>] -> [out.action_completed:<action_id>] and
    [out.<output_id>]) without pulling [fs_compat]/Eio into pure
    [masc.patchbay_stage] or depending on the main [masc] library.

    {b Permanent library boundary:} Post-[#57829] integration links
    [masc.patchbay_addon] directly from [Patchbay_runtime] without moving or
    duplicating this module.

    @stability Evolving *)

(** Schema version stamped onto persisted Add-on chain receipt JSON files. *)
val schema_version : int

(** Lowercase 64-character hex SHA-256 digest of arbitrary bytes. *)
val sha256_hex : string -> string

(** Provably injective length-prefixed framing ([Printf.sprintf "%d:%s"]
    concatenated across segments). *)
val len_prefixed : string list -> string

(** {1 Pointer-only payload references (RFC §2.3)} *)

type payload_ref =
  { kind : Patchbay_first_class.payload_ref_kind
  ; id : string
  ; revision_digest : string
  }

val equal_payload_ref : payload_ref -> payload_ref -> bool
val validate_payload_ref : payload_ref -> (unit, string) result
val payload_ref_to_yojson : payload_ref -> Yojson.Safe.t
val payload_ref_of_yojson : Yojson.Safe.t -> (payload_ref, string) result

(** Canonical action-completion pointer:
    [id = run_id ^ "/" ^ installation_id ^ ":act:" ^ action_id].
    Rejects blank segments and ['/' | ':'] inside [run_id] or
    [installation_id]. *)
val make_action_completed_ref :
  run_id:string ->
  installation_id:string ->
  action_id:string ->
  revision_digest:string ->
  (payload_ref, string) result

(** Canonical observation-output pointer:
    [id = run_id ^ "/" ^ installation_id ^ ":" ^ output_id].
    Rejects [output_id] starting with ["act:"] so observation pointers never
    collide with action-completion pointers. *)
val make_observation_output_ref :
  run_id:string ->
  installation_id:string ->
  output_id:string ->
  revision_digest:string ->
  (payload_ref, string) result

(** {1 Deterministic request identity & colon-free receipt paths} *)

(** ["patchbay-addon:"] *)
val request_id_prefix : string

(** Deterministic [request_id] forwarded verbatim to [Lane_addon_runtime]
    [Act] and [Action_status]:
    ["patchbay-addon:" ^ sha256_hex (len_prefixed [patch_id; cable_id; run_id;
    installation_id; action_id; subject_key; input_revision_digest])]. *)
val make_request_id :
  patch_id:string ->
  cable_id:string ->
  run_id:string ->
  installation_id:string ->
  action_id:string ->
  subject_key:string ->
  input_revision_digest:string ->
  (string, string) result

(** Validates ["patchbay-addon:<64-lowercase-hex>"] and returns the 64-char hex
    stem used for the colon-free receipt filename. *)
val hex_digest_of_request_id : string -> (string, string) result

(** [<masc_dir>/patchbay/addon-receipts]. Caller supplies resolved [.masc]. *)
val receipts_dir : masc_dir:string -> string

(** [<masc_dir>/patchbay/addon-receipts/<64-hex>.json] (no [':'] in basename). *)
val receipt_path :
  masc_dir:string -> request_id:string -> (string, string) result

(** {1 Exact [Lane_addon_runtime] wire builders & decoders} *)

(** Extracts sorted unique [instance_id] values from a [Lane_addon_runtime]
    [Inspect] snapshot where [runtime_presence = "live"], [run_id] matches, and
    [configuration.id = installation_id]. *)
val resolve_live_instances :
  run_id:string ->
  installation_id:string ->
  Yojson.Safe.t ->
  (string list, string) result

(** Builds the exact closed 4-field [Lane_addon_runtime] [Act] argument object
    ([instance_id], [expected_incarnation = instance_id], [request_id],
    [action = { action_id; subject_key; refs }]). *)
val build_act_request :
  instance_id:string ->
  request_id:string ->
  action_id:string ->
  subject_key:string ->
  refs:payload_ref list ->
  (Yojson.Safe.t, string) result

(** Builds the exact closed 2-field [Lane_addon_runtime] [Action_status]
    argument object ([instance_id], [request_id]). *)
val build_action_status_request :
  instance_id:string -> request_id:string -> (Yojson.Safe.t, string) result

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
  | Dispatched_to_worker of { instance_id : string }
  | Settled_pending_emit of
      { instance_id : string option
      ; outcome : terminal_outcome
      }
  | Emitted of
      { instance_id : string option
      ; outcome : terminal_outcome
      }

val equal_chain_phase : chain_phase -> chain_phase -> bool

type chain_receipt =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; run_id : string
  ; installation_id : string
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

type dispatch_admission =
  | Admit_prepare of chain_receipt
  | Already_in_flight of chain_receipt
  | Pending_terminal_settlement of chain_receipt
  | Skip_already_emitted of chain_receipt

(** Atomically persists [Preparing_dispatch] before calling
    [Lane_addon_runtime.dispatch ~operation:Act], or classifies an existing
    receipt without admitting a duplicate dispatch. *)
val acquire_dispatch :
  masc_dir:string ->
  patch_id:string ->
  cable_id:string ->
  run_id:string ->
  installation_id:string ->
  action_id:string ->
  subject_key:string ->
  input_revision_digest:string ->
  (dispatch_admission, string) result

(** Records that worker [instance_id] accepted [Act]. Idempotent for the same
    [instance_id]. *)
val mark_dispatched_to_worker :
  masc_dir:string ->
  request_id:string ->
  instance_id:string ->
  (chain_receipt, string) result

(** Records an abort before any worker accepted [Act] (e.g.
    ["target_not_live"]). *)
val abort_before_worker :
  masc_dir:string ->
  request_id:string ->
  reason:string ->
  (chain_receipt, string) result

type settlement_result =
  | Still_in_progress of chain_receipt
  | Settled_ready of chain_receipt

(** Applies a decoded {!lane_worker_state} from [Act] or [Action_status]. Also
    promotes [Preparing_dispatch] receipts discovered on the worker during crash
    reconciliation. Never retries [Worker_outcome_unknown]. *)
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

(** Recovery action emitted for each non-[Emitted] receipt on restart. *)
type recovery_action =
  | Reconcile_preparing of chain_receipt
  | Poll_worker_status of
      { receipt : chain_receipt
      ; instance_id : string
      }
  | Reemit_action_completed of
      { receipt : chain_receipt
      ; out_jack : Patchbay_first_class.out_jack
      ; output_ref : payload_ref
      }
  | Finalize_aborted of chain_receipt

(** Scans [<masc_dir>/patchbay/addon-receipts] in sorted filename order,
    skipping dotfiles (including [Fs_compat] [.atomic_*.tmp]), non-[.json],
    [*.tmp.json], and [Emitted] receipts. *)
val recover_all : masc_dir:string -> (recovery_action list, string) result

(** {1 Plain-Korean multi-stage workflow chain templates} *)

type workflow_chain_template =
  { preset_id : Patchbay_first_class.slug
  ; title : string
  ; summary : string
  ; requires_operator_authority : bool
  ; mounted : Patchbay_first_class.module_addr list
  ; cables : Patchbay_bay_layout.cable_edge list
  ; layout : Patchbay_bay_layout.rack_layout
  }

(** 3-stage observation chain ([Bay 0..2]):
    [schedule:<id>] -> [addon:<run>/<inst>] ([in.refresh] / [out.<output_id>])
    -> [group:<team>] ([in.dispatch_one]). *)
val build_observation_delivery_chain :
  schedule_id:string ->
  addon_run_id:string ->
  addon_installation_id:string ->
  output_id:string ->
  team_group:string ->
  (workflow_chain_template, string) result

(** 4-stage verification & deliberation chain ([Bay 0..3],
    [requires_operator_authority = true]):
    [tasks] ([out.submitted]) -> [addon:<run>/<inst>] ([in.act:<action_id>] /
    [out.action_completed:<action_id>]) -> [fusion:<preset>] ([in.deliberate] /
    [out.settled]) -> [group:<team>] ([in.dispatch_one]). *)
val build_verification_deliberation_chain :
  addon_run_id:string ->
  addon_installation_id:string ->
  action_id:string ->
  fusion_preset:string ->
  team_group:string ->
  (workflow_chain_template, string) result
