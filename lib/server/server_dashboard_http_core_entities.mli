val dashboard_shell_status_json : Workspace.config -> Yojson.Safe.t
val dashboard_tasks_safe : Workspace.config -> Masc_domain.task list
val dashboard_agents_safe : Workspace.config -> Masc_domain.agent list

val dashboard_general_agent_count_light : Workspace.config -> int
(** Cheap active non-keeper agent count for [/api/v1/dashboard/shell?light=true].
    Reads only the small status/type summary fields instead of materializing
    full agent records or running repair. *)

val dashboard_general_agent_count : Masc_domain.agent list -> int
val provider_capacity_json : unit -> Yojson.Safe.t
