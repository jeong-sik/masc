module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)
open Graphql_goal_activity

type graphql_agent_status =
  | Gas_active
  | Gas_busy
  | Gas_listening
  | Gas_inactive
[@@deriving enumerate]

let graphql_agent_status_of = function
  | Masc_domain.Active -> Gas_active
  | Masc_domain.Busy -> Gas_busy
  | Masc_domain.Listening -> Gas_listening
  | Masc_domain.Inactive -> Gas_inactive

let graphql_agent_status_name = function
  | Gas_active -> "ACTIVE"
  | Gas_busy -> "BUSY"
  | Gas_listening -> "LISTENING"
  | Gas_inactive -> "INACTIVE"

type graphql_mcp_client_source =
  | Gmcs_agent_record
  | Gmcs_workspace_state
  | Gmcs_keeper_registry
[@@deriving enumerate]

let graphql_mcp_client_source_of = function
  | Workspace.Agent_record -> Gmcs_agent_record
  | Workspace.Workspace_state -> Gmcs_workspace_state
  | Workspace.Keeper_registry -> Gmcs_keeper_registry

let graphql_mcp_client_source_name = function
  | Gmcs_agent_record -> "AGENT_RECORD"
  | Gmcs_workspace_state -> "WORKSPACE_STATE"
  | Gmcs_keeper_registry -> "KEEPER_REGISTRY"

type mcp_clients_snapshot = {
  mcp_generated_at : string;
  mcp_clients : (Masc_domain.agent * Workspace.agent_source) list;
  mcp_read_failures : string list;
}

let agent_status_typ =
  Schema.enum "AgentStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (graphql_agent_status_name v) ~value:v)
         all_of_graphql_agent_status)

let mcp_client_source_typ =
  Schema.enum "McpClientSource"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (graphql_mcp_client_source_name v) ~value:v)
         all_of_graphql_mcp_client_source)

let mcp_client_typ =
  Schema.obj (Graphql_node_ref.type_name Graphql_node_ref.Mcp_client_node)
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            Graphql_node_ref.encode (Graphql_node_ref.Mcp_client a.name))
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.name)
      ; Schema.field "agentType"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.agent_type)
      ; Schema.field "keeperName"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            Option.bind a.meta (fun m -> m.keeper_name))
      ; Graphql_node_ref.keeper_field Graphql_entity_graph.keeper_edge
          (fun ((a : Masc_domain.agent), _) ->
            Option.bind a.meta (fun m -> m.keeper_name))
      ; Schema.field "keeperId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            Option.bind a.meta (fun m -> m.keeper_id))
      ; Schema.field "status"
          ~typ:(Schema.non_null agent_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) ->
            graphql_agent_status_of a.status)
      ; Schema.field "source"
          ~typ:(Schema.non_null mcp_client_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_, (source : Workspace.agent_source)) ->
            graphql_mcp_client_source_of source)
      ; Schema.field "currentTask"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.current_task)
      ; Schema.field "sessionBoundAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ row ->
            Option.map (fun (agent : Masc_domain.agent) -> agent.session_bound_at) (Workspace.recorded_agent row))
      ; Schema.field "lastSeen"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ row ->
            Option.map (fun (agent : Masc_domain.agent) -> agent.last_seen) (Workspace.recorded_agent row))
      ; Schema.field "capabilities"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ ((a : Masc_domain.agent), _) -> a.capabilities)
      ; Schema.io_field "keeperGroup"
          ~typ:Graphql_keeper_groups.keeper_group_typ
          ~args:Arg.[]
          ~resolve:(fun info ((a : Masc_domain.agent), _) ->
            match Graphql_keeper_groups.keeper_group_node.Graphql_nodes.authorize info.ctx with
            | Error msg -> Error msg
            | Ok live ->
                (match Graphql_request_context.consume_entity_edge_budget live 1 with
                 | Error msg -> Error msg
                 | Ok () ->
                     (match Option.bind a.meta (fun m -> m.keeper_name) with
                      | None -> Ok None
                      | Some keeper_name ->
                          (match Graphql_nodes.read_keeper_groups live with
                           | Error detail -> Error (Gql_field_error.Failed detail)
                           | Ok kg ->
                               (match
                                  StringMap.find_opt keeper_name kg.Graphql_request_context.mkg_by_keeper
                                with
                                | None -> Ok None
                                | Some (g : Graphql_request_context.keeper_group_row) ->
                                    Graphql_node_ref.(
                                      answer_one
                                        (Graphql_keeper_groups.keeper_group_node.Graphql_nodes.load live
                                           (Keeper_group_ref.of_group_name
                                              g.Graphql_request_context.group_name))))))))
      ]

let mcp_client_node =
  Graphql_nodes.make_node_entry Graphql_node_ref.Mcp_client_node ~load:Graphql_nodes.load_mcp_client_node
    mcp_client_typ

let mcp_clients_snapshot_typ =
  Schema.obj "McpClientsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : mcp_clients_snapshot) -> s.mcp_generated_at)
      ; Schema.field "clients"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null mcp_client_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : mcp_clients_snapshot) -> s.mcp_clients)
      ; Schema.field "readFailures"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : mcp_clients_snapshot) -> s.mcp_read_failures)
      ]
