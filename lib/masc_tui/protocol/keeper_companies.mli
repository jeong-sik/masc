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
  cost_24h_usd : float;
  sparkline_24h : float list;
}

val group_by_company :
  ?attention:attention_item list ->
  ?sandbox_profiles:(string * Wire_keepers_roster.keeper_sandbox_profile) list ->
  ?keeper_costs_24h:(string * float) list ->
  ?now_unix:float ->
  ?turn_pulses:(string * Wire_turn_pulse.turn_pulse) list ->
  Wire_keepers_roster.keeper_summary list ->
  company_group list
(** Group Keepers by explicit [keeper.group] metadata (falling back to shared
    dash-prefix families when 2+ keepers share a prefix, otherwise ["Other"]),
    enriched with infra mix, 24h turn counts, 24h USD cost rollup, and
    aggregated 24h sparkline. Named groups sort alphabetically with ["Other"]
    last. *)

val count_companies : Wire_keepers_roster.keeper_summary list -> int
(** Count distinct company groups produced by {!group_by_company} without
    sorting members or aggregating sparklines/costs. *)
