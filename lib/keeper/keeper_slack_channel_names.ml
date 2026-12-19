module Names = Map.Make (String)
module Keepers = Map.Make (String)

(* Everything this process learned, by Keeper, behind one atomic, so a read
   never sees half an update and a writer never blocks a fiber. *)
let learned : string Names.t Keepers.t Atomic.t = Atomic.make Keepers.empty

let rec update change =
  let seen = Atomic.get learned in
  if not (Atomic.compare_and_set learned seen (change seen)) then update change

let names_of keeper_name learned =
  Option.value ~default:Names.empty (Keepers.find_opt keeper_name learned)

let displayable pairs =
  List.filter_map
    (fun (channel_id, name) ->
       let channel_id = String.trim channel_id in
       match Keeper_connector_names.sanitize_display_name name with
       | Some name when channel_id <> "" -> Some (channel_id, name)
       | Some _ | None -> None)
    pairs

let add_names ~keeper_name pairs learned =
  let names =
    List.fold_left
      (fun names (channel_id, name) -> Names.add channel_id name names)
      (names_of keeper_name learned) pairs
  in
  Keepers.add keeper_name names learned

let remember ~keeper_name ~channel_id ~name =
  match displayable [ (channel_id, name) ] with
  | [] -> ()
  | _ :: _ as pairs -> update (add_names ~keeper_name pairs)

let recall ~keeper_name ~channel_id =
  Names.find_opt channel_id (names_of keeper_name (Atomic.get learned))

let by_name (id_a, name_a) (id_b, name_b) =
  match String.compare name_a name_b with
  | 0 -> String.compare id_a id_b
  | order -> order

let channels ~keeper_name =
  List.sort by_name (Names.bindings (names_of keeper_name (Atomic.get learned)))

(* Public first: the scope it needs ([channels:read]) is the one an app is
   more likely to hold. *)
let conversation_types = Slack_rest_client.[ Public_channel; Private_channel ]

let type_label = function
  | Slack_rest_client.Public_channel -> "public channels"
  | Slack_rest_client.Private_channel -> "private channels"

let learn ~keeper_name ~fetch_page =
  update (Keepers.remove keeper_name);
  List.iter
    (fun types ->
       let rec read_from cursor =
         match fetch_page ~types ~cursor with
         | Error error ->
           Log.Keeper.warn "slack: the Slack app of keeper=%s could not read the names of its %s: %s"
             keeper_name (type_label types)
             (Format.asprintf "%a" Slack_rest_client.pp_error error)
         | Ok { Slack_rest_client.channels; next_cursor } ->
           (match displayable channels with
            | [] -> ()
            | pairs -> update (add_names ~keeper_name pairs));
           (match next_cursor with
            | Some _ -> read_from next_cursor
            | None -> ())
       in
       read_from None)
    conversation_types
