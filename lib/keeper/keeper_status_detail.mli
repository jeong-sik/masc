(** Single-keeper status detail handler.

    Owns the [keeper_status] tool dispatch; this module handles the
    per-keeper detail view.

    Runtime diagnostics and dispatch helpers stay private. *)

type tool_result = Keeper_types_profile.tool_result

(** Sort order for tail-window projections (metrics / trajectory). *)
type tail_order = Keeper_status_options_defaults.tail_order =
  | Oldest_first
  | Newest_first

(** Whether a keeper with this (possibly alias-spelled) name exists, using
    the same candidate spellings and effective-meta read as the status
    resolver. [Ok false] covers unknown and invalid names; [Error] is a
    store read failure. *)
val keeper_exists_config :
  config:Workspace.config -> string -> (bool, string) result

val kata_name_observation_config :
  config:Workspace.config -> keeper_name:string -> timeout_sec:float ->
  (Yojson.Safe.t, string) result
(** Resolve the same effective Keeper as status, then perform only the
    separate Kata name observation. *)

(** Variant labels used in tool-input enum schemas. *)
val valid_tail_order_strings : string list

(** ctx-free entry point for keeper_dispatch_ref path.

    The answer is what [keeper_caller] may read of the Keeper. Without
    [Private_read] it says whether the Keeper runs, when it last did and how it
    is set; without [Sandbox_or_stop] it leaves out [sandbox_live] and
    [execution_context], and the internal history and evidence paths of
    [storage_paths], whose other paths follow [Private_read]. [withheld] names the parts left
    out, one inside another as [proactive.last_reason]. A call without a caller
    is judged by {!Keeper_access.default_in_process_caller}. *)
val handle_keeper_status_config :
  ?keeper_caller:Keeper_access.caller ->
  config:Workspace.config -> agent_name:string -> Yojson.Safe.t -> tool_result

module For_testing : sig
  val next_request :
    fast:bool -> include_context:bool ->
    forecast:(unit -> (Yojson.Safe.t, string) result) -> Yojson.Safe.t
end
