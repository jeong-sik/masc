module Http = Http_server_eio
module Windows = Candle_gift_windows

type view = Collection | Figure of string
type target = { keeper : string; view : view }
let keeper target = target.keeper

let route path =
  let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix in
  if not (String.starts_with ~prefix path) then None else
    let suffix = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' suffix with
    | [ name; "gift-windows" ] when name <> "" ->
      Some { keeper = Uri.pct_decode name; view = Collection }
    | [ name; "gift-windows"; seq; "figure.png" ] when name <> "" ->
      Some { keeper = Uri.pct_decode name; view = Figure seq }
    | _ -> None

let json (window : Windows.t) =
  `Assoc [ "seq", `Int window.seq
         ; "role", `String (match window.role with Giver -> "giver" | Recipient -> "recipient")
         ; "from_keeper", `String window.from_keeper
         ; "to_keeper", `String window.to_keeper
         ; "item", `String (Keeper_portrait_item.id window.item)
         ; "at", Candle_time.to_yojson window.at ]

let positive_sequence raw =
  match int_of_string_opt raw with
  | Some seq when seq > 0 && String.equal raw (string_of_int seq) -> Ok (Some seq)
  | None | Some _ -> Error "invalid_gift_sequence"

let handle_get state request reqd target =
  let send ~status ~content_type body =
    Http.Response.bytes ~status ~content_type
      ~headers:[ "cache-control", "no-store"; "x-content-type-options", "nosniff";
                 "referrer-policy", "no-referrer" ] body reqd
  in
  let respond status value =
    send ~status ~content_type:"application/json; charset=utf-8" (Yojson.Safe.to_string value)
  in
  let error status code = respond status (`Assoc ["error", `String code]) in
  let sequence =
    match target.view, Server_utils.query_param request "seq" with
    | Collection, None -> Ok None
    | Collection, Some seq | Figure seq, None -> positive_sequence seq
    | Figure _, Some _ -> Error "unexpected_gift_sequence"
  in
  let config = Mcp_server.workspace_config state in
  match Keeper_id.Keeper_name.of_string target.keeper, sequence with
  | Error _, _ -> error `Bad_request "invalid_keeper_name"
  | Ok _, Error reason -> error `Bad_request reason
  | Ok keeper, Ok seq ->
    match Windows.read ~base_path:config.Workspace.base_path ~keeper ~seq with
    | Error detail ->
      Log.Keeper.warn "Reading Candle gift windows failed: %s" detail;
      error `Service_unavailable "candle_ledger_unavailable"
    | Ok gifts ->
      match target.view, gifts with
      | Collection, _ ->
        respond `OK (`Assoc ["keeper", `String target.keeper; "gifts", `List (List.map json gifts)])
      | Figure _, [] -> error `Not_found "gift_not_found"
      | Figure _, window :: _ ->
        let item = match window.Windows.role with Giver -> None | Recipient -> Some window.item in
        match Server_candle_gift_window_figure.render ~keeper:target.keeper ~item with
        | Ok png -> send ~status:`OK ~content_type:"image/png" png
        | Error detail ->
          Log.Keeper.warn "Rendering Candle gift figure failed: %s" detail;
          error `Internal_server_error "gift_figure_unavailable"
