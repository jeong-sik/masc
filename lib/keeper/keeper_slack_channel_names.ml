module App_map = Map.Make (Slack_app)
module Names = Map.Make (String)
module Keepers = Map.Make (String)
module Channels = Set.Make (String)

type reader =
  | Own_app of { keeper_name : string }
  | Shared_app_keeper of { keeper_name : string }

(* Everything this process learned, behind one atomic, so a read never sees
   half an update and a writer never blocks a fiber. [reached] belongs to the
   shared app: for each Keeper, the channels the shared app passed it a
   message from. *)
type learned = {
  names : string Names.t App_map.t;
  reached : Channels.t Keepers.t;
}

let learned = Atomic.make { names = App_map.empty; reached = Keepers.empty }

let rec update change =
  let seen = Atomic.get learned in
  if not (Atomic.compare_and_set learned seen (change seen)) then update change

let names_of app learned =
  Option.value ~default:Names.empty (App_map.find_opt app learned.names)

let reached_of keeper_name learned =
  Option.value ~default:Channels.empty (Keepers.find_opt keeper_name learned.reached)

let app_of_reader = function
  | Own_app { keeper_name } -> Slack_app.Keeper_app { keeper_name }
  | Shared_app_keeper _ -> Slack_app.Shared

let displayable pairs =
  List.filter_map
    (fun (channel_id, name) ->
       let channel_id = String.trim channel_id in
       match Keeper_connector_names.sanitize_display_name name with
       | Some name when channel_id <> "" -> Some (channel_id, name)
       | Some _ | None -> None)
    pairs

let add_names ~app pairs learned =
  let names =
    List.fold_left
      (fun names (channel_id, name) -> Names.add channel_id name names)
      (names_of app learned) pairs
  in
  { learned with names = App_map.add app names learned.names }

let remember ~reader ~channel_id ~name =
  match displayable [ (channel_id, name) ] with
  | [] -> ()
  | (channel_id, _) :: _ as pairs ->
    update (fun learned ->
      let learned = add_names ~app:(app_of_reader reader) pairs learned in
      match reader with
      | Own_app _ -> learned
      | Shared_app_keeper { keeper_name } ->
        { learned with
          reached =
            Keepers.add keeper_name
              (Channels.add channel_id (reached_of keeper_name learned))
              learned.reached
        })

(* Whose a channel is for the shared app. The channel's own row, the one the
   shared app routes the channel's messages by, decides when there is one:
   a Keeper that once got a message from the channel loses it when the row
   moves to another Keeper, at the next read. A channel no row names is the
   Keeper's that the shared app passed a message from it. *)
let shared_names ~keeper_name ~reached ~(row : Channel_gate_binding_store.binding option) ~channel_id =
  match row with
  | Some { Channel_gate_binding_store.keeper_name = bound; _ } -> String.equal bound keeper_name
  | None -> Channels.mem channel_id reached

let recall ~reader ~channel_id =
  let learned = Atomic.get learned in
  match Names.find_opt channel_id (names_of (app_of_reader reader) learned) with
  | None -> None
  | Some _ as name -> (
    match reader with
    | Own_app _ -> name
    | Shared_app_keeper { keeper_name } ->
      (* A store that cannot be read gives no row here: routing reads the
         same file for every message and reports the failure there. *)
      let row =
        match Channel_gate_slack_state.read_bindings_result () with
        | Error _ -> None
        | Ok bindings -> Channel_gate_binding_store.find_binding_by_channel_id bindings ~channel_id
      in
      if shared_names ~keeper_name ~reached:(reached_of keeper_name learned) ~row ~channel_id
      then name
      else None)

let by_name (id_a, name_a) (id_b, name_b) =
  match String.compare name_a name_b with
  | 0 -> String.compare id_a id_b
  | order -> order

(* The binding rows are read once for the whole list, not once per
   channel as [recall] reads them. A person picks from this list, so a store
   that cannot be read is said rather than read as no binding. *)
let channels ~reader =
  let learned = Atomic.get learned in
  let named = Names.bindings (names_of (app_of_reader reader) learned) in
  let nameable =
    match reader with
    | Own_app _ -> Ok named
    | Shared_app_keeper { keeper_name } ->
      let reached = reached_of keeper_name learned in
      Result.map
        (fun bindings ->
           List.filter
             (fun (channel_id, (_ : string)) ->
                let row = Channel_gate_binding_store.find_binding_by_channel_id bindings ~channel_id in
                shared_names ~keeper_name ~reached ~row ~channel_id)
             named)
        (Channel_gate_slack_state.read_bindings_result ())
  in
  Result.map (List.sort by_name) nameable

let app_label = function
  | Slack_app.Shared -> "the shared Slack app"
  | Slack_app.Keeper_app { keeper_name } -> "the Slack app of keeper=" ^ keeper_name

(* Public first: the scope it needs ([channels:read]) is the one an app is
   more likely to hold. *)
let conversation_types = Slack_rest_client.[ Public_channel; Private_channel ]

let type_label = function
  | Slack_rest_client.Public_channel -> "public channels"
  | Slack_rest_client.Private_channel -> "private channels"

let forget app learned =
  { names = App_map.remove app learned.names
  ; reached =
      (match app with
       | Slack_app.Shared -> Keepers.empty
       | Slack_app.Keeper_app _ -> learned.reached)
  }

let learn ~app ~fetch_page =
  update (forget app);
  List.iter
    (fun types ->
       let rec read_from cursor =
         match fetch_page ~types ~cursor with
         | Error error ->
           Log.Keeper.warn "slack: %s could not read the names of its %s: %s"
             (app_label app) (type_label types)
             (Format.asprintf "%a" Slack_rest_client.pp_error error)
         | Ok { Slack_rest_client.channels; next_cursor } ->
           (match displayable channels with
            | [] -> ()
            | pairs -> update (add_names ~app pairs));
           (match next_cursor with
            | Some _ -> read_from next_cursor
            | None -> ())
       in
       read_from None)
    conversation_types
