module Http = Http_server_eio

type committed_receipt = {
  payload_sha256 : string;
  tool_name : string;
  result_json : Yojson.Safe.t;
}

type cached_ledger = {
  mutable base_path : string;
  mutable replayed_lines : int;
  mutable exchange : Candle_exchange.t;
  mutable known_corps : string list;
  receipts : (string, committed_receipt) Hashtbl.t;
}

let ledger_mutex = Stdlib.Mutex.create ()

let cache : cached_ledger =
  {
    base_path = "";
    replayed_lines = 0;
    exchange = Candle_exchange.empty;
    known_corps = [];
    receipts = Hashtbl.create 64;
  }

(* Separate corporate simulation ledger file; never touches candle-ledger.jsonl. *)
let journal_path ~base_path =
  Filename.concat
    (Filename.concat base_path Common.masc_dirname)
    "corporation-exchange-events.jsonl"

let ensure_parent_dir path =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then
    try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()

let read_all_lines path =
  if not (Sys.file_exists path) then Ok []
  else
    try
      let ic = open_in_bin path in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let rec loop acc =
            match input_line ic with
            | line ->
                let trimmed = String.trim line in
                if trimmed = "" then loop acc else loop (trimmed :: acc)
            | exception End_of_file -> List.rev acc
          in
          Ok (loop []))
    with Sys_error msg -> Error msg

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
  try
    ensure_parent_dir path;
    let row_sha256 =
      row_body_digest ~request_id ~tool_name ~actor ~payload_sha256
    in
    let oc =
      open_out_gen [ Open_wronly; Open_creat; Open_append; Open_binary ] 0o600 path
    in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
        let row =
          `Assoc
            [
              ("request_id", `String request_id);
              ("tool_name", `String tool_name);
              ("actor", `String actor);
              ("payload_sha256", `String payload_sha256);
              ("row_sha256", `String row_sha256);
              ("args", args);
            ]
        in
        output_string oc (Yojson.Safe.to_string row ^ "\n");
        flush oc;
        Ok ())
  with Sys_error msg -> Error msg

let track_corp_from_args known_corps ~tool_name (args : Yojson.Safe.t) =
  if not (String.equal tool_name "masc_corp_incorporate") then known_corps
  else
    match args with
    | `Assoc fields ->
        (match List.assoc_opt "symbol" fields with
         | Some (`String sym) when sym <> "" && not (List.mem sym known_corps) ->
             known_corps @ [ sym ]
         | _ ->
             (match List.assoc_opt "corp_id" fields with
              | Some (`String cid)
                when cid <> "" && not (List.mem cid known_corps) ->
                  known_corps @ [ cid ]
              | _ -> known_corps))
    | _ -> known_corps

let apply_journal_line ~receipts (exch, corps) raw_line =
  match Yojson.Safe.from_string raw_line with
  | `Assoc fields ->
      (match
         ( List.assoc_opt "request_id" fields,
           List.assoc_opt "tool_name" fields,
           List.assoc_opt "actor" fields,
           List.assoc_opt "payload_sha256" fields,
           List.assoc_opt "row_sha256" fields,
           List.assoc_opt "args" fields )
       with
       | ( Some (`String request_id),
           Some (`String tool_name),
           Some (`String actor),
           Some (`String payload_sha256),
           Some (`String row_sha256),
           Some args ) ->
           let expected_row =
             row_body_digest ~request_id ~tool_name ~actor ~payload_sha256
           in
           let actual_payload = canonical_payload_digest ~tool_name args in
           if
             not (String.equal expected_row row_sha256)
             || not (String.equal actual_payload payload_sha256)
           then Error "corrupt_journal_row: SHA-256 integrity mismatch"
           else
             (match Candle_exchange_mcp.dispatch_tool exch ~tool_name ~args with
              | Ok (exch', result_json) ->
                  Hashtbl.replace
                    receipts
                    request_id
                    { payload_sha256; tool_name; result_json };
                  Ok (exch', track_corp_from_args corps ~tool_name args)
              | Error detail -> Error detail)
       | _ -> Error "corrupt_journal_row: missing required envelope fields")
  | _ -> Error "corrupt_journal_row: journal line must be a JSON object"
  | exception Yojson.Json_error msg ->
      Error ("corrupt_journal_row: torn or invalid JSON (" ^ msg ^ ")")

let load_synced_locked ~base_path =
  let path = journal_path ~base_path in
  match read_all_lines path with
  | Error msg -> Error msg
  | Ok lines ->
      let total = List.length lines in
      let start_idx, init_exch, init_corps =
        if String.equal cache.base_path base_path && total >= cache.replayed_lines
        then (cache.replayed_lines, cache.exchange, cache.known_corps)
        else (
          Hashtbl.clear cache.receipts;
          (0, Candle_exchange.empty, []))
      in
      let rec drop n xs =
        if n <= 0 then xs
        else match xs with [] -> [] | _ :: tl -> drop (n - 1) tl
      in
      let delta = drop start_idx lines in
      let rec replay state = function
        | [] -> Ok state
        | line :: tl ->
            (match apply_journal_line ~receipts:cache.receipts state line with
             | Ok state' -> replay state' tl
             | Error e -> Error e)
      in
      (match replay (init_exch, init_corps) delta with
       | Error e -> Error e
       | Ok (exch', corps') ->
           cache.base_path <- base_path;
           cache.replayed_lines <- total;
           cache.exchange <- exch';
           cache.known_corps <- corps';
           Ok (exch', corps'))

let is_read_only_corp_tool = function
  | "masc_corp_governance_check" | "masc_corp_exchange_snapshot" -> true
  | _ -> false

let resolve_projection_role ~base_path ~agent_name request =
  let lens = Server_utils.query_param request "lens" in
  match Server_auth.request_credential_standing ~base_path request with
  | Server_auth.Operator_credential ->
      (match lens with
       | Some "public" -> Rbac_projection.Public_spectator
       | Some "shareholder" ->
           let holder_id =
             Option.value
               (Server_utils.query_param request "holder_id")
               ~default:agent_name
           in
           Rbac_projection.Shareholder_observer { holder_id }
       | Some "director" ->
           let corporation_id =
             Option.value
               (Server_utils.query_param request "corp_id")
               ~default:"default-corp"
           in
           Rbac_projection.Corp_director { corporation_id }
       | _ -> Rbac_projection.Farm_governor)
  | Server_auth.Agent_credential ->
      Rbac_projection.Shareholder_observer { holder_id = agent_name }
  | Server_auth.Player_credential
  | Server_auth.Reader_credential
  | Server_auth.No_credential
  | Server_auth.Unreadable_credential ->
      Rbac_projection.Public_spectator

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
      | _ -> None)
    candidates

let add_routes router =
  router
  |> Server_route.get
       (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v2/corporation-farm/snapshot"
       (fun state agent_name request reqd ->
         let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
         let role = resolve_projection_role ~base_path ~agent_name request in
         let synced =
           Stdlib.Mutex.protect ledger_mutex (fun () ->
             load_synced_locked ~base_path)
         in
         match synced with
         | Error detail ->
             Server_auth.respond_json_value_with_cors
               ~status:`Service_unavailable
               request
               reqd
               (`Assoc [ ("ok", `Bool false); ("error", `String detail) ])
         | Ok (exchange, corps) ->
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
  |> Server_route.get
       (Server_route.Token_permission Masc_domain.CanReadState)
       "/api/v2/corporation-farm/receipts"
       (fun state _agent_name request reqd ->
         let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
         match Server_utils.query_param request "request_id" with
         | None ->
             Server_auth.respond_json_value_with_cors
               ~status:`Bad_request
               request
               reqd
               (`Assoc
                 [
                   ("ok", `Bool false);
                   ("error", `String "request_id query parameter required");
                 ])
         | Some req_id ->
             let lookup =
               Stdlib.Mutex.protect ledger_mutex (fun () ->
                 match load_synced_locked ~base_path with
                 | Error detail -> Error detail
                 | Ok _ -> Ok (Hashtbl.find_opt cache.receipts (String.trim req_id)))
             in
             (match lookup with
              | Error detail ->
                  Server_auth.respond_json_value_with_cors
                    ~status:`Service_unavailable
                    request
                    reqd
                    (`Assoc [ ("ok", `Bool false); ("error", `String detail) ])
              | Ok None ->
                  Server_auth.respond_json_value_with_cors
                    ~status:`OK
                    request
                    reqd
                    (`Assoc
                      [
                        ("ok", `Bool true);
                        ("request_id", `String (String.trim req_id));
                        ("state", `String "absent");
                      ])
              | Ok (Some r) ->
                  Server_auth.respond_json_value_with_cors
                    ~status:`OK
                    request
                    reqd
                    (`Assoc
                      [
                        ("ok", `Bool true);
                        ("request_id", `String (String.trim req_id));
                        ("state", `String "committed");
                        ("tool_name", `String r.tool_name);
                        ("payload_sha256", `String r.payload_sha256);
                        ("result", r.result_json);
                      ])))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanBroadcast)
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
               let tool_name_opt =
                 match List.assoc_opt "tool_name" fields with
                 | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
                 | _ -> None
               in
               let req_id_opt =
                 match List.assoc_opt "request_id" fields with
                 | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
                 | _ -> None
               in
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
                        Stdlib.Mutex.protect ledger_mutex (fun () ->
                          match load_synced_locked ~base_path with
                          | Error detail -> Error (`Service_unavailable, detail)
                          | Ok (exch, corps) ->
                              (match req_id_opt with
                               | Some rid when Hashtbl.mem cache.receipts rid ->
                                   let prior = Hashtbl.find cache.receipts rid in
                                   if String.equal prior.payload_sha256 payload_sha256
                                   then Ok (true, prior.result_json)
                                   else
                                     Error
                                       ( `Conflict,
                                         "request_id_reused: request_id already bound to different payload" )
                               | _ ->
                                   (match
                                      Candle_exchange_mcp.dispatch_tool
                                        exch
                                        ~tool_name
                                        ~args
                                    with
                                    | Error detail -> Error (`Bad_request, detail)
                                    | Ok (exch', result_json) ->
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
                                           | Ok () ->
                                               Hashtbl.replace
                                                 cache.receipts
                                                 rid
                                                 {
                                                   payload_sha256;
                                                   tool_name;
                                                   result_json;
                                                 };
                                               cache.replayed_lines <-
                                                 cache.replayed_lines + 1;
                                               cache.exchange <- exch';
                                               cache.known_corps <-
                                                 track_corp_from_args
                                                   corps
                                                   ~tool_name
                                                   args;
                                               Ok (false, result_json)))))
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
             let bundle_json =
               Yojson.Safe.from_string (World_pack.encode_bundle_json bundle)
             in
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
