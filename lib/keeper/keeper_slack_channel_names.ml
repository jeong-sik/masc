module Names = Map.Make (String)
module Keepers = Map.Make (String)
module Cursors = Set.Make (String)

(* Each opening owns a fresh map, even if both the Keeper and the workspace
   are unchanged. An outstanding read can only write to the map it started on. *)
type directory =
  { keeper_name : string
  ; team_id : string
  ; names : string Names.t Atomic.t
  }

let running : directory Keepers.t Atomic.t = Atomic.make Keepers.empty

let rec update cell change =
  let seen = Atomic.get cell in
  if not (Atomic.compare_and_set cell seen (change seen)) then update cell change

let open_app ~keeper_name ~team_id =
  let app = { keeper_name; team_id; names = Atomic.make Names.empty } in
  update running (Keepers.add keeper_name app);
  app

let close app =
  update running (Keepers.update app.keeper_name (function
    | Some current when current.names == app.names -> None
    | other -> other))

let current keeper_name = Keepers.find_opt keeper_name (Atomic.get running)

let for_app ~keeper_name ~team_id =
  match current keeper_name with
  | Some app when String.equal app.team_id team_id -> Some app
  | Some _ | None -> None

let displayable pairs =
  List.filter_map
    (fun (channel_id, name) ->
       let channel_id = String.trim channel_id in
       match Keeper_connector_names.sanitize_display_name name with
       | Some name when channel_id <> "" -> Some (channel_id, name)
       | Some _ | None -> None)
    pairs

let add_names app pairs =
  match displayable pairs with
  | [] -> ()
  | _ :: _ as entries ->
    update app.names (fun names ->
      List.fold_left
        (fun names (channel_id, name) -> Names.add channel_id name names)
        names entries)

let remember app ~channel_id ~name = add_names app [ channel_id, name ]

let lookup app ~channel_id = Names.find_opt channel_id (Atomic.get app.names)

let recall ~keeper_name ~channel_id =
  Option.bind (current keeper_name) (fun app -> lookup app ~channel_id)

let by_name (id_a, name_a) (id_b, name_b) =
  match String.compare name_a name_b with
  | 0 -> String.compare id_a id_b
  | order -> order

let channels ~keeper_name =
  match current keeper_name with
  | None -> []
  | Some app -> List.sort by_name (Names.bindings (Atomic.get app.names))

(* Public first: the scope it needs ([channels:read]) is the one an app is
   more likely to hold. *)
let conversation_types = Slack_rest_client.[ Public_channel; Private_channel ]

let type_label = function
  | Slack_rest_client.Public_channel -> "public channels"
  | Slack_rest_client.Private_channel -> "private channels"

let learn app ~fetch_page =
  List.iter
    (fun types ->
       let rec read_from seen cursor =
         match fetch_page ~types ~cursor with
         | Error error ->
           Log.Keeper.warn "slack: the Slack app of keeper=%s could not read the names of its %s: %s"
             app.keeper_name (type_label types)
             (Format.asprintf "%a" Slack_rest_client.pp_error error)
         | Ok { Slack_rest_client.channels; next_cursor } ->
           add_names app channels;
           (match next_cursor with
            | Some next when Cursors.mem next seen ->
              Log.Keeper.warn "slack: repeated cursor reading %s for keeper=%s"
                (type_label types) app.keeper_name
            | Some next -> read_from (Cursors.add next seen) next_cursor
            | None -> ())
       in
       read_from Cursors.empty None)
    conversation_types
