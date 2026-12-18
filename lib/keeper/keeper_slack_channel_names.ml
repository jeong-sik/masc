module App_map = Map.Make (Slack_app)
module Names = Map.Make (String)

(* One persistent map per app behind one atomic, so a read never sees half an
   update and a writer never blocks a fiber. *)
let learned : string Names.t App_map.t Atomic.t = Atomic.make App_map.empty

let rec update change =
  let seen = Atomic.get learned in
  if not (Atomic.compare_and_set learned seen (change seen)) then update change

let names_of app apps = Option.value ~default:Names.empty (App_map.find_opt app apps)

let add ~app pairs =
  let pairs =
    List.filter_map
      (fun (channel_id, name) ->
         let channel_id = String.trim channel_id in
         match Keeper_connector_names.sanitize_display_name name with
         | Some name when channel_id <> "" -> Some (channel_id, name)
         | Some _ | None -> None)
      pairs
  in
  match pairs with
  | [] -> ()
  | _ :: _ ->
    update (fun apps ->
      let names =
        List.fold_left
          (fun names (channel_id, name) -> Names.add channel_id name names)
          (names_of app apps) pairs
      in
      App_map.add app names apps)

let remember ~app ~channel_id ~name = add ~app [ (channel_id, name) ]

let recall ~app ~channel_id = Names.find_opt channel_id (names_of app (Atomic.get learned))

let app_label = function
  | Slack_app.Shared -> "the shared Slack app"
  | Slack_app.Keeper_app { keeper_name } -> "the Slack app of keeper=" ^ keeper_name

(* Public first: the scope it needs ([channels:read]) is the one an app is
   more likely to hold. *)
let conversation_types = Slack_rest_client.[ Public_channel; Private_channel ]

let type_label = function
  | Slack_rest_client.Public_channel -> "public channels"
  | Slack_rest_client.Private_channel -> "private channels"

let learn ~app ~fetch_page =
  update (App_map.remove app);
  List.iter
    (fun types ->
       let rec read_from cursor =
         match fetch_page ~types ~cursor with
         | Error error ->
           Log.Keeper.warn "slack: %s could not read the names of its %s: %s"
             (app_label app) (type_label types)
             (Format.asprintf "%a" Slack_rest_client.pp_error error)
         | Ok { Slack_rest_client.channels; next_cursor } ->
           add ~app channels;
           (match next_cursor with
            | Some _ -> read_from next_cursor
            | None -> ())
       in
       read_from None)
    conversation_types
