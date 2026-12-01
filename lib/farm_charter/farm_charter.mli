(** Strict TOML parser for externalized Multi-Corporation Farm configuration.

    Enforces [strict_parse_no_default] and [closed_sum_over_string]: missing
    fields, unknown keys or unknown sandbox tiers fail deterministically rather
    than falling back to hidden magic constants in OCaml code. *)

type sandbox_tier =
  | Tier_remote_ssh_multitenant
  | Tier_microvm_firecracker
  | Tier_docker_fallback

val sandbox_tier_to_string : sandbox_tier -> string

type cognitive_routing = {
  system1_max_latency_ms : int;
  system2_escalate_uncertainty_bps : int;
  system2_panel_quorum : int;
}

type remote_ssh_tenancy = {
  shim_install_template : string;
  config_template : string;
  prefer_tier : sandbox_tier;
  fallback_tier : sandbox_tier;
}

type corp_seed = {
  corp_id : string;
  display_name : string;
  mission_prompt_ref : string;
  authorized_shares : int;
  governance_quorum_bps : int;
}

type t = {
  world_id : string;
  wit_catalog_ref : string;
  salience_policy : Attention_scheduler.Salience_queue.policy;
  cognitive : cognitive_routing;
  ssh_tenancy : remote_ssh_tenancy;
  corporations : corp_seed list;
}

type error =
  | Toml_syntax of string
  | Missing_key of string
  | Wrong_type of string
  | Unknown_key of string
  | Invalid_enum of {
      key : string;
      value : string;
    }
  | Invalid_salience of Attention_scheduler.Salience_queue.error
  | Empty_corporations

val error_to_string : error -> string
val of_toml_string : string -> (t, error) result
val to_yojson : t -> Yojson.Safe.t
