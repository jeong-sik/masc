open Masc_tui_core
open Masc_tui_protocol

let apply_mcp_clients ~observed_at
    (snapshot : Wire_mcp_clients.mcp_clients_snapshot) t =
  {
    t with
    Runtime_state.mcp_clients =
      Observed.settle (Observed.answer ~observed_at snapshot) t.Runtime_state.mcp_clients;
  }

let mcp_client_read_failures t =
  match Observed.to_option t.Runtime_state.mcp_clients with
  | Some (snap : Wire_mcp_clients.mcp_clients_snapshot) -> snap.read_failures
  | None -> []

let filtered_mcp_clients t =
  let items =
    match Observed.to_option t.Runtime_state.mcp_clients with
    | Some (snap : Wire_mcp_clients.mcp_clients_snapshot) -> snap.clients
    | None -> []
  in
  let q = String.trim t.Runtime_state.filter_query in
  if String.equal q "" then items
  else
    List.filter
      (fun (c : Wire_mcp_clients.mcp_client_row) ->
        Text_util.contains_ci ~needle:q c.name
        || Text_util.contains_ci ~needle:q c.agent_type
        || Text_util.contains_ci ~needle:q c.status
        || (match c.keeper_name with
            | Some k -> Text_util.contains_ci ~needle:q k
            | None -> false)
        || List.exists (Text_util.contains_ci ~needle:q) c.capabilities)
      items

let apply_mcp_tools_list ~observed_at tools t =
  {
    t with
    Runtime_state.mcp_tools_list =
      Observed.settle (Observed.answer ~observed_at tools) t.Runtime_state.mcp_tools_list;
  }

let mcp_tool_schema_for ~name t =
  match Observed.to_option t.Runtime_state.mcp_tools_list with
  | None -> None
  | Some xs ->
      List.find_opt
        (fun (e : Wire_mcp_tools.mcp_tool_schema_entry) ->
          String.equal e.name name)
        xs

let apply_mcp_call_result ~observed_at res t =
  {
    t with
    Runtime_state.mcp_call_result =
      Observed.settle (Observed.answer ~observed_at res) t.Runtime_state.mcp_call_result;
  }

let next_mcp_rpc_id t =
  let id = t.Runtime_state.mcp_next_rpc_id in
  ({ t with Runtime_state.mcp_next_rpc_id = id + 1 }, id)
