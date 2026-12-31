(** Lane Add-on wire codecs: instances, declarations, actions, evidence, and asks. *)

val lane_addons_path : string
(** GET of GraphQL [Query.laneAddons] with [includeRetained: false]. *)

val lane_addon_history_path : string
(** GET of GraphQL [Query.laneAddons] with [includeRetained: true]. *)

val lane_addon_declaration_read_path : source_path:string -> string
(** GET of GraphQL [Query.laneAddonDeclaration]. *)

val lane_addon_declaration_save_path : string

val lane_addon_attach_path : string

val lane_addon_detach_path : string

val lane_addon_observe_path : string

val lane_addon_retain_path : string

val lane_addon_evidence_path : string

val lane_addon_actions_path : string

val lane_addon_action_status_path :
  instance_id:string -> request_id:string -> string

val lane_addon_slice_path :
  ?run_id:string -> ?instance_id:string -> ?lane_id:string -> unit -> string

val lane_addon_asks_path : ?include_resolved:bool -> unit -> string

val lane_addon_ask_answer_path : string

val lane_addon_operator_path : string

type addon_runtime_presence =
  | Addon_live
  | Addon_retained

type addon_phase =
  | Addon_attached
  | Addon_observing
  | Addon_detaching
  | Addon_detached
  | Addon_failed
  | Addon_phase_other of string

type application = Starting | Cleaning | Applied | Inactive | Failed | Unknown

type addon_declaration = {
  id : string;
  title : string;
  source_path : string;
  enabled : bool;
  source_revision : string;
  desired_revision : string;
  applied_revision : string option;
  instance_id : string option;
  application_kind : application;
  application_messages : string list;
  advertises_page : bool;
  ui_category : string option;
}

type addon_instance = {
  runtime_presence : addon_runtime_presence;
  instance_id : string;
  addon_id : string;
  title : string;
  revision : string;
  phase : addon_phase;
  execution_kind : string option;
  resolved_image : string option;
  observation_seq : int;
  rows_count : int;
  observation_pending : bool;
  visibility_kind : string option;
  visibility_keeper : string option;
  host_cycles : int option;
  host_waiting_count : int;
  host_issue_kind : string option;
  action_selector : Masc_tui_core.Nav.addon_action_selector;
  config_declaration_id : string option;
}

type lane_addons_issue = {
  source_path : string;
  id : string option;
  message : string;
}

type lane_addons_snapshot = {
  configuration_complete : bool;
  declarations : addon_declaration list;
  instances : addon_instance list;
  issues : lane_addons_issue list;
}

val decode_lane_addons : Yojson.Safe.t -> (lane_addons_snapshot, string) result

type lane_addons_read =
  | Lane_addons_ready of lane_addons_snapshot
  | Lane_addons_unavailable of string

val decode_lane_addons_read :
  Yojson.Safe.t -> (lane_addons_read, string) result
(** Decodes the GraphQL [Query.laneAddons] answer. [LaneAddonsUnavailable] stays
    distinct from decode errors so the executor maps it to a retryable HTTP 503. *)

type lane_addon_ask_keeper = {
  keeper_name : string;
  package_only : string option;
      (** Why the answer goes to the Add-on alone and not to the Keeper;
          [None] when it goes to both. *)
}
(** The Keeper an Add-on asks for. *)

type study = {
  instance_id : string;
  questions_lane : string;
  measures_lane : string;
  review_lane : string;
  sessions_lane : string;
}

type study_offer = Waiting_for_worker | Study_disabled | Serving of study

type lane_addon_ask_row = {
  declaration_id : string;
  title : string;
  ask_id : string;
  asked_at : float;
  context : string option;
  study_notes : Shared_types.Study_notes.t list;
  study : study_offer option;
  asked_for : lane_addon_ask_keeper option;
      (** [None] for nobody in particular, also from a server that does not
          send it. *)
  questions : Wire_approvals.ask_question list;
  resolution : Wire_approvals.ask_resolution;
}

val decode_study_address : Yojson.Safe.t -> (study option, string) result

val decode_lane_addon_asks :
  Yojson.Safe.t -> (lane_addon_ask_row list, string) result

val encode_lane_addon_attach :
  manifest_path:string -> expected_execution_revision:string option ->
  run_id:string -> binding:Yojson.Safe.t -> Yojson.Safe.t

val encode_lane_addon_detach : instance_id:string -> Yojson.Safe.t

val encode_lane_addon_action :
  instance_id:string ->
  expected_incarnation:string ->
  request_id:string ->
  action:Yojson.Safe.t ->
  Yojson.Safe.t

val encode_lane_addon_ask_answer :
  declaration_id:string ->
  ask_id:string ->
  ?session_id:string ->
  answers:(string * Wire_approvals.ask_response) list ->
  unit ->
  Yojson.Safe.t

type untold_keeper = {
  keeper_name : string;
  detail : string;
}
(** The Keeper that a recorded answer was also meant for and did not reach, and
    why. *)

val decode_lane_addon_ask_answer :
  Yojson.Safe.t -> (untold_keeper option, string) result
(** What the server says once it has recorded the answer. [None] when nobody
    missed it, also from a server that does not say. *)

type addon_declaration_document = {
  file_name : string;
  source_path : string;
  source_text : string;
  source_revision : string;
  desired_revision : string option;
  valid : bool;
  messages : string list;
}

val encode_addon_declaration_save :
  mode:[ `Create | `Save ] ->
  file_name:string ->
  source_text:string ->
  expected_source_revision:string option ->
  Yojson.Safe.t

val decode_addon_declaration_document :
  Yojson.Safe.t -> (addon_declaration_document, string) result

type declaration_error_code =
  | Decl_invalid_request
  | Decl_not_found
  | Decl_revision_conflict
  | Decl_invalid_declaration
  | Decl_io_error

type addon_declaration_read =
  | Declaration_ready of addon_declaration_document
  | Declaration_error of {
      code : declaration_error_code;
      message : string;
    }

val decode_addon_declaration_read :
  Yojson.Safe.t -> (addon_declaration_read, string) result
(** Decodes the GraphQL [Query.laneAddonDeclaration] answer. Union errors carry
    their typed code so the executor maps [Decl_io_error] to retryable HTTP 500
    and validation/not-found/conflict errors to 400/404/409. *)

type addon_declaration_durability =
  | Declaration_durable
  | Declaration_unconfirmed of string
      (** The file is in place, but the server could not make sure that it
          outlives a power cut, for this reason. *)

type declaration_state =
  | Declaration_created
  | Declaration_saved
  | Declaration_unchanged

type addon_declaration_receipt =
  | Declaration_published of {
      state : declaration_state;
      document : addon_declaration_document;
      durability : addon_declaration_durability;
      owner_recheck_required : bool;
    }
  | Declaration_withheld

val decode_addon_declaration_receipt :
  mode:[ `Create | `Save ] ->
  file_name:string ->
  source_text:string ->
  expected_source_revision:string option ->
  Yojson.Safe.t -> (addon_declaration_receipt, string) result
(** Match the file, its contents and the state transition to this submission.
    Reconciliation is still pending. A withheld document cannot confirm what
    was published and must not be shown as a successful save. *)

val encode_addon_evidence :
  instance_id:string ->
  row_ids:string list ->
  ?keeper_name:string ->
  ?broadcast:bool ->
  ?request_id:string ->
  unit ->
  Yojson.Safe.t

type action_state = Lane_action_wire.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown

type addon_action_receipt = {
  instance_id : string;
  request_id : string;
  state : action_state;
  action_digest : Agent_core_sha256.t;
  detail : string option;
  result_json : Yojson.Safe.t option;
}

val action_state_name : action_state -> string
val decode_addon_action_receipt :
  instance_id:string -> request_id:string ->
  Yojson.Safe.t -> (addon_action_receipt, string) result

type addon_slice_snapshot = {
  raw_json : Yojson.Safe.t;
  row_count : int;
  summary_lines : string list;
}

val decode_addon_slice : Yojson.Safe.t -> (addon_slice_snapshot, string) result

type addon_operator_mode =
  | Operator_describe
  | Operator_invoke of Yojson.Safe.t

val encode_addon_operator :
  instance_id:string ->
  expected_incarnation:string ->
  mode:addon_operator_mode ->
  Yojson.Safe.t
