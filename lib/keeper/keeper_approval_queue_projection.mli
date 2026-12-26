(** Audit, SSE and chat views of already selected approval transitions.
    Queue storage and transition authority remain with [Keeper_approval_queue]. *)
open Keeper_approval_queue_rules_types
open Keeper_approval_queue_result

val input_preview_of_json : Yojson.Safe.t -> string
(** Marker-aware, redacted 200-char preview of a pending approval input JSON,
    shared by REST/SSE queue rows and GraphQL [Query.dashboardGate]. *)

type shown_input =
  { input : Yojson.Safe.t
        (** The whole input with its secret values masked, as in a chat approval
            ({!Keeper_tool_approval_policy.printed_input}), and what
            {!Secret_key_name.mask_json} masks. *)
  ; masked : bool  (** [input] differs from what the call holds. *)
  ; original : Yojson.Safe.t option
        (** The input as the call holds it, when [masked]. Only for a caller that
            may decide the request. *)
  }

val shown_input : pending_approval -> shown_input
(** Reads the Keeper's registered secrets, so they are masked too. *)

(** What a row says of the input. *)
type input_fields =
  | No_input
  | Masked_input
      (** [input] and [input_preview], both masked, and [input_masked]. *)
  | Masked_and_original_input of { decides : string -> bool }
      (** Also [original_input]: null when nothing is masked, and in a row of a
          Keeper whose requests the caller may not decide, as [decides] says of
          its name. *)

val pending_entry_json_fields :
  input:input_fields -> pending_approval -> (string * Yojson.Safe.t) list
val record_pending :
  call_summary:string option -> pending_approval -> Keeper_approval.Audit.receipt
val record_summary_updated : now:float -> pending_approval -> unit

val append_chat_projection :
  base_path:string -> keeper_name:string -> Keeper_chat_store.approval_lifecycle ->
  (unit, string) result

val record_resolution_row :
  attempt:Keeper_approval.Audit.resolved_attempt -> base_path:string ->
  resolved_at:float -> pending_approval -> source:decision_source ->
  ?actor:string -> decision -> Keeper_approval.Audit.resolved_receipt
(** The decision's [Resolved] audit row stamped [resolved_at], with no SSE or
    Gate broadcast. A [Retry_unconfirmed_resolved_append] writes it only when
    the row's day file does not already hold it (#38541). *)

val resolve_entry :
  ?before_terminal_publish:(unit -> unit) -> base_path:string -> resolved_at:float ->
  pending_approval -> source:decision_source -> ?actor:string -> decision ->
  Keeper_approval.Audit.resolved_receipt
(** Records the resolution audit as a first append, calls the supplied
    publication hook, then broadcasts the resolution. The caller has already
    selected the resolution. *)

val ensure_resolution_chat_projection :
  base_path:string -> keeper_name:string -> approval_id:string ->
  tool_name:string option -> decision:decision -> decided_by:decision_source option ->
  (unit, string) result

val reconcile_replay_chat_projection :
  base_path:string -> keeper_name:string -> approval_id:string ->
  tool_name:string option -> outcome:resolution_replay_outcome ->
  (Keeper_chat_store.append_once_result, string) result
(** Commit or validate the exact replay lifecycle row, including its public
    artifact reference. Existing rows are data-fsynced under their held
    descriptor. Cleanup uses this receipt before releasing its owner. *)

module For_testing : sig
  val reconcile_replay_chat_projection :
    append_io:Fs_compat.durable_append_io_for_testing ->
    base_path:string -> keeper_name:string -> approval_id:string ->
    tool_name:string option -> outcome:resolution_replay_outcome ->
    (Keeper_chat_store.append_once_result, string) result
end

val ensure_replay_chat_projection :
  base_path:string -> keeper_name:string -> approval_id:string ->
  tool_name:string option -> outcome:resolution_replay_outcome ->
  (unit, string) result

val continuation_settled_chat_projection_present :
  base_path:string -> keeper_name:string -> approval_id:string -> bool

val record_settled_continuation :
  base_path:string -> keeper_name:string -> approval_id:string ->
  readiness:continuation_readiness ->
  (continuation_projection_result, string) result
(** Project already selected readiness. No grant-store lookup or consumption.
    Copy the request's stored call summary and publish only a new chat row. *)

type failed_route =
  { kind : string
  ; class_ : string
  }
(** What the warning names of a route. *)

val failed_route : Keeper_runtime_failure_route.route -> failed_route

val record_failed_continuation :
  base_path:string -> keeper_name:string -> approval_id:string ->
  readiness:continuation_readiness -> route:failed_route ->
  (continuation_projection_result, string) result
(** The same readiness boundary. Warn only when a failed settlement is newly
    appended, before broadcasting it. *)
