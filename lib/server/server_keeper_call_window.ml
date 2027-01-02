type selection = All | Connector_calls | Connector_failures
type t = Recent | Between of float * float * selection | Turn of Ids.Turn_ref.t

let parse req =
  let query = Uri.query (Uri.of_string req.Httpun.Request.target) in
  let parameters key = List.filter_map (fun (k, vs) -> if String.equal k key then Some vs else None) query in
  let between selection =
    Result.map (fun (first, last) -> Between (first, last, selection)) (Server_utils.unix_window req)
  in
  match parameters "turn_ref", parameters "from", parameters "until", parameters "selection" with
  | [], [], [], [] -> Ok Recent
  | [], [ [_] ], [ [_] ], [] -> between All
  | [], [ [_] ], [ [_] ], [ ["connector_calls"] ] -> between Connector_calls
  | [], [ [_] ], [ [_] ], [ ["connector_failures"] ] -> between Connector_failures
  | [ [value] ], [], [], [] ->
    (match Ids.Turn_ref.of_string value with
     | Some turn when String.equal (Ids.Turn_ref.to_string turn) value -> Ok (Turn turn)
     | Some _ | None -> Error "invalid turn_ref")
  | _ -> Error "expected one turn_ref or a period with an optional connector selection"
;;

type page =
  { rows : Keeper_tool_call_view.row list
  ; scanned : int
  ; health : string
  ; window : (string * Yojson.Safe.t) list
  }

type error = Missing_turn | Unavailable of string

let page ?(fields = []) (found : Keeper_tool_call_window.t) =
  let window =
    `Assoc
      ([ "from", `Float found.from
       ; "until", `Float found.until
       ; "truncated", `Bool found.truncated
       ]
       @ fields)
  in
  { rows = found.rows; scanned = found.count; health = found.status.health
  ; window = [ "window", window ]
  }
;;

let read ~config ~keeper_name ~limit selection =
  let open Result.Syntax in
  let available result =
    Result.map_error
      (fun error -> Unavailable (Keeper_tool_call_view.error_message error))
      result
  in
  match selection with
  | Recent ->
    let* recent = available (Keeper_tool_call_view.read_page ~config ~keeper_name ~limit) in
    Ok
      { rows = recent.rows; scanned = recent.count; health = recent.status.health; window = [] }
  | Between (from, until, All) ->
    let* found =
      available (Keeper_tool_call_window.between ~config ~keeper_name ~from ~until ~limit)
    in
    Ok (page found)
  | Between (from, until, Connector_calls) ->
    let* found =
      available (Keeper_tool_call_window.connector_calls ~config ~keeper_name ~from ~until ~limit)
    in
    Ok (page ~fields:[ "scope", `String "connector_calls" ] found)
  | Between (from, until, Connector_failures) ->
    let* found =
      available
        (Keeper_tool_call_window.connector_failures ~config ~keeper_name ~from ~until ~limit)
    in
    Ok (page ~fields:[ "scope", `String "connector_failures" ] found)
  | Turn turn_ref ->
    let* found =
      available (Keeper_tool_call_window.of_turn ~config ~keeper_name ~turn_ref ~limit)
    in
    (match found with
     | None -> Error Missing_turn
     | Some { window; clock_reversed; turn_ref = _ } ->
       Ok
         (page
            ~fields:[ "scope", `String "turn"; "clock_reversed", `Bool clock_reversed ]
            window))
;;
