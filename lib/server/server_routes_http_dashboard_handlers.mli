(** Dashboard HTTP handler bodies extracted from the dashboard route table. *)

val handle_broadcast :
  Mcp_server.server_state -> string -> Http_reqd.t -> string -> unit
(** Handle dashboard broadcast POST bodies. *)

val handle_dashboard_link_previews :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Handle dashboard link-preview POST bodies. *)

val handle_dashboard_link_preview_thumbnail :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit

val handle_dashboard_task_history :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Handle dashboard task-history requests. *)
val handle_dashboard_task_history_page :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Read one source-bound continuation page without the legacy slice cache. *)

val handle_dashboard_workspace :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
(** Handle dashboard workspace requests. *)
