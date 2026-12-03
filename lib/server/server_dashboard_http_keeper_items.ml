module Http = Http_server_eio
module Item = Keeper_portrait_item

let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix
let permission = Masc_domain.CanReadState

let route path =
  if not (String.starts_with ~prefix path) then None
  else
    let rest =
      String.sub path (String.length prefix) (String.length path - String.length prefix)
    in
    match String.split_on_char '/' rest with
    | [ name; "items" ] when not (String.equal name "") -> Some name
    | _ -> None
;;

let ready_json ~keeper (view : Candle_status.view) =
  let catalog = Candle_shop.catalog_for_balance view.policy view.balance in
  `Assoc
    [ "status", `String "ready"
    ; "keeper", `String keeper
    ; "account_revision", `String (Candle_observe.ready_account_revision
        ~events:view.events ~policy:view.policy ~balance:view.balance ~keeper)
    ; "balance_milli", `String (string_of_int (Candle_balance.balance view.balance ~keeper))
    ; "equipment", Keeper_portrait_equipment.to_json (Candle_balance.equipment view.balance ~keeper)
    ; "owned_items", `List (List.map (fun item -> `String (Item.id item))
        (Candle_balance.owned view.balance ~keeper))
    ; "catalog", `List (List.map Candle_shop.catalog_entry_to_yojson catalog)
    ]
;;

let error_json detail = `Assoc [ "error", `String detail ]

let handle_get state request reqd name =
  let config = Mcp_server.workspace_config state in
  let base_path = config.Workspace.base_path in
  let respond ?(status = `OK) json =
    Http.Response.json_value ~request ~status json reqd
  in
  match Keeper_id.Keeper_name.of_string name with
  | Error detail -> respond ~status:`Bad_request (error_json detail)
  | Ok keeper ->
    let workspace_matches = match Server_utils.query_param request "expected_workspace" with
      | None -> Ok true
      | Some expected when String.trim expected = "" -> Error "expected workspace must not be blank"
      | Some expected ->
        (* Health owns this canonical identity. Capture it from this handler's
           configuration before reading any Keeper or Candle account. *)
        let paths = Server_base_path_diagnostics.detect
          ~effective_base_path:base_path ~effective_masc_root:(Workspace.masc_dir config) () in
        Ok (String.equal expected paths.effective_base_path) in
    (match workspace_matches with
     | Error detail -> respond ~status:`Bad_request (error_json detail)
     | Ok false -> respond ~status:`Conflict (error_json "Server workspace changed; refresh its identity before reading Item accounts")
     | Ok true ->
    match Server_dashboard_http_keeper_portrait.keeper_present config name () with
     | Error detail -> respond ~status:`Service_unavailable (error_json detail)
     | Ok false -> respond ~status:`Not_found (error_json "Keeper not found")
     | Ok true ->
       (* A closed shop still has a portrait, including choices made while it
          was open. Preserve the separate outcomes of these two reads. *)
       let persisted_portrait () =
         let reading = match Candle_equipment.read_persisted ~now:Time_compat.now ~base_path ~keeper:name with
           | Ok equipment -> Keeper_portrait_equipment.Ready equipment
           | Error detail -> Keeper_portrait_equipment.Unavailable detail in
         Keeper_portrait_equipment.reading_to_json reading
       in
       match Candle_status.observed_view ~now:Time_compat.now ~base_path with
       | Error Candle_status.Off ->
         respond (`Assoc [ "status", `String "off"; "keeper", `String name;
           "portrait", persisted_portrait (); "account_revision", `Null ])
       | Error ((Candle_status.Disabled raw_reason) as error) ->
         let reason = Candle_status.error_to_string error in
         respond (`Assoc [ "status", `String "disabled"; "keeper", `String name;
           "reason", `String reason; "portrait", persisted_portrait ();
           "account_revision", `String (Candle_observe.disabled_account_revision raw_reason) ])
       | Error ((Candle_status.Invalid_time _ | Candle_status.Invalid_ledger _
           | Candle_status.Ledger_read_failed _ | Candle_status.Policy_update_failed _) as error) ->
         respond ~status:`Service_unavailable (error_json (Candle_status.error_to_string error))
       | Ok view -> respond (ready_json ~keeper:(Keeper_id.Keeper_name.to_string keeper) view))
;;
