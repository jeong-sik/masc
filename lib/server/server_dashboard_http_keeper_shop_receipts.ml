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

let handle_get state reqd name =
  let send status body =
    Http.Response.bytes ~status ~content_type:"application/json; charset=utf-8"
      ~headers:[ "cache-control", "no-store"; "referrer-policy", "no-referrer";
                 "x-content-type-options", "nosniff" ] body reqd
  in
  match Keeper_id.Keeper_name.of_string name with
  | Error _ -> send `Bad_request {|{"error":"invalid_keeper_name"}|}
  | Ok buyer ->
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    match Candle_shop_receipts.read ~base_path ~buyer with
    | Error detail ->
      Log.Keeper.warn "Reading Candle shop receipts failed: %s" detail;
      send `Service_unavailable {|{"error":"candle_ledger_unavailable"}|}
    | Ok receipts ->
      let body = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Yojson.Safe.to_string
          (`Assoc ["keeper", `String name; "receipts", `List (List.map to_json receipts)])) in
      send `OK body
