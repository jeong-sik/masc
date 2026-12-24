(** Tool catalog wire codecs: every tool, its use, and the tools one Keeper is given. *)

open Masc_tui_core

val dashboard_tools_path : ?keeper:string -> unit -> string

(** One tool row's reading of a field the server sends per tool. *)
type 'a tool_field =
  | Field_reported of 'a
  | Field_not_reported
      (** The row has no such field, or it is [null]. *)
  | Field_unreadable of string
      (** The field is there but holds a value this TUI does not know. The
          message names the field and what arrived. The row itself still
          decodes. *)

(** [Tool_catalog.visibility] as the server writes it in [visibility]. *)
type tool_visibility = Visibility_default | Visibility_hidden

val tool_visibility_to_wire : tool_visibility -> string
(** ["default"] / ["hidden"], the server's [Tool_catalog.visibility_to_string]. *)

type tool_observation = {
  observed_at : Clock.Mono.t;
  calls : int;
  failures : int;
  deferred : int;
  duration_observed_count : int;
  p95_ms : float option;
}

type tool_catalog_entry = {
  name : string;
  backend_name : string;
  description : string option;
  public_names : string list;
  observation : tool_observation option;
  direct_call_allowed : bool option;
  surfaces : string list;
  domain : string;
  family : string option;
  doc_refs : string list;
  visibility : tool_visibility tool_field;  (** From [visibility]. *)
  required_permission : Masc_domain.permission tool_field;
      (** From [requiredPermission], read with
          {!Masc_domain.permission_of_string}. *)
}

(** Each alias refers to its backend's observation. No usage is
    [Unreported]. Zero observed calls are known; no settled outcome
    or no measured duration gives [Absent] for that statistic. *)
val tool_calls : tool_catalog_entry -> int Observed.t

val tool_failure_percent : tool_catalog_entry -> float Observed.t

val tool_p95 : tool_catalog_entry -> float Observed.t

type effective_keeper_tool_entry = {
  name : string;
  origin : string;
}

type effective_keeper_surface =
  | Keeper_surface_unavailable of {
      keeper_name : string;
      reason : string;
      detail : string;
    }
  | Keeper_surface_available of {
      keeper_name : string;
      runtime_id : string;
      tool_delivery : string;
      tool_surface_bytes : int;
      skill_tool_surface_bytes : int;
      skill_discovery_bytes : int;
      skill_body_bytes : int;
      tool_surface_sha256 : string option;
      tools : effective_keeper_tool_entry list;
      skills_left_out : string list;
      lane_addon_conflicts : string list;
    }

type tools_dashboard_snapshot = {
  entries : tool_catalog_entry list;
  total_calls : int;
  distinct_tools_called : int;
  registered_count : int;
  effective_keeper_surface : effective_keeper_surface option;
}

val decode_tools_dashboard :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (tools_dashboard_snapshot, string) result
