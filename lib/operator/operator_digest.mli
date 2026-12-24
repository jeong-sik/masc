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

val build_workspace_attention_observation :
  now:float -> Workspace.config -> attention_item list * float option
(** Current workspace attention and the earliest pending confirmation deadline
    from the same reads. Snapshot summary assembly uses this observation
    without rereading the underlying inputs. *)

val normalize_digest_target_type :
  string option -> (string, string) result

val observe :
  ?actor:string ->
  ?target_type:string ->
  ?target_id:string ->
  ?include_workers:bool ->
  'a Operator_pending_confirm.context ->
  (Dashboard_projection_read.observation, string) result
(** Read current store/ring inputs once and retain their policy deadlines
    (pending confirmation expiry). No actor projection TTL is consulted here. *)

val digest_json :
  ?actor:string ->
  ?target_type:string ->
  ?target_id:string ->
  ?include_workers:bool ->
  'a Operator_pending_confirm.context ->
  (Yojson.Safe.t, string) result
(** {!observe} as the answer of the route and the tool.
    [projection_diagnostics.read_completeness] is ["partial"] when a Keeper
    could not be read: the rows and [health] are then those of the others. *)
