(* See server_dashboard_http_keeper_tool_calls.mli. *)

module Http = Http_server_eio

let standard_cache_ttl_s = Server_dashboard_http_core_cache.standard_cache_ttl_s
let freshness_slo_s = Server_dashboard_http_core_cache.freshness_slo_s

let tool_call_entries ~keeper_name ~limit =
  Result.map
    (List.map Keeper_tool_definition_source.annotate_row)
    (Keeper_tool_call_log.read_recent ~keeper_name ~n:limit ())
;;

let tool_call_window ~keeper_name ~from ~until ~limit =
  Result.map
    (fun (window : Keeper_tool_call_index.window) ->
      { window with entries = List.map Keeper_tool_definition_source.annotate_row window.entries })
    (Keeper_tool_call_log.read_between ~keeper_name ~from ~until ~limit ())
;;

let window_json ~from ~until (window : Keeper_tool_call_index.window) =
  `Assoc
    [ "from", `Float from
    ; "until", `Float until
    ; "truncated", `Bool window.truncated
    ; "ledger_from", Json_util.float_opt_to_json window.ledger_from
    ]
;;

let keeper_tool_call_lookup_response ~config ~keeper_name req =
  let query = Uri.query (Uri.of_string req.Httpun.Request.target) in
  let execution_parameters =
    List.filter (fun (name, _) -> String.equal name "execution_id") query
  in
  let batch_parameters =
    List.filter (fun (name, _) -> String.equal name "execution_ids") query
  in
  let error status code detail = Some (status, Server_refusal.json ~code detail) in
  let lookup execution_ids =
    let store = Dated_jsonl.open_store
        (Dated_jsonl.Store.at (Workspace.dated_store_root config)
           Dated_jsonl.Store.Root.Tool_calls) in
    Keeper_tool_call_index.by_execution_ids ~store ~keeper_name ~execution_ids
  in
  let single () = match execution_parameters with
  | [] -> None
  | [ _, [ execution_id ] ] when String.trim execution_id <> "" ->
    if not (Keeper_config.validate_name keeper_name) then
      error `Bad_request
        Server_refusal.Code.(Memory_cleanup Invalid_keeper_name)
        "invalid keeper name"
    else
      (match lookup [ execution_id ] with
       | Error detail ->
         error `Service_unavailable
           Server_refusal.Code.(Keeper_read Tool_call_store_unavailable)
           detail
       | Ok [] ->
         error `Not_found
           Server_refusal.Code.(Keeper_read Tool_call_not_found)
           "No tool call with this execution ID exists for this keeper"
       | Ok [ row ] ->
         Some
           (`OK,
            `Assoc
              [ "keeper", `String keeper_name
              ; "execution_id", `String execution_id
              ; "entry", Keeper_tool_definition_source.annotate_row row
              ])
       | Ok (_ :: _ :: _) ->
         error `Conflict
           Server_refusal.Code.(Keeper_read Tool_call_ambiguous)
           "Multiple authoritative tool calls share this execution ID")
  | _ ->
    error `Bad_request
      Server_refusal.Code.(Keeper_read Invalid_execution_id)
      "execution_id must occur exactly once with a non-blank value"
  in
  match batch_parameters, execution_parameters with
  | [], _ -> single ()
  | _ :: _, _ :: _ ->
    error `Bad_request
      Server_refusal.Code.(Keeper_read Invalid_execution_query)
      "execution_id and execution_ids cannot be combined"
  | [ _, [ encoded ] ], [] ->
    let max_execution_ids_batch = Keeper_tool_call_view.max_execution_ids in
    let module Id_set = Set.Make (String) in
    let rec decode count seen kept = function
      | [] -> Some (List.rev kept)
      | _ when count >= max_execution_ids_batch -> None
      | `String id :: rest
        when String.trim id <> "" && not (Id_set.mem id seen) ->
        decode (count + 1) (Id_set.add id seen) (id :: kept) rest
      | _ :: _ -> None
    in
    let ids =
      match Yojson.Safe.from_string encoded with
      | `List rows -> decode 0 Id_set.empty [] rows
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> None
      | exception Yojson.Json_error _ -> None
    in
    (match ids with
     | None ->
       error `Bad_request
         Server_refusal.Code.(Keeper_read Invalid_execution_ids)
         (Printf.sprintf
            "execution_ids must be a JSON array of up to %d distinct non-blank strings"
            Keeper_tool_call_view.max_execution_ids)
     | Some _ when not (Keeper_config.validate_name keeper_name) ->
       error `Bad_request
         Server_refusal.Code.(Memory_cleanup Invalid_keeper_name)
         "invalid keeper name"
     | Some execution_ids ->
       (match lookup execution_ids with
        | Error detail ->
          error `Service_unavailable
            Server_refusal.Code.(Keeper_read Tool_call_store_unavailable)
            detail
        | Ok rows ->
          Some (`OK, `Assoc
            [ "keeper", `String keeper_name
            ; "requested_execution_ids", `List (List.map (fun id -> `String id) execution_ids)
            ; "entries", `List (List.map Keeper_tool_definition_source.annotate_row rows)
            ])))
  | (_ :: _ :: _ | [ _, ([] | _ :: _ :: _) ]), [] ->
    error `Bad_request
      Server_refusal.Code.(Keeper_read Invalid_execution_ids)
      "execution_ids must occur exactly once with one JSON array"
;;

(* An index the reader cannot open is answered as the same 503 the exact
   execution lookup above gives for unavailable storage, not as an empty
   entry list: [count: 0] was indistinguishable from a keeper that made no
   calls (audit F397). *)
let tool_call_store_unavailable_json ~keeper_name detail =
  `Assoc
    [ "keeper", `String keeper_name
    ; "error", `String detail
    ; Server_refusal.code_field
        Server_refusal.Code.(Keeper_read Tool_call_store_unavailable)
    ]
;;

let handle_stats_get state req reqd name =
  if not (Keeper_config.validate_name name) then
    Http.Response.json_value ~status:`Bad_request
      (`Assoc
         [("error", `String (Printf.sprintf "invalid keeper name: %s" name))])
      reqd
  else
    let config = (Mcp_server.workspace_config state) in
    let masc_root = Workspace.masc_dir config in
    let window_hours =
      Server_utils.int_query_param req "window_hours"
        ~default:Keeper_tool_stats.default_window_hours
      |> Keeper_tool_stats.clamp_window_hours
    in
    let cache_key =
      Printf.sprintf "keeper:tool-stats:%s:%s:%d" masc_root name window_hours
    in
    let payload =
      Dashboard_cache.get_or_compute_payload cache_key ~ttl:standard_cache_ttl_s (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
        Keeper_tool_stats.read ~masc_root ~keeper_name:name ~window_hours
        |> Keeper_tool_stats.to_json))
    in
    Server_cached_read_http.respond ~request:req reqd payload
;;

let handle_result_get state req reqd keeper =
  let status,json = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Server_keeper_tool_result.response ~config:(Mcp_server.workspace_config state) ~keeper req) in
  Http.Response.json_value ~status:(status :> Httpun.Status.t)
    ~compress:true ~request:req json reqd
;;

let handle_calls_get state req reqd name =
  if not (Keeper_config.validate_name name) then
    Http.Response.json_value ~status:`Bad_request
      (`Assoc
         [("error", `String (Printf.sprintf "invalid keeper name: %s" name))])
      reqd
  else
    match
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        keeper_tool_call_lookup_response
          ~config:(Mcp_server.workspace_config state) ~keeper_name:name req)
    with
    | Some (status, json) ->
      Http.Response.json_value ~status ~compress:true ~request:req json reqd
    | None ->
    let limit =
      Server_utils.int_query_param req "limit"
        ~default:Keeper_tool_call_view.default_limit
      |> max 1 |> min Keeper_tool_call_view.max_limit
    in
    (* A period names both bounds; with neither, the route answers the most
       recent calls as before. *)
    let period =
      match Server_utils.query_param req "from", Server_utils.query_param req "until" with
      | None, None -> Ok None
      | Some _, _ | _, Some _ -> Result.map Option.some (Server_utils.unix_window req)
    in
    match period with
    | Error detail ->
      let code = Server_refusal.Code.(Keeper_read Invalid_activity_window) in
      Http.Response.json_value ~status:(Server_refusal.Code.default_status code) ~compress:true ~request:req
        (Server_refusal.json ~code detail)
        reqd
    | Ok period ->
    let config = (Mcp_server.workspace_config state) in
    let masc_root = Workspace.masc_dir config in
    (* The durable index selects this Keeper before limiting rows. A fleet
       tail cannot bound the requested Keeper's history when others are busy.
       Keep ledger/index I/O off the request domain and preserve chronological
       order and row annotation from the existing response contract. *)
    let status, json =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            let read =
              match period with
              | None -> Result.map (fun entries -> entries, []) (tool_call_entries ~keeper_name:name ~limit)
              | Some (from, until) ->
                Result.map
                  (fun (window : Keeper_tool_call_index.window) ->
                    window.entries, [ "window", window_json ~from ~until window ])
                  (tool_call_window ~keeper_name:name ~from ~until ~limit)
            in
            match read with
            | Error (Keeper_tool_call_log.Index_unavailable detail) ->
              `Service_unavailable,
              tool_call_store_unavailable_json ~keeper_name:name detail
            | Ok (entries, window) ->
            let { Keeper_tool_call_view.latest_ts
                ; latest_age_s
                ; coverage_gaps
                ; health
                ; stale_reason
                }
              =
              Keeper_tool_call_view.source_status
                ?period
                ~masc_root
                ~keeper_name:name
                ~now:(Time_compat.now ())
                entries
            in
            let dashboard_surface = "/api/v1/keepers/:name/tool-calls" in
            `OK,
            `Assoc ([
              ("keeper", `String name);
              ("count", `Int (List.length entries));
              ("source", `String "tool_call_io");
              ( "producer",
                `String
                  "keeper_hooks_agent_core.post_tool_use|mcp_server_eio_call_tool.runtime_mcp" );
              ("durable_store", `String (Filename.concat masc_root "tool_calls"));
              ("dashboard_surface", `String dashboard_surface);
              ("freshness_slo_s", `Float freshness_slo_s);
              ("latest_ts_unix", Json_util.float_opt_to_json latest_ts);
              ( "latest_ts_iso",
                match latest_ts with
                | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts)
                | None -> `Null );
              ("latest_age_s", Json_util.float_opt_to_json latest_age_s);
              ("health", `String health);
              ( "stale_reason",
                if stale_reason = "" then `Null else `String stale_reason );
              ("coverage_gaps", `List coverage_gaps);
              ("entries", `List entries);
            ] @ window))
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd
;;
