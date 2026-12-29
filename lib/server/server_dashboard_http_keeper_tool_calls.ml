(* See server_dashboard_http_keeper_tool_calls.mli. *)

module Http = Http_server_eio

(* The row a client reads. The server judges the outcome from the record's
   disposition and wire outcome, so no client classifies those words itself. *)
let post_observation row =
  match Keeper_surface_post.recorded_post row with
  | Some post ->
      [ "post_observation",
        `Assoc ["service", `String post.service; "has_receipt", `Bool post.has_receipt] ]
  | None -> []
;;

let public_row row =
  match Keeper_tool_definition_source.annotate_row row with
  | `Assoc fields ->
    let outcome =
      Tool_result.recorded_call_outcome_to_string (Tool_result.recorded_call_outcome row)
    in
    `Assoc (("outcome", `String outcome) :: fields)
  | other -> other
;;

(* Do not send the full admin ledger to a Patchbay trace. The regular
   inspector keeps its existing wire contract. A reduced turn read never
   copies arbitrary fields, even on a store error. *)
let trace_row ~keeper_name row =
  let outcome = Tool_result.recorded_call_outcome row in
  let receipt = post_observation row in
  let reference =
    match receipt, Safe_ops.json_string_opt "post_approval_ref" row with
    | _ :: _, Some raw ->
        (match Agent_core_sha256.of_hex raw with
         | Ok digest -> ["post_approval_ref", `String (Agent_core_sha256.to_hex digest)]
         | Error _ -> [])
    | [], _ | _ :: _, None -> []
  in
  let failure_effect =
    match outcome, Safe_ops.json_string_opt "tool" row with
    | Tool_result.Recorded_failed, Some "keeper_surface_post" ->
        (match Option.bind (Safe_ops.json_string_opt "post_failure_effect" row)
                  Tool_result.failure_effect_disposition_of_string with
         | Some how -> ["post_failure_effect", `String (Tool_result.failure_effect_disposition_to_string how)]
         | None -> [])
    | (Recorded_succeeded | Recorded_deferred | Recorded_failed | Recorded_unsettled | Recorded_malformed), _ ->
        []
  in
  let number key =
    match Safe_ops.json_member_opt key row with
    | Some (`Float n) when Float.is_finite n -> `Float n
    | Some (`Int n) -> `Int n
    | Some _ | None -> `Null
  in
  let tool = Json_encode.string_opt (Safe_ops.json_string_opt "tool" row) in
  `Assoc
    ([ "keeper", `String keeper_name; "record_kind", `String "tool_call"
     ; "ts", number "ts"; "tool", tool; "duration_ms", number "duration_ms"
     ; "outcome", `String (Tool_result.recorded_call_outcome_to_string outcome) ]
     @ receipt @ reference @ failure_effect)
;;

let trace_response ~config ~keeper_name req =
  let invalid detail =
    Some (`Bad_request, Server_refusal.json
            ~code:Server_refusal.Code.(Keeper_read Invalid_activity_window) detail)
  in
  match Server_keeper_call_window.parse req,
        Server_utils.int_query_param req "limit" ~default:Keeper_tool_call_view.default_limit with
  | Error detail, _ | _, Error detail -> invalid detail
  | Ok selection, Ok limit ->
      let limit = limit |> max 1 |> min Keeper_tool_call_view.max_limit in
      match Server_keeper_call_window.read ~config ~scope:`Workspace ~keeper_name ~limit selection with
      | Error Missing_turn ->
          Some (`Not_found, Server_refusal.json ~code:Server_refusal.Code.(Keeper_read Tool_call_not_found)
            "No such finished turn")
      | Error (Unavailable _) ->
          Some (`Service_unavailable, Server_refusal.json
            ~code:Server_refusal.Code.(Keeper_read Tool_call_store_unavailable) "Turn records unavailable")
      | Ok { rows; period; window } ->
          let status = Keeper_tool_call_view.source_status ?period ~masc_root:(Workspace.masc_dir config)
              ~keeper_name ~now:(Time_compat.now ()) rows in
          let entries = List.map (trace_row ~keeper_name) rows in
          Some (`OK, `Assoc
            ([ "keeper", `String keeper_name; "count", `Int (List.length entries)
             ; "health", `String status.health; "entries", `List entries ] @ window))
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
              ; "entry", public_row row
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
  let projection = List.filter_map (fun (key, values) ->
      if key = "projection" then Some values else None) query in
  match projection with
  | [["patchbay"]] when batch_parameters = [] && execution_parameters = []
       && List.mem_assoc "turn_ref" query && Keeper_config.validate_name keeper_name ->
      trace_response ~config ~keeper_name req
  | _ :: _ ->
      error `Bad_request Server_refusal.Code.(Keeper_read Invalid_activity_window)
        "projection=patchbay requires a single turn_ref"
  | [] ->
  match batch_parameters, execution_parameters with
  | (_ :: _, _ | [], _ :: _) when List.mem_assoc "turn_ref" query || List.mem_assoc "selection" query ->
    error `Bad_request
      Server_refusal.Code.(Keeper_read Invalid_execution_query)
      "turn_ref or selection cannot be combined with an execution lookup"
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
            ; "entries", `List (List.map public_row rows)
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
    match
      Server_utils.int_query_param req "window_hours"
        ~default:Keeper_tool_stats.default_window_hours
    with
    | Error detail ->
      Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
    | Ok window_hours ->
    let config = (Mcp_server.workspace_config state) in
    let masc_root = Workspace.masc_dir config in
    let window_hours = Keeper_tool_stats.clamp_window_hours window_hours in
    Http.Response.json_value_of_work ~request:req
      (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         ( `OK
         , Keeper_tool_stats.read ~masc_root ~keeper_name:name ~window_hours
           |> Keeper_tool_stats.to_json )))
      reqd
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
    match
      Server_utils.int_query_param req "limit" ~default:Keeper_tool_call_view.default_limit
    with
    | Error detail ->
      Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
    | Ok limit ->
    let limit = limit |> max 1 |> min Keeper_tool_call_view.max_limit in
    match Server_keeper_call_window.parse req with
    | Error detail ->
      let code = Server_refusal.Code.(Keeper_read Invalid_activity_window) in
      Http.Response.json_value ~status:(Server_refusal.Code.default_status code) ~compress:true ~request:req
        (Server_refusal.json ~code detail)
        reqd
    | Ok selection ->
    let config = (Mcp_server.workspace_config state) in
    let masc_root = Workspace.masc_dir config in
    (* The durable index selects this Keeper before limiting rows. A fleet
       tail cannot bound the requested Keeper's history when others are busy.
       Keep ledger/index I/O off the request domain and preserve chronological
       order and row annotation from the existing response contract. *)
    let status, json =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            match Server_keeper_call_window.read ~config ~scope:`Workspace
                    ~keeper_name:name ~limit selection with
            | Error Missing_turn ->
              `Not_found,
              Server_refusal.json ~code:Server_refusal.Code.(Keeper_read Tool_call_not_found)
                "No finished turn with this reference exists for this Keeper"
            | Error (Unavailable detail) ->
              `Service_unavailable,
              tool_call_store_unavailable_json ~keeper_name:name detail
            | Ok { rows; period; window } ->
            let entries = List.map public_row rows in
            let { Keeper_tool_call_view.latest_ts
                ; latest_age_s
                ; coverage_gaps
                ; gap_summary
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
              ("freshness_slo_s", `Float Dashboard_tool_source_freshness.tool_call_freshness_slo_s);
              ("latest_ts_unix", Json_encode.float_opt latest_ts);
              ( "latest_ts_iso",
                match latest_ts with
                | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts)
                | None -> `Null );
              ("latest_age_s", Json_encode.float_opt latest_age_s);
              ("health", `String health);
              ( "stale_reason",
                if stale_reason = "" then `Null else `String stale_reason );
              ("coverage_gaps", `List coverage_gaps);
              ("gap_summary", gap_summary);
              ("entries", `List entries);
            ] @ window))
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd
;;
