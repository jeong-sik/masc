module Http = Http_server_eio

type committed_receipt = {
  actor : string;
  payload_sha256 : string;
  result_json : Yojson.Safe.t;
  founded_corp : string option;
}

let ledger_mutex = Stdlib.Mutex.create ()

let with_ledger f =
  Eio_guard.run_in_systhread ~label:"corporation-exchange-journal" (fun () ->
    Stdlib.Mutex.protect ledger_mutex f)

let journal_path ~base_path =
  Filename.concat
    (Filename.concat base_path Common.masc_dirname)
    "corporation-exchange-events.jsonl"

let ensure_parent_dir path =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then
    try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()

let journal_io f =
  try f () with
  | Sys_error msg -> Error msg
  | Unix.Unix_error (err, fn, arg) ->
      Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message err))

let with_fd path flags f =
  let fd = Unix.openfile path (Unix.O_CLOEXEC :: flags) 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)

let canonical_payload_digest ~tool_name (args : Yojson.Safe.t) =
  let canonical =
    Yojson.Safe.to_string
      (`Assoc [ ("tool_name", `String tool_name); ("args", args) ])
  in
  Checkpoint_header.sha256_hex canonical

let row_body_digest ~request_id ~tool_name ~actor ~payload_sha256 =
  Checkpoint_header.sha256_hex
    (Printf.sprintf "%s|%s|%s|%s" request_id tool_name actor payload_sha256)

let append_event_line ~base_path ~request_id ~tool_name ~actor ~payload_sha256
    (args : Yojson.Safe.t) =
  let path = journal_path ~base_path in
  journal_io (fun () ->
    ensure_parent_dir path;
    let row =
      `Assoc
        [
          ("request_id", `String request_id);
          ("tool_name", `String tool_name);
          ("actor", `String actor);
          ("payload_sha256", `String payload_sha256);
          ("row_sha256",
           `String (row_body_digest ~request_id ~tool_name ~actor ~payload_sha256));
          ("args", args);
        ]
    in
    let bytes = Yojson.Safe.to_string row ^ "\n" in
    with_fd path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] (fun fd ->
      let original_length = (Unix.fstat fd).Unix.st_size in
      let rec write offset =
        if offset < String.length bytes then (
          let n = Unix.write_substring fd bytes offset (String.length bytes - offset) in
          if n = 0 then raise (Sys_error "journal write made no progress");
          write (offset + n))
      in
      match
        journal_io (fun () ->
          write 0;
          Unix.fsync fd;
          let dir = Filename.dirname path in
          Keeper_fs_durable_directory.fsync_directory dir;
          Keeper_fs_durable_directory.fsync_directory (Filename.dirname dir);
          Ok ())
      with
      | Ok () -> Ok ()
      | Error failure ->
          (match journal_io (fun () ->
             Unix.ftruncate fd original_length;
             Unix.fsync fd;
             Ok ()) with
           | Ok () -> Error failure
           | Error rollback ->
               Error (failure ^ "; journal rollback failed: " ^ rollback))))

let find_non_empty_str fields key =
  match List.assoc_opt key fields with
  | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
  | Some _ | None -> None

let is_incorporate_tool tool_name =
  match Candle_exchange_mcp.tool_of_string tool_name with
  | Some Candle_exchange_mcp.Incorporate -> true
  | Some
      ( Candle_exchange_mcp.Fund_wallet
      | Candle_exchange_mcp.Order_place
      | Candle_exchange_mcp.Order_cancel
      | Candle_exchange_mcp.Dividend_distribute
      | Candle_exchange_mcp.Governance_check
      | Candle_exchange_mcp.Exchange_snapshot )
  | None -> false

let track_corp_from_args known_corps ~tool_name (args : Yojson.Safe.t) =
  if not (is_incorporate_tool tool_name) then known_corps
  else
    match args with
    | `Assoc fields ->
        (match find_non_empty_str fields "symbol" with
         | Some sym ->
             if List.mem sym known_corps then known_corps
             else known_corps @ [ sym ]
         | None ->
             (match find_non_empty_str fields "corp_id" with
              | Some cid ->
                  if List.mem cid known_corps then known_corps
                  else known_corps @ [ cid ]
              | None -> known_corps))
    | _ -> known_corps

let req_non_empty_str fields key =
  match find_non_empty_str fields key with
  | Some v -> Ok v
  | None -> Error ("corrupt_journal_row: missing required string field " ^ key)

let req_json_field fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error ("corrupt_journal_row: missing required field " ^ key)

(* This simulation has no director directory. A committed incorporation by
   its authenticated founder is the only recorded director affiliation. *)
let founded_corp ~actor ~tool_name = function
  | `Assoc fields when is_incorporate_tool tool_name
                       && find_non_empty_str fields "founder_id" = Some actor ->
      find_non_empty_str fields "symbol"
  | _ -> None

let apply_journal_line ~receipts (exch, corps) raw_line =
  let ( let* ) = Result.bind in
  match Yojson.Safe.from_string raw_line with
  | `Assoc fields ->
      let* request_id = req_non_empty_str fields "request_id" in
      let* tool_name = req_non_empty_str fields "tool_name" in
      let* actor = req_non_empty_str fields "actor" in
      let* payload_sha256 = req_non_empty_str fields "payload_sha256" in
      let* row_sha256 = req_non_empty_str fields "row_sha256" in
      let* args = req_json_field fields "args" in
      let expected_row =
        row_body_digest ~request_id ~tool_name ~actor ~payload_sha256
      in
      let actual_payload = canonical_payload_digest ~tool_name args in
      if
        not (String.equal expected_row row_sha256)
        || not (String.equal actual_payload payload_sha256)
      then Error "corrupt_journal_row: SHA-256 integrity mismatch"
      else (
        match Candle_exchange_mcp.dispatch_tool exch ~tool_name ~args with
        | Ok (exch', result_json) ->
            Hashtbl.replace
              receipts
              request_id
              { actor; payload_sha256; result_json; founded_corp = founded_corp ~actor ~tool_name args };
            Ok (exch', track_corp_from_args corps ~tool_name args)
        | Error detail -> Error detail)
  | _ -> Error "corrupt_journal_row: journal line must be a JSON object"
  | exception Yojson.Json_error msg ->
      Error ("corrupt_journal_row: invalid JSON (" ^ msg ^ ")")

let load_synced_locked ~base_path =
  let path = journal_path ~base_path in
  let receipts = Hashtbl.create 64 in
  let empty = Candle_exchange.empty, [], receipts in
  journal_io (fun () ->
    match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok empty
    | fd ->
        let ic = Unix.in_channel_of_descr fd in
        let bytes =
          Fun.protect ~finally:(fun () -> close_in_noerr ic)
            (fun () -> In_channel.input_all ic)
        in
        (* A newline terminates a committed row. Only an unterminated suffix
           can be discarded automatically, after validating the complete prefix. *)
        let rec replay state offset line_number =
          match String.index_from_opt bytes offset '\n' with
          | None ->
              if offset < String.length bytes then
                with_fd path [ Unix.O_WRONLY ] (fun fd ->
                  Unix.ftruncate fd offset;
                  Unix.fsync fd);
              let exchange, corps = state in
              Ok (exchange, corps, receipts)
          | Some eol ->
              let line = String.sub bytes offset (eol - offset) |> String.trim in
              let next =
                if line = "" then Ok state
                else apply_journal_line ~receipts state line
              in
              (match next with
               | Ok state -> replay state (eol + 1) (line_number + 1)
               | Error detail ->
                   Error (Printf.sprintf "journal_corruption: complete row %d: %s"
                            line_number detail))
        in
        replay (Candle_exchange.empty, []) 0 1)

let is_read_only_corp_tool tool_name =
  Option.fold
    ~none:false
    ~some:Candle_exchange_mcp.is_read_only
    (Candle_exchange_mcp.tool_of_string tool_name)

let resolve_projection_role ~agent_name ~exchange ~corps ~receipts request =
  let param = Server_utils.query_param request in
  match param "lens" with
  | Some "shareholder"
    when Option.value (param "holder_id") ~default:agent_name = agent_name
         && List.exists
              (fun corp_id ->
                Z.sign (Candle_exchange.share_balance ~corp_id ~holder_id:agent_name exchange) > 0
                || List.exists
                     (fun (order : Candle_exchange.resting_order) ->
                       String.equal order.trader_id agent_name
                       && order.side = Candle_exchange.Ask
                       && Z.sign order.remaining_shares > 0)
                     (Candle_exchange.resting_orders_for ~corp_id exchange))
              corps ->
      Rbac_projection.Shareholder_observer { holder_id = agent_name }
  | Some "director" ->
      (match param "corp_id" with
       | Some corporation_id
         when Hashtbl.fold
                (fun _ receipt found ->
                  found || (String.equal receipt.actor agent_name
                            && receipt.founded_corp = Some corporation_id))
                receipts false ->
           Rbac_projection.Corp_director { corporation_id }
       | _ -> Rbac_projection.Public_spectator)
  | _ -> Rbac_projection.Public_spectator

let build_corp_views corps =
  List.map
    (fun corporation_id ->
      {
        Rbac_projection.corporation_id;
        display_name = String.uppercase_ascii corporation_id;
        ticker = String.uppercase_ascii corporation_id;
        active_keepers = 0;
        keeper_queue_depths = [];
        ssh_endpoint_uris = [];
        operator_audit_notes = [];
      })
    corps

let read_file_if_exists path =
  if not (Sys.file_exists path) then None
  else
    try
      let ic = open_in_bin path in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let len = in_channel_length ic in
          Some (really_input_string ic len))
    with Sys_error _ -> None

let collect_world_assets ~base_path =
  let candidates =
    [
      ( "docs/constitution.xml",
        World_pack.Asset_constitution_xml,
        Filename.concat base_path "docs/constitution.xml" );
      ( "config/corporation_farm.toml",
        World_pack.Asset_charter_toml,
        Filename.concat
          (Filename.concat base_path Common.masc_dirname)
          "config/corporation_farm.toml" );
      ( "examples/corporation_farm.toml",
        World_pack.Asset_charter_toml,
        Filename.concat
          base_path
          "docs/examples/corporation-farm/corporation_farm.toml" );
      ( "examples/dry_wit_catalog.toml",
        World_pack.Asset_wit_catalog_toml,
        Filename.concat
          base_path
          "docs/examples/corporation-farm/dry_wit_catalog.toml" );
    ]
  in
  List.filter_map
    (fun (logical_path, kind, fs_path) ->
      match read_file_if_exists fs_path with
      | Some content when String.trim content <> "" ->
          Some (logical_path, kind, content)
      | Some _ | None -> None)
    candidates

let add_routes router =
  router
  |> Server_route.get
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v2/corporation-farm/snapshot"
       (fun state agent_name request reqd ->
         let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
         let synced = with_ledger (fun () -> load_synced_locked ~base_path) in
         match synced with
         | Error detail ->
             Server_auth.respond_json_value_with_cors
               ~status:`Service_unavailable
               request
               reqd
               (`Assoc [ ("ok", `Bool false); ("error", `String detail) ])
         | Ok (exchange, corps, receipts) ->
             let role = resolve_projection_role ~agent_name ~exchange ~corps ~receipts request in
             let corporations = build_corp_views corps in
             let projected =
               Rbac_projection.project_dashboard_view ~role ~exchange ~corporations
             in
             Server_auth.respond_json_value_with_cors
               ~status:`OK
               request
               reqd
               (`Assoc
                 [
                   ("ok", `Bool true);
                   ("ledger_scope", `String "corporate_simulation_script");
                   ("tools", `List (List.map (fun s -> `String s) Candle_exchange_mcp.tool_names));
                   ("projection", projected);
                 ]))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v2/corporation-farm/rpc"
       (fun state agent_name request reqd ->
         let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
         Http.Request.read_body_async reqd (fun body ->
           match Server_json_object_body.fields body with
           | Error detail ->
               Server_auth.respond_json_value_with_cors
                 ~status:`Bad_request
                 request
                 reqd
                 (`Assoc [ ("ok", `Bool false); ("error", `String detail) ])
           | Ok fields ->
               let tool_name_opt = find_non_empty_str fields "tool_name" in
               let req_id_opt = find_non_empty_str fields "request_id" in
               let args =
                 Option.value (List.assoc_opt "args" fields) ~default:(`Assoc [])
               in
               (match tool_name_opt with
                | None ->
                    Server_auth.respond_json_value_with_cors
                      ~status:`Bad_request
                      request
                      reqd
                      (`Assoc
                        [
                          ("ok", `Bool false);
                          ("error", `String "tool_name string field required");
                        ])
                | Some tool_name ->
                    if (not (is_read_only_corp_tool tool_name)) && Option.is_none req_id_opt
                    then
                      Server_auth.respond_json_value_with_cors
                        ~status:`Bad_request
                        request
                        reqd
                        (`Assoc
                          [
                            ("ok", `Bool false);
                            ( "error",
                              `String
                                "request_id string field required for mutating corporation RPCs" );
                          ])
                    else
                      let payload_sha256 =
                        canonical_payload_digest ~tool_name args
                      in
                      let outcome =
                        with_ledger (fun () ->
                          match load_synced_locked ~base_path with
                          | Error detail -> Error (`Service_unavailable, detail)
                          | Ok (exch, _, receipts) ->
                              (match req_id_opt with
                               | Some rid when Hashtbl.mem receipts rid ->
                                   let prior = Hashtbl.find receipts rid in
                                   if
                                     String.equal prior.actor agent_name
                                     && String.equal prior.payload_sha256 payload_sha256
                                   then Ok (true, prior.result_json)
                                   else
                                     Error
                                       ( `Conflict,
                                         "request_id_reused: request_id already bound to different actor or payload" )
                               | Some _ | None ->
                                   (match
                                      Candle_exchange_mcp.dispatch_tool
                                        exch
                                        ~tool_name
                                        ~args
                                    with
                                    | Error detail -> Error (`Bad_request, detail)
                                    | Ok (_, result_json) ->
                                        if is_read_only_corp_tool tool_name then
                                          Ok (false, result_json)
                                        else
                                          let rid = Option.get req_id_opt in
                                          (match
                                             append_event_line
                                               ~base_path
                                               ~request_id:rid
                                               ~tool_name
                                               ~actor:agent_name
                                               ~payload_sha256
                                               args
                                           with
                                           | Error io_err ->
                                               Error (`Service_unavailable, io_err)
                                           | Ok () -> Ok (false, result_json)))))
                      in
                      (match outcome with
                       | Error (status, detail) ->
                           Server_auth.respond_json_value_with_cors
                             ~status
                             request
                             reqd
                             (`Assoc
                               [ ("ok", `Bool false); ("error", `String detail) ])
                       | Ok (idempotent_replay, result_json) ->
                           Server_auth.respond_json_value_with_cors
                             ~status:`OK
                             request
                             reqd
                             (`Assoc
                               [
                                 ("ok", `Bool true);
                                 ("idempotent_replay", `Bool idempotent_replay);
                                 ("tool_name", `String tool_name);
                                 ("result", result_json);
                               ])))))
  |> Server_route.get
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v2/world-pack/export"
       (fun state _agent_name request reqd ->
         let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
         let world_id =
           Option.value
             (Server_utils.query_param request "world_id")
             ~default:"masc-mega-corp-default"
         in
         let title =
           Option.value
             (Server_utils.query_param request "title")
             ~default:"MASC Mega-Corporation World Pack"
         in
         let raw_assets = collect_world_assets ~base_path in
         match World_pack.export_world_bundle ~world_id ~title ~raw_assets with
         | Error detail ->
             Server_auth.respond_json_value_with_cors
               ~status:(`Code 422)
               request
               reqd
               (`Assoc [ ("ok", `Bool false); ("error", `String detail) ])
         | Ok bundle ->
             let bundle_json = World_pack.bundle_to_yojson bundle in
             Server_auth.respond_json_value_with_cors
               ~status:`OK
               request
               reqd
               (`Assoc
                 [
                   ("ok", `Bool true);
                   ("secrets_excluded", `Bool true);
                   ("bundle", bundle_json);
                 ]))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v2/world-pack/import"
       (fun _state _agent_name request reqd ->
         Http.Request.read_body_async reqd (fun body ->
           match World_pack.import_bundle_json body with
           | Error detail ->
               Server_auth.respond_json_value_with_cors
                 ~status:(`Code 422)
                 request
                 reqd
                 (`Assoc [ ("ok", `Bool false); ("error", `String detail) ])
           | Ok bundle ->
               Server_auth.respond_json_value_with_cors
                 ~status:`OK
                 request
                 reqd
                 (`Assoc
                   [
                     ("ok", `Bool true);
                     ("mode", `String "dry_run_integrity_check");
                     ("mutated_files", `Int 0);
                     ("world_id", `String bundle.world_id);
                     ("title", `String bundle.title);
                     ("bundle_sha256", `String bundle.bundle_sha256);
                     ("asset_count", `Int (List.length bundle.assets));
                   ])))
