(** The built-in tool inventory and operator configuration reader. *)

type tool_result = Tool_result.result

val tool_inventory_json : Tool_dispatch.Snapshot.t -> Yojson.Safe.t
(** Includes every built-in inventory row, including non-public entries.
    The permissions and route flags come from one registry publication.
    Reuse only if both the registry and the rendered help are unchanged. *)

val dashboard_tools :
  public_names:(string -> string list) -> Yojson.Safe.t * Tool_unified.t
(** Inventory and usage report with the same catalog visibility and routes. *)

val handle_config : tool_name:string -> start_time:Tool_timing.started -> Yojson.Safe.t -> tool_result
(** [handle_config ~tool_name ~start_time args] returns the auth-config
    snapshot filtered by [args.category] (optional string).  Read-only. *)
