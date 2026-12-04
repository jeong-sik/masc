module Http = Http_server_eio

let route path =
  let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix in
  if not (String.starts_with ~prefix path) then None
  else
    let suffix = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' suffix with
    | [ name; "shop-receipts" ] when name <> "" -> Some (Uri.pct_decode name)
    | _ -> None

let to_json (receipt : Candle_shop_receipts.t) =
  `Assoc [ "seq", `Int receipt.seq
         ; "at", Candle_time.to_yojson receipt.at
         ; "item", `String (Keeper_portrait_item.id receipt.item)
         ; "amount_milli", `String (string_of_int receipt.amount_milli) ]

let before_seq (request : Httpun.Request.t) =
  let cursors =
    Uri.query (Uri.of_string request.target)
    |> List.filter_map (fun (name, values) ->
      if String.equal name "before_seq" then Some values else None)
  in
  match cursors with
  | [] -> Ok None
  | [ [ raw ] ] when String.for_all (function '0' .. '9' -> true | _ -> false) raw ->
    (match int_of_string_opt raw with Some seq when seq > 0 -> Ok (Some seq) | _ -> Error ())
  | _ -> Error ()
;;

let handle_get state request reqd name =
  let send status body =
    Http.Response.bytes ~status ~content_type:"application/json; charset=utf-8"
      ~headers:[ "cache-control", "no-store"; "referrer-policy", "no-referrer";
                 "x-content-type-options", "nosniff" ] body reqd
  in
  match Keeper_id.Keeper_name.of_string name, before_seq request with
  | Error _, _ -> send `Bad_request {|{"error":"invalid_keeper_name"}|}
  | Ok _, Error () -> send `Bad_request {|{"error":"invalid_before_seq"}|}
  | Ok buyer, Ok before_seq ->
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    match Candle_shop_receipts.read ~base_path ~buyer ~before_seq with
    | Error Candle_shop_receipts.Preparing ->
      send `Service_unavailable {|{"error":"candle_receipts_rebuilding"}|}
    | Error (Candle_shop_receipts.Unavailable _) ->
      send `Service_unavailable {|{"error":"candle_ledger_unavailable"}|}
    | Ok { receipts; next_before_seq } ->
      let next = match next_before_seq with Some seq -> `Int seq | None -> `Null in
      let body =
        `Assoc
          [ "keeper", `String name
          ; "receipts", `List (List.map to_json receipts)
          ; "next_before_seq", next
          ]
        |> Yojson.Safe.to_string
      in
      send `OK body
