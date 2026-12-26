type operator_severity = Sev_critical | Sev_bad | Sev_warn | Sev_info

val operator_severity_to_string : operator_severity -> string

type attention_kind = Operator_digest_types.attention_kind

type attention_item = {
  kind : attention_kind;
  severity : operator_severity;
  summary : string;
  target_type : Operator_action_constants.target_type;
  target_id : string option;
  actor : string option;
  evidence : Yojson.Safe.t;
}

val keeper_attention_summary :
  name:string ->
  reason:Keeper_attention_reason.t ->
  runtime_blocker_summary:string option ->
  string
(** What one Keeper's attention row says: its name, the attention reason after
    a colon, and the runtime blocker summary in parentheses when there is one
    -- ["lane-smith: paused"], ["yeongsu: runtime_blocked (every candidate
    refused)"]. *)

val severity_rank : operator_severity -> int

val health_from_attention_items : attention_item list -> string
(** Workspace health read off the severities present: "bad" when any row is
    [Sev_critical] or [Sev_bad], "warn" when any is [Sev_warn], "ok"
    otherwise. An [Sev_info] row -- a Keeper holding messages it has not
    answered yet -- leaves health at "ok": it is the runtime working, and an
    amber reading on it spends the operator's attention on nothing. *)
val compare_attention : attention_item -> attention_item -> int

val attention_item_to_yojson : attention_item -> Yojson.Safe.t

val summary_of_attention_items : attention_item list -> Yojson.Safe.t

val workspace_attention_items :
  Operator_pending_confirm.pending_confirm list -> attention_item list
(** The workspace's own attention rows: the pending confirmations that the
    reader sees. *)

val normalize_digest_target_type :
  string option -> (string, string) result

val digest_json :
  ?actor:string ->
  ?target_type:string ->
  caller:Keeper_access.caller ->
  Workspace.config ->
  (Yojson.Safe.t, string) result
(** What needs an operator's attention now: the workspace health, the
    attention rows and the pending confirmations. [read_errors] names what
    could not be read, and the shared log records the failure classification;
    the rows are then the ones that could. Computed on the worker pool.

    [caller] is who reads it. Every Keeper that needs attention has its row. The
    row of a Keeper that [caller] may not read
    ({!Keeper_access_scope.Private_read}) says the kind of its fault, not the
    words of it. The confirmations are those of
    {!Operator_pending_confirm.pending_confirm_scope}, and the health is read
    off the rows that are left.
    @raise Operator_pending_confirm.Store_error when the pending confirmations
    cannot be read. *)
