(** GetStatus unary handler. *)

open Grpc_svc_common

module T = Masc_grpc_types

(** GetStatus handler: return current workspace state. *)
let handle_get_status (workspace_config : Workspace_utils_backend_setup.config) (_bytes : string)
  : string
  =
  let agents =
    Workspace.get_all_agents workspace_config
    |> List.map (fun (agent : Masc_domain.agent) ->
      ({ T.name = agent.name
       ; status = Masc_domain.agent_status_to_string agent.status
       ; capabilities = agent.capabilities
       ; last_heartbeat_ms = ms_of_iso agent.last_seen
       ; session_bound_at_ms = ms_of_iso agent.session_bound_at
       ; current_task_id = Option.value ~default:"" agent.current_task
       }
       : T.agent_info))
  in
  let tasks = Workspace.get_tasks_safe workspace_config |> List.map task_info_of_task in
  let message_count =
    List.length (Workspace.get_all_messages_raw workspace_config ~since_seq:0)
  in
  T.StatusResponse.(
    to_bytes { agents; tasks; message_count; workspace_path = workspace_config.base_path })
;;
