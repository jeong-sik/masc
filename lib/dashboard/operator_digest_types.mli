(** Operator_digest_types — severity levels, attention items,
    recommended actions, and derived summaries for operator control. *)

(** {1 Severity}

    Closed set — exhaustive matching catches new levels at compile time. *)

type operator_severity = Sev_critical | Sev_bad | Sev_warn | Sev_info

val operator_severity_to_string : operator_severity -> string

(** {1 Attention item} *)

type attention_kind =
  | Pending_confirm_waiting
  | Keeper_connector_attention_pending
  | Keeper_reason of Keeper_attention_reason.t

val attention_kind_to_string : attention_kind -> string
(** The wire word of an attention kind; the only encoding site. *)

type attention_item = {
  kind : attention_kind;
  severity : operator_severity;
  summary : string;
  target_type : Operator_action_constants.target_type;
  target_id : string option;
  actor : string option;
  evidence : Yojson.Safe.t;
}

(** {1 Recommended action} *)

(** A catalog action recommended for one target. Its target type is the
    catalog's ({!Operator_action_catalog.target_type}) and is not carried
    here. *)
type recommended_action = {
  action : Operator_action_catalog.t;
  target_id : string option;
  severity : operator_severity;
  reason : string;
  suggested_payload : Yojson.Safe.t;
}

(** {1 Thresholds and ranking} *)

(** [Sev_critical → 4], [Sev_bad → 3], [Sev_warn → 2], [Sev_info → 1]. Used
    for descending-severity comparators. *)
val severity_rank : operator_severity -> int

(** Compare attention items: primary by descending severity rank,
    then by [target_id] (None last), then by [kind]. *)
val compare_attention : attention_item -> attention_item -> int

(** Compare recommended actions: same ordering as {!compare_attention}
    but with the action's wire name as the final tiebreaker. *)
val compare_recommendation : recommended_action -> recommended_action -> int

(** {1 JSON serialisation} *)

(** Emit with [provenance = "derived"], [authoritative = false]. *)
val attention_item_to_yojson : attention_item -> Yojson.Safe.t

(** Emit with preview envelope, [provenance = "fallback"],
    [authoritative = false]. *)
val recommended_action_to_yojson :
  actor:string -> recommended_action -> Yojson.Safe.t

(** {1 Summary builders} *)

(** Sorted count + bad/warn breakdown + top item, JSON-encoded. *)
val summary_of_attention_items : attention_item list -> Yojson.Safe.t

(** Deduplicate by [(action, target_id, normalised reason)] keeping the
    highest-severity representative. *)
val dedup_recommendations : recommended_action list -> recommended_action list

val summary_of_recommendations :
  actor:string -> recommended_action list -> Yojson.Safe.t

(** {1 Target type normalisation} *)

(** Accepts [None] → [Ok "workspace"]; [Some raw] is trimmed + lowercased, and
    is accepted only when the result is the canonical ["workspace"] target
    type. Otherwise returns the canonical workspace-target validation error. *)
val normalize_digest_target_type : string option -> (string, string) result
