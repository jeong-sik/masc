type t = Recent | Between of float * float | Turn of Ids.Turn_ref.t

let parse req =
  let query = Uri.query (Uri.of_string req.Httpun.Request.target) in
  let parameters key = List.filter_map (fun (k, vs) -> if String.equal k key then Some vs else None) query in
  match parameters "turn_ref", parameters "from", parameters "until" with
  | [], [], [] -> Ok Recent
  | [], [ [_] ], [ [_] ] ->
    Result.map (fun (first, last) -> Between (first, last)) (Server_utils.unix_window req)
  | [ [value] ], [], [] ->
    (match Ids.Turn_ref.of_string value with
     | Some turn when String.equal (Ids.Turn_ref.to_string turn) value -> Ok (Turn turn)
     | Some _ | None -> Error "invalid turn_ref")
  | _ -> Error "expected one turn_ref or both from and until"
;;

type page =
  { rows : Yojson.Safe.t list
  ; period : (float * float) option
  ; window : (string * Yojson.Safe.t) list
  }

type error = Missing_turn | Unavailable of string

let bounded ~from ~until ~truncated rows fields =
  let window =
    `Assoc ([ "from", `Float from; "until", `Float until; "truncated", `Bool truncated ] @ fields)
  in
  { rows; period = Some (from, until); window = [ "window", window ] }
;;

let read ~config ~scope ~keeper_name ~limit selection =
  let open Result.Syntax in
  let available result = Result.map_error (fun detail -> Unavailable detail) result in
  let store () =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls)
  in
  match selection with
  | Recent ->
    let* rows = available (Keeper_tool_call_index.recent_rows ~store:(store ()) ~keeper_name ~n:limit ()) in
    Ok { rows; period = None; window = [] }
  | Between (from, until) ->
    let* window =
      available (Keeper_tool_call_index.rows_between ~store:(store ()) ~keeper_name ~from ~until ~limit ())
    in
    let fields = match scope with
      | `Workspace -> [ "ledger_from", Json_util.float_opt_to_json window.ledger_from ]
      | `Personal -> []
    in
    Ok (bounded ~from ~until ~truncated:window.truncated window.entries fields)
  | Turn turn_ref ->
    let* found = available (Keeper_connector_turns.read_calls ~config ~keeper_name ~turn_ref ~limit) in
    (match found with
     | None -> Error Missing_turn
     | Some { from; until; entries; truncated; clock_reversed } ->
       Ok (bounded ~from ~until ~truncated entries
             [ "scope", `String "turn"; "clock_reversed", `Bool clock_reversed ]))
;;
