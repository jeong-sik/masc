open Masc_tui_core
open Masc_tui_protocol

let connector_name_page ~connector_id ~scope t =
  Runtime_state.Connector_names_map.find_opt (connector_id, scope) t.Runtime_state.connector_names
  |> Option.value ~default:Observed.unreported

let update_connector_name_page ~connector_id ~scope update t =
  let page = update (connector_name_page ~connector_id ~scope t) in
  { t with
    Runtime_state.connector_names = Runtime_state.Connector_names_map.add (connector_id, scope) page t.Runtime_state.connector_names }

let connector_target_names ~connector_id ~scope t =
  Observed.to_option (connector_name_page ~connector_id ~scope t)
  |> Option.fold ~none:[] ~some:(fun (page : Wire_connectors.connector_names_page) -> page.mappings)

let connector_channel_names ~connector_id =
  connector_target_names ~connector_id ~scope:Wire_connectors.Channel_names

let connector_channel_name ~connector_id ~channel_id t =
  List.find_map
    (fun (m : Wire_connectors.connector_name_mapping) ->
      if String.equal m.id channel_id then Some m.name else None)
    (connector_channel_names ~connector_id t)

let connector_bindings (c : Wire_connectors.connector_row) =
  match c.configured_bindings with
  | Some (Wire_connectors.Bindings_read bindings) -> bindings
  | Some (Wire_connectors.Bindings_unreadable _) | None -> []

type gateway_line =
  | Socket of Wire_connectors.connector_gateway
  | Trigger of string
  | Directory of Wire_connectors.server_directory
  | Bot_and_trigger of Wire_connectors.server_directory * string

let gateway_lines (c : Wire_connectors.connector_row) =
  match c.gateway with
  | None -> []
  | Some ({ trigger_policy; server_directory; _ } as gateway) -> (
      Socket gateway
      ::
      (match server_directory with
      | None -> [ Trigger trigger_policy ]
      | Some directory ->
          [ Directory directory; Bot_and_trigger (directory, trigger_policy) ]))

let filtered_connectors t =
  let cs =
    match Observed.to_option t.Runtime_state.connectors with
    | Some xs -> xs
    | None -> []
  in
  let q = String.trim t.Runtime_state.filter_query in
  if String.equal q "" then cs
  else
    List.filter
      (fun (c : Wire_connectors.connector_row) ->
        Text_util.contains_ci ~needle:q c.connector_id
        || Text_util.contains_ci ~needle:q c.display_name
        || List.exists
             (fun (b : Wire_connectors.connector_binding) ->
               let channel_name =
                 match b.target with
                 | Wire_connectors.Channel_target channel_id ->
                     connector_channel_name ~connector_id:c.connector_id
                       ~channel_id t
                 | Wire_connectors.Server_target _ -> None
               in
               Text_util.contains_ci ~needle:q (Wire_connectors.binding_target_id b.target)
               || Text_util.contains_ci ~needle:q b.keeper_name
               || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q)
                    channel_name)
             (connector_bindings c)
        ||
        match c.error with
        | Some err -> Text_util.contains_ci ~needle:q err
        | None -> false)
      cs

let keeps_binding_rows (c : Wire_connectors.connector_row) =
  Option.is_some c.configured_bindings

let bindable_connectors t = List.filter keeps_binding_rows (filtered_connectors t)

let selected_connector t =
  let cs = filtered_connectors t in
  List.nth_opt cs (Text_util.clamp_index (List.length cs) t.Runtime_state.connector_selected_index)

let selected_connector_binding t =
  Option.bind (selected_connector t) (fun c ->
    let bindings = connector_bindings c in
    List.nth_opt bindings
      (Text_util.clamp_index (List.length bindings) t.Runtime_state.connector_binding_selected_index))

(* A refresh can shrink the selected connector's binding list; the stored index
   stays on a row the screen draws. *)
let invalidate (t : Runtime_state.t) =
  { t with
    connectors = Observed.invalidate t.connectors;
    connector_generation = t.connector_generation + 1 }

let apply_connectors ~observed_at connectors t =
  let t =
    {
      t with
      Runtime_state.connectors =
        Observed.settle (Observed.answer ~observed_at connectors) t.Runtime_state.connectors;
    }
  in
  let length =
    match selected_connector t with
    | Some c -> List.length (connector_bindings c)
    | None -> 0
  in
  let connector_binding_selected_index =
    Text_util.clamp_index length t.Runtime_state.connector_binding_selected_index
  in
  {
    t with
    connector_binding_selected_index;
    Runtime_state.connector_binding_scroll_offset =
      Int.min t.Runtime_state.connector_binding_scroll_offset connector_binding_selected_index;
  }
