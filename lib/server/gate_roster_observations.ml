module String_map = Set_util.StringMap

let candle_decay candle =
  match Candle_observe.decay_basis candle with
  | Some (Ok basis) -> Candle_decay_basis.to_json basis
  | None -> `Null
  | Some (Error reason) ->
    (* The same events just folded inside the observation, so this does
       not happen; the reader then reports a ready Candle without a basis. *)
    Log.Dashboard.warn "gate roster Candle decay basis unavailable: %s" reason;
    `Null
;;

(* The addresses that are not in memory are read together, in one job off the
   event loop. *)
let board_addresses config names =
  let cached, unread =
    List.partition_map
      (fun name ->
         match Keeper_board_address.read_cached_opt config name with
         | Some address -> Either.Left (name, address)
         | None -> Either.Right name)
      names
  in
  let read =
    match unread with
    | [] -> []
    | _ :: _ ->
      Eio_guard.run_in_systhread ~label:"gate-roster-board-addresses" (fun () ->
        List.map (fun name -> name, Keeper_board_address.read config name) unread)
  in
  String_map.of_list (cached @ read)
;;

let keeper_name row = Json_util.assoc_string_opt "name" row

let with_keeper_observations ~candle ~(config : Workspace.config) rows =
  let addresses = board_addresses config (List.filter_map keeper_name rows) in
  let equipment = Candle_observe.equipment candle in
  let account_revision = Candle_observe.account_revision_reader candle in
  let string_or_null = Json_util.option_to_yojson (fun value -> `String value) in
  let observed keeper address =
    let portrait =
      match equipment ~keeper with
      | Ok value -> Keeper_portrait_equipment.Ready value
      | Error reason -> Keeper_portrait_equipment.Unavailable reason
    in
    [ "board_address", Keeper_board_address.to_yojson address
    ; "portrait", Keeper_portrait_equipment.reading_to_json portrait
    ; "candle_balance_milli", string_or_null (Candle_observe.balance candle ~keeper)
    ; "candle_account_revision", string_or_null (account_revision ~keeper)
    ]
  in
  List.map
    (fun row ->
       match row, Option.bind (keeper_name row) (fun name ->
         Option.map (observed name) (String_map.find_opt name addresses)) with
       | `Assoc fields, Some observed ->
         `Assoc
           (observed
            @ List.filter (fun (key, _) -> not (List.mem_assoc key observed)) fields)
       | row, (Some _ | None) -> row)
    rows
;;

(* A detailed page holds its rows under [keepers]. A short or a named one
   holds them under [items], beside [keepers], the list of names. *)
let rows_key fields = if List.mem_assoc "items" fields then "items" else "keepers"

let add ~candle ~config = function
  | `Assoc fields ->
    let key = rows_key fields in
    `Assoc
      (("candle", Candle_observation.to_json (Candle_observe.summary candle))
       :: ("candle_decay", candle_decay candle)
       :: List.map
            (function
              | name, `List rows when String.equal name key ->
                name, `List (with_keeper_observations ~candle ~config rows)
              | field -> field)
            fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other -> other
;;
