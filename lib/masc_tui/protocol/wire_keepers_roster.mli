(** Keeper roster wire codecs: each Keeper's health, context, sandbox and candles. *)

open Masc_tui_core

val dashboard_keepers_path : string
(** [GET /graphql] path of [Query.keepers(fresh: true)]. *)

val dashboard_keeper_row_path : keeper:string -> string
(** [GET /graphql] path of [Query.keepers(fresh: true, name: $keeper)]. *)

type activation_mode =
  | Activation_manual
  | Activation_on_demand
  | Activation_autonomous

type keeper_health =
  | Keeper_healthy
  | Keeper_working
  | Keeper_idle
  | Keeper_degraded
  | Keeper_recovering
  | Keeper_failing
  | Keeper_paused
  | Keeper_offline
  | Keeper_booting

(** Why the server has no measured context ratio for a keeper's newest turn
    (the closed reason set of [context_metrics_unavailable_reason]). *)
type context_unavailable_reason =
  | Context_measurement_missing
  | Context_record_undecodable
  | Context_record_read_failed
  | Context_record_without_usage
  | Context_trace_mismatch
  | Context_cumulative_usage
  | Context_turn_total_usage
  | Context_usage_scope_unavailable
  | Context_tokens_exceed_window
  | Context_input_estimate
  | Context_input_provenance_unavailable

(** The server's context projection for a keeper's newest turn record.
    [Context_measured] is a dispatched request's provider-reported input;
    [ratio] is [None] when no window was reported. [Context_not_measured]
    carries the reason and, for an estimated input, the server's estimate. *)
type context_reading =
  | Context_measured of {
      ratio : float option;
      tokens : int;
      window : int option;
      absolute_turn : int option;
      measured_at_unix : float option;
    }
  | Context_not_measured of {
      reason : context_unavailable_reason;
      estimated_ratio : float option;
    }

(** What a Keeper runs on. [Runtime_not_loaded] is the server's own state: it
    has loaded no runtime, so no Keeper runs. *)
type keeper_runtime =
  | Runs_on of string
  | Runtime_unassigned
  | Runtime_not_loaded

type keeper_summary = {
  name : string;
  group : string option;
  company : string;
  health : keeper_health;
  paused : bool;
  keepalive_running : bool;
  activation_mode : activation_mode;
  runtime : keeper_runtime;
  model_id : string option;
  current_task_id : string option;
  context : context_reading Observed.t;
      (** [Unreported] when the row has no [context_provenance]. *)
  total_turns : int Observed.t;
  last_turn_at_unix : float option;
  active_turn : Wire_keeper_turns.active_turn option;
}

val keeper_runtime_id : keeper_summary -> string option

(** A roster row whose effective meta did not read: the server sends only the
    name and [effective_meta_error.message]. *)
type unreadable_keeper = {
  name : string;
  reason : string;
}

(** What a Keeper declared in config and never started still needs before
    it can start (server [Keeper_declared_roster.requirement]). *)
type preparation_requirement =
  | Runtime_check_required
  | Sandbox_check_required
  | Declaration_invalid

(** A roster row for a Keeper declared in config that has never started:
    the server sends its name, [declaration_only = true] and
    [preparation_requirements], and no runtime, health or activation
    fields. *)
type declared_keeper = {
  name : string;
  requirements : preparation_requirement list;
  boot_refusal : string option;
      (** Why the server refused to start it. [None] when it did not try. *)
}

type keepers_roster = {
  keepers : keeper_summary list;
  unreadable : unreadable_keeper list;
  declared : declared_keeper list;
}

type keeper_sandbox_profile =
  | Profile_microvm
  | Profile_remote_ssh
  | Profile_docker
  | Profile_other of string

val sandbox_profile_label : keeper_sandbox_profile -> string

type candle_supply = {
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
}

(** The top-level [candle] object (Candle_observation): only a ready ledger
    carries a supply. *)
type candle_observation =
  | Candle_off
  | Candle_disabled of { reason : string }
  | Candle_ready of candle_supply

type keeper_roster_extras = {
  sandbox_profiles : (string * keeper_sandbox_profile) list;
  candle_balances_milli : (string * int) list;
  candle_summary : candle_observation option;
  turn_pulses : (string * Wire_turn_pulse.turn_pulse) list;
  diagnostics : (string * Wire_keeper_diagnostics.keeper_diagnostics) list;
  roster_total : int option;
  roster_truncated : bool;
}

type keeper_row_extras = {
  sandbox_profile : keeper_sandbox_profile option;
  balance_milli : int option;
  pulse : Wire_turn_pulse.turn_pulse option;
  diagnostics : Wire_keeper_diagnostics.keeper_diagnostics option;
}

type named_roster_row =
  | Listed of keeper_summary * keeper_row_extras
  | Unreadable of unreadable_keeper * keeper_row_extras
  | Declared_only of declared_keeper * keeper_row_extras
  | Not_listed

val classify_company_single : group:string option -> string -> string option
(** Deployment-neutral group resolver: honors trimmed explicit [group]
    metadata from [keeper.group] TOML, returning [None] when absent or blank so
    {!Keeper_companies.group_by_company} groups ungrouped Keepers under
    ["Other"]. *)

val keeper_health_of_string : string -> keeper_health option

val activation_mode_of_string : string -> activation_mode option

val decode_keepers_roster_snapshot :
  observed_at:Clock.Mono.t -> Yojson.Safe.t ->
  (keepers_roster * keeper_roster_extras option * string option, string) result
(** Parse the full response once for the roster, optional extras and observer
    identity. A failure in the companion metadata leaves the roster usable. *)

val decode_keepers_roster :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (keepers_roster, string) result
(** Decode [Query.keepers] GraphQL response: [KeeperRosterDeclared] decodes
    into [declared], [KeeperRosterUnreadable] into [unreadable], and
    [KeeperRosterReady] into [keepers]. *)

val decode_keepers_roster_extras :
  Yojson.Safe.t -> (keeper_roster_extras, string) result
(** Decode companion metadata ([meta.sandboxProfile] or an unreadable
    row's stored [persistedMeta.sandboxProfile], [candleBalanceMilli],
    diagnostics, [recentTurns] pulses, and top-level [candle] summary) from
    [Query.keepers]. *)

val roster_observer_instance_id : Yojson.Safe.t -> string option
(** Workspace owner of the captured gate roster. [None] leaves reads fleet-wide. *)

val decode_named_roster_row :
  keeper:string -> observer_instance_id:string -> observed_at:Clock.Mono.t -> Yojson.Safe.t ->
  (named_roster_row * candle_observation option, string) result
(** Every present row carries the same extras as in the full roster.
    A missing Candle projection conveys no Gate balance access. *)
