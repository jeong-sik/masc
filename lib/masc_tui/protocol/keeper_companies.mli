(** Which company each Keeper belongs to, and what each company adds up to. *)

open Masc_tui_core

type attention_bucket =
  | Bucket_asks
  | Bucket_approvals
  | Bucket_confirmations

type attention_item = {
  id : string;
  bucket : attention_bucket;
  kind : Health.attention_kind;
  title : string;
  summary : string;
  created_at_unix : float option;
  keeper : string option;
}

type charge = No_turns | Measured of float | Incomplete
type daily_costs = (string * charge) list Observed.t

type company_group = {
  company : string;
  keepers : Wire_keepers_roster.keeper_summary list;
  running_count : int;
  working_count : int;
  failing_count : int;
  paused_count : int;
  attention_count : int;
  microvm_count : int;
  ssh_count : int;
  docker_count : int;
  turns_24h : int;
  turns_complete : bool;
  cost_24h_usd : float Observed.t;
  sparkline_24h : float list;
}

val group_cost :
  daily_costs -> Wire_keepers_roster.keeper_summary list -> float Observed.t
(** Every member needs a distinct, readable row. Keep a measured zero,
    skip owners with no turns, and require at least one measurement.
    Preserve the age and freshness of the window. *)

val total_cost : daily_costs -> float Observed.t
(** Apply the same rule to all owners in the response. *)

val group_by_company :
  ?attention:attention_item list ->
  ?sandbox_profiles:(string * Wire_keepers_roster.keeper_sandbox_profile) list ->
  ?keeper_costs_24h:daily_costs ->
  ?now_unix:float ->
  ?turn_pulses:(string * Wire_turn_pulse.turn_pulse) list ->
  Wire_keepers_roster.keeper_summary list ->
  company_group list
(** Group Keepers strictly by explicit server [keeper.group] metadata
    (trimmed, falling back to ["Other"] when absent or blank), matching
    Dashboard [keeper-group.ts]. Enriched with infra mix, 24h turn counts,
    24h USD cost rollup, and aggregated 24h sparkline. Named groups sort
    alphabetically with ["Other"] last. *)
