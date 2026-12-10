(* See server_dashboard_http_keeper_prompt_reads.mli. *)

module Http = Http_server_eio
module Types = Server_dashboard_http_keeper_api_types
module Limits = Server_dashboard_http_keeper_read_limits

(* Bounded process-local cache for expensive per-turn reads whose persisted
   result for one [(masc_dir, keeper, turn_ref)] is validated against the
   latest day-file stat of its backing store(s). Kept separate from
   [Dashboard_cache] so per-turn keys cannot evict shared fleet/dashboard hot
   keys. *)
module Bounded_turn_cache = struct
  type entry =
    { stamp : string
    ; json : Yojson.Safe.t
    ; expires_at : float
    ; seq : int
    }

  type t =
    { mu : Stdlib.Mutex.t
    ; max_entries : int
    ; ttl_s : float
    ; next_seq : int ref
    ; entries : (string, entry) Hashtbl.t
    ; order : (string * int) Queue.t
    }

  let create ~max_entries ~ttl_s =
    { mu = Stdlib.Mutex.create ()
    ; max_entries
    ; ttl_s
    ; next_seq = ref 0
    ; entries = Hashtbl.create max_entries
    ; order = Queue.create ()
    }
  ;;

  let with_lock t f = Stdlib.Mutex.protect t.mu f ;;

  let rec prune_order_head t ~now =
    match Queue.peek_opt t.order with
    | None -> ()
    | Some (key, expected_seq) ->
      (match Hashtbl.find_opt t.entries key with
       | Some { seq; expires_at; _ } when seq = expected_seq && now <= expires_at -> ()
       | Some { seq; _ } when seq = expected_seq ->
         ignore (Queue.take_opt t.order);
         Hashtbl.remove t.entries key;
         prune_order_head t ~now
       | Some _ | None ->
         ignore (Queue.take_opt t.order);
         prune_order_head t ~now)
  ;;

  let compact_order_if_needed t ~now =
    if Queue.length t.order > t.max_entries * 2
    then (
      let live = Queue.create () in
      Queue.iter
        (fun ((key, expected_seq) as item) ->
          match Hashtbl.find_opt t.entries key with
          | Some { seq; expires_at; _ } when seq = expected_seq && now <= expires_at ->
            Queue.add item live
          | Some { seq; _ } when seq = expected_seq ->
            Hashtbl.remove t.entries key
          | Some _ | None -> ())
        t.order;
      Queue.clear t.order;
      Queue.transfer live t.order)
  ;;

  let rec evict_to_capacity t =
    if Hashtbl.length t.entries >= t.max_entries
    then (
      match Queue.take_opt t.order with
      | None -> ()
      | Some (oldest, expected_seq) ->
        (match Hashtbl.find_opt t.entries oldest with
         | Some { seq; _ } when seq = expected_seq -> Hashtbl.remove t.entries oldest
         | Some _ | None -> ());
        evict_to_capacity t)
  ;;

  let get t ~key ~stamp =
    let now = Time_compat.now () in
    with_lock t (fun () ->
      match Hashtbl.find_opt t.entries key with
      | Some { stamp = cached_stamp; json; expires_at; _ }
        when now <= expires_at && String.equal cached_stamp stamp ->
        Some json
      | Some _ ->
        Hashtbl.remove t.entries key;
        None
      | None -> None)
  ;;

  let set t ~key ~stamp json =
    let now = Time_compat.now () in
    let expires_at = now +. t.ttl_s in
    with_lock t (fun () ->
      prune_order_head t ~now;
      if not (Hashtbl.mem t.entries key) then evict_to_capacity t;
      incr t.next_seq;
      let seq = !(t.next_seq) in
      Queue.add (key, seq) t.order;
      Hashtbl.replace t.entries key { stamp; json; expires_at; seq };
      compact_order_if_needed t ~now)
  ;;
end

let file_stat_stamp path =
  try
    let st = Unix.stat path in
    match st.Unix.st_kind with
    | Unix.S_REG ->
      Printf.sprintf "%s:%d:%d:%d:%h:%h"
        path st.st_dev st.st_ino st.st_size st.st_mtime st.st_ctime
    | Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK) -> path ^ ":non-reg"
  with Unix.Unix_error _ -> path ^ ":absent"
;;

let latest_store_file_stamp store =
  match Dated_jsonl.month_dir_paths_newest_first_result store with
  | Error _ -> None
  | Ok [] -> Some "empty"
  | Ok (month_dir :: _) ->
    (match Dated_jsonl.day_file_paths_newest_first_result month_dir with
     | Error _ -> None
     | Ok [] -> Some (month_dir ^ ":empty")
     | Ok (day_path :: _) -> Some (file_stat_stamp day_path))
;;

let turn_cache_key ~config ~keeper ~turn_ref =
  String.concat "\000"
    [ Workspace.masc_dir config; keeper; Ids.Turn_ref.to_string turn_ref ]
;;

let provider_input_manifest_cache =
  Bounded_turn_cache.create ~max_entries:64 ~ttl_s:60.0
;;

let prompt_captures_index_cache =
  Bounded_turn_cache.create ~max_entries:64 ~ttl_s:30.0
;;

let prompt_capture_cache =
  Bounded_turn_cache.create ~max_entries:64 ~ttl_s:60.0
;;

let prompt_diff_cache =
  Bounded_turn_cache.create ~max_entries:64 ~ttl_s:60.0
;;

let cache_outcome_cache =
  Bounded_turn_cache.create ~max_entries:64 ~ttl_s:15.0
;;

let idle_is_config_independent = function
  | Keeper_cache_outcome_reading.Start_unrecorded -> true
  | Keeper_cache_outcome_reading.Idle { lifetime; _ } ->
    (match lifetime with
     | Keeper_cache_outcome_reading.Lifetime_declared _
     | Keeper_cache_outcome_reading.Lifetime_unrecorded -> true
     | Keeper_cache_outcome_reading.Provider_default_unknown _ -> false)
;;

let cache_outcome_is_settled (reading : Keeper_cache_outcome_reading.reading) =
  match reading.outcome with
  | Keeper_cache_outcome_reading.Not_per_request _ -> true
  | Keeper_cache_outcome_reading.First_request
      { earlier =
          Keeper_cache_outcome_reading.Earlier
            { idle; prefix = Keeper_cache_outcome_reading.Compared _; _ }
      ; _
      } -> idle_is_config_independent idle
  | Keeper_cache_outcome_reading.Turn_not_in_ledger
  | Keeper_cache_outcome_reading.Ledger_row_unreadable _
  | Keeper_cache_outcome_reading.First_request
      { earlier = Keeper_cache_outcome_reading.No_earlier_request _; _ }
  | Keeper_cache_outcome_reading.First_request
      { earlier =
          Keeper_cache_outcome_reading.Earlier
            { prefix = Keeper_cache_outcome_reading.Not_compared _; _ }
      ; _
      } -> false
;;

(* The doors onto one exact turn of one Keeper. Each runs its read on the
   pool: finding a turn decodes store rows newest first, and a live
   provider-input store holds 79-231 MB of them. *)
let handle_turn_get state req reqd ~name ~surface ~read ~error_status ~error_to_string =
  let bad_request detail =
    Http.Response.json_value
      ~status:`Bad_request
      (`Assoc [ "error", `String detail ])
      reqd
  in
  if not (Keeper_config.validate_name name)
  then bad_request (Printf.sprintf "invalid keeper name: %s" name)
  else
    match Server_utils.query_param req "turn_ref" with
    | None -> bad_request "turn_ref query parameter is required"
    | Some raw_turn_ref ->
      (match Ids.Turn_ref.of_string raw_turn_ref with
       | None -> bad_request (Printf.sprintf "invalid turn_ref: %s" raw_turn_ref)
       | Some turn_ref ->
         (match
            read ~config:(Mcp_server.workspace_config state) ~keeper:name ~turn_ref
          with
          | Error detail -> bad_request detail
          | Ok job ->
            let with_surface = function
              | `Assoc fields ->
                `Assoc (("dashboard_surface", `String surface) :: fields)
              | json -> json
            in
            (match
               Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
                 Result.map with_surface (job ()))
             with
             | Ok json ->
               Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd
             | Error error ->
               Http.Response.json_value
                 ~status:(error_status error)
                 (`Assoc [ "error", `String (error_to_string error) ])
                 reqd)))
;;

let snapshot_error_status = function
  | Keeper_provider_input_snapshot.Snapshot_not_found _
  | Keeper_provider_input_snapshot.Part_not_found _ -> `Not_found
  | Keeper_provider_input_snapshot.Unknown_keeper _
  | Keeper_provider_input_snapshot.Store_read_failed _
  | Keeper_provider_input_snapshot.Malformed_snapshot _
  | Keeper_provider_input_snapshot.Invalid_artifact_reference _
  | Keeper_provider_input_snapshot.Artifact_read_failed _
  | Keeper_provider_input_snapshot.Artifact_missing _
  | Keeper_provider_input_snapshot.Artifact_length_mismatch _ -> `Service_unavailable
;;

(* The provider-input doors: the parts of one turn's request, one of those
   parts, and the turn's continuity record. *)
let handle_provider_input_get state req reqd ~name ~surface ~read =
  handle_turn_get
    state
    req
    reqd
    ~name
    ~surface
    ~read
    ~error_status:snapshot_error_status
    ~error_to_string:Keeper_provider_input_snapshot.read_error_to_string
;;

let prompt_capture_error_status = function
  | Keeper_prompt_capture.Unknown_keeper _ -> `Bad_request
  | Keeper_prompt_capture.Not_captured
  | Keeper_prompt_capture.Turn_not_captured _ -> `Not_found
  | Keeper_prompt_capture.Store_read_failed _
  | Keeper_prompt_capture.Malformed _
  | Keeper_prompt_capture.Invalid_artifact_reference _
  | Keeper_prompt_capture.Artifact_read_failed _
  | Keeper_prompt_capture.Artifact_missing _
  | Keeper_prompt_capture.Artifact_length_mismatch _ -> `Service_unavailable
;;

let with_dashboard_surface surface = function
  | `Assoc fields -> `Assoc (("dashboard_surface", `String surface) :: fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as json ->
    json
;;

let handle_prompt_captures_get state req reqd name =
  let bad_request detail =
    Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
  in
  if not (Keeper_config.validate_name name)
  then bad_request (Printf.sprintf "invalid keeper name: %s" name)
  else (
    let limit_result =
      match Server_utils.query_param req "limit" with
      | None -> Ok Keeper_prompt_capture.default_index_limit
      | Some raw ->
        (match int_of_string_opt raw with
         | Some n when n >= 1 -> Ok (Int.min n Limits.trajectory_max_limit)
         | Some _ | None -> Error (Printf.sprintf "invalid limit: %s" raw))
    in
    match limit_result with
    | Error detail -> bad_request detail
    | Ok limit ->
      let config = Mcp_server.workspace_config state in
      let surface = "/api/v1/keepers/:name" ^ Types.keeper_suffix_prompt_captures in
      let computed =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          let store = Keeper_types_support.keeper_prompt_capture_store config name in
          let key =
            String.concat "\000" [ Workspace.masc_dir config; name; Int.to_string limit ]
          in
          let stamp_opt = latest_store_file_stamp store in
          match
            Option.bind stamp_opt (fun stamp ->
              Bounded_turn_cache.get prompt_captures_index_cache ~key ~stamp)
          with
          | Some json -> Ok json
          | None ->
            (match Keeper_prompt_capture.list_recent ~config ~keeper:name ~limit with
             | Ok page ->
               let json =
                 with_dashboard_surface surface (Keeper_prompt_capture.index_page_to_json page)
               in
               (match stamp_opt, latest_store_file_stamp store with
                | Some before, Some after when String.equal before after ->
                  Bounded_turn_cache.set
                    prompt_captures_index_cache
                    ~key
                    ~stamp:before
                    json
                | Some _, Some _ | Some _, None | None, _ -> ());
               Ok json
             | Error _ as err -> err))
      in
      (match computed with
       | Ok json -> Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd
       | Error error ->
         Http.Response.json_value
           ~status:(prompt_capture_error_status error)
           (`Assoc
              [ "error", `String (Keeper_prompt_capture.read_error_to_string error) ])
           reqd))
;;

let handle_prompt_capture_get state req reqd name =
  handle_turn_get
    state
    req
    reqd
    ~name
    ~surface:("/api/v1/keepers/:name" ^ Types.keeper_suffix_prompt_capture)
    ~error_status:prompt_capture_error_status
    ~error_to_string:Keeper_prompt_capture.read_error_to_string
    ~read:(fun ~config ~keeper ~turn_ref ->
      Ok
        (fun () ->
          let key = turn_cache_key ~config ~keeper ~turn_ref in
          let store = Keeper_types_support.keeper_prompt_capture_store config keeper in
          let stamp_opt = latest_store_file_stamp store in
          match
            Option.bind stamp_opt (fun stamp ->
              Bounded_turn_cache.get prompt_capture_cache ~key ~stamp)
          with
          | Some json -> Ok json
          | None ->
            (match Keeper_prompt_capture.read_turn ~config ~keeper ~turn_ref with
             | Ok capture ->
               let json =
                 Keeper_prompt_capture.capture_response_to_json ~keeper capture
               in
               (match stamp_opt, latest_store_file_stamp store with
                | Some before, Some after when String.equal before after ->
                  Bounded_turn_cache.set prompt_capture_cache ~key ~stamp:before json
                | Some _, Some _ | Some _, None | None, _ -> ());
               Ok json
             | Error _ as err -> err)))
;;

let handle_prompt_diff_get state req reqd name =
  let bad_request detail =
    Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
  in
  let parse_turn_ref param_name =
    match Server_utils.query_param req param_name with
    | None -> Error (param_name ^ " query parameter is required")
    | Some raw ->
      (match Ids.Turn_ref.of_string raw with
       | Some turn_ref -> Ok turn_ref
       | None -> Error (Printf.sprintf "invalid %s turn_ref: %s" param_name raw))
  in
  if not (Keeper_config.validate_name name)
  then bad_request (Printf.sprintf "invalid keeper name: %s" name)
  else (
    match parse_turn_ref "from", parse_turn_ref "to" with
    | Error detail, (Ok _ | Error _) | Ok _, Error detail -> bad_request detail
    | Ok from_ref, Ok to_ref ->
      let config = Mcp_server.workspace_config state in
      let surface = "/api/v1/keepers/:name" ^ Types.keeper_suffix_prompt_diff in
      let computed =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          let store = Keeper_types_support.keeper_prompt_capture_store config name in
          let key =
            String.concat
              "\000"
              [ Workspace.masc_dir config
              ; name
              ; Ids.Turn_ref.to_string from_ref
              ; Ids.Turn_ref.to_string to_ref
              ]
          in
          let stamp_opt = latest_store_file_stamp store in
          match
            Option.bind stamp_opt (fun stamp ->
              Bounded_turn_cache.get prompt_diff_cache ~key ~stamp)
          with
          | Some json -> Ok json
          | None ->
            (match
               Keeper_prompt_capture.diff_turns ~config ~keeper:name ~from_ref ~to_ref
             with
             | Ok diff ->
               let json =
                 with_dashboard_surface
                   surface
                   (Keeper_prompt_capture.prompt_diff_to_json diff)
               in
               (match stamp_opt, latest_store_file_stamp store with
                | Some before, Some after when String.equal before after ->
                  Bounded_turn_cache.set prompt_diff_cache ~key ~stamp:before json
                | Some _, Some _ | Some _, None | None, _ -> ());
               Ok json
             | Error _ as err -> err))
      in
      (match computed with
       | Ok json -> Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd
       | Error error ->
         Http.Response.json_value
           ~status:(prompt_capture_error_status error)
           (`Assoc
              [ "error", `String (Keeper_prompt_capture.read_error_to_string error) ])
           reqd))
;;

let handle_provider_input_part_get state req reqd name =
  let include_reply_evidence = Server_utils.query_param req "reply_evidence" = Some "1" in
  handle_provider_input_get
    state
    req
    reqd
    ~name
    ~surface:"/api/v1/keepers/:name/provider-input/part"
    ~read:(fun ~config ~keeper ~turn_ref ->
      match Server_utils.query_param req "index" with
      | None -> Error "index query parameter is required"
      | Some raw_index ->
        (match int_of_string_opt raw_index with
         | Some index when index >= 0 ->
           Ok
             (fun () ->
               let module Snapshot = Keeper_provider_input_snapshot in
               if include_reply_evidence then
                 let open Result.Syntax in
                 let* manifest = Snapshot.read_manifest ~config ~keeper ~turn_ref in
                 let+ part = Snapshot.read_manifest_part ~config ~keeper ~turn_ref ~index manifest in
                 let memory_search_tool_use_id =
                   Server_dashboard_http_keeper_memory_formation.captured_search_tool_use_id ~config manifest part
                 in
                 Snapshot.part_content_to_json ?memory_search_tool_use_id part
               else
                 Snapshot.read_part ~config ~keeper ~turn_ref ~index
                 |> Result.map (fun part -> Snapshot.part_content_to_json part))
         | Some _ | None ->
           Error (Printf.sprintf "invalid index: %s" raw_index)))
;;

let handle_provider_input_manifest_get state req reqd name =
  let include_reply_evidence = Server_utils.query_param req "reply_evidence" = Some "1" in
  handle_provider_input_get
    state
    req
    reqd
    ~name
    ~surface:"/api/v1/keepers/:name/provider-input"
    ~read:(fun ~config ~keeper ~turn_ref ->
      Ok
        (fun () ->
          let key = turn_cache_key ~config ~keeper ~turn_ref in
          (* A client using the strict original manifest must not receive an
             enriched response cached for a client that opted in. *)
          let key = if include_reply_evidence then key ^ "\000reply_evidence" else key in
          let store = Keeper_types_support.keeper_provider_input_store config keeper in
          let stamp_opt = latest_store_file_stamp store in
          match Option.bind stamp_opt (fun stamp ->
            Bounded_turn_cache.get provider_input_manifest_cache ~key ~stamp) with
          | Some json -> Ok json
          | None ->
            (match
               Keeper_provider_input_snapshot.read_manifest
                 ~config
                 ~keeper
                 ~turn_ref
             with
             | Ok manifest ->
               let json =
                 Keeper_provider_input_snapshot.manifest_to_json ~include_reply_evidence manifest in
               (match stamp_opt, latest_store_file_stamp store with
                | Some before, Some after when String.equal before after ->
                  Bounded_turn_cache.set provider_input_manifest_cache ~key ~stamp:before json
                | Some _, Some _ | Some _, None | None, _ -> ());
               Ok json
             | Error _ as err -> err)))
;;

module Snapshot = Keeper_provider_input_snapshot
module Reply_capture = Server_keeper_reply_capture_read

type reply_evidence_error = Unknown_reply | Unknown_reply_part | Reply_evidence_unavailable

let reply_coordinates req =
  Uri.query (Uri.of_string req.Httpun.Request.target)
  |> List.filter (fun (name, _) -> name <> "expected_base_path" && name <> "expected_masc_root")
;;

let parse_reply_id = function
  | [ "reply_id", [ id ] ] when not (String.equal id "") && String.equal (String.trim id) id ->
    Ok id
  | [] | _ :: _ -> Error "reply_id must occur exactly once"
;;

let parse_reply_part coordinates =
  let open Result.Syntax in
  let index_parameters, id_parameters =
    List.partition (fun (name, _) -> String.equal name "index") coordinates
  in
  let* reply_id = parse_reply_id id_parameters in
  match index_parameters with
  | [ "index", [ raw ] ] ->
    (match int_of_string_opt raw with
     | Some index when index >= 0 -> Ok (reply_id, index)
     | Some _ | None -> Error "index must be a nonnegative integer")
  | [] | _ :: _ -> Error "index must occur exactly once"
;;

let resolve_exact_reply ~config ~keeper ~reply_id =
  Server_keeper_reply_capture_read.resolve ~config ~keeper ~reply_id ~expected_turn:None
  |> Result.map_error (function
    | Server_keeper_reply_capture_read.Not_found -> Unknown_reply
    | Unavailable -> Reply_evidence_unavailable)
;;

let reply_evidence_json ~schema ~keeper ~reply_id ~turn_ref fields =
  `Assoc
    ([ "schema", `String schema
     ; "keeper", `String keeper
     ; "reply_id", `String reply_id
     ; "turn_ref", Option.fold ~none:`Null ~some:Ids.Turn_ref.to_yojson turn_ref
     ] @ fields)
;;

type reply_representation =
  { include_message_origin : bool
  ; include_wire_message_rows : bool
  }

let read_reply_evidence
    { include_message_origin; include_wire_message_rows } ~config ~keeper reply_id =
  let open Result.Syntax in
  let+ capture = resolve_exact_reply ~config ~keeper ~reply_id in
  let turn_ref, status, fields =
    match capture with
    | Reply_capture.Legacy turn_ref -> turn_ref, "legacy", []
    | Unobserved turn_ref -> Some turn_ref, "unobserved", []
    | Storage_failed turn_ref -> Some turn_ref, "storage_failed", []
    | Capture_unavailable turn_ref -> Some turn_ref, "capture_unavailable", []
    | Captured { turn_ref; manifest } ->
      let wire_message_rows =
        if include_wire_message_rows then Snapshot.read_reply_message_rows ~config manifest else None
      in
      let json =
        Snapshot.manifest_to_json ~include_reply_evidence:true ~include_message_origin
          ?wire_message_rows manifest
        |> with_dashboard_surface "/api/v1/keepers/:name/provider-input"
      in
      Some turn_ref, "captured", [ "manifest", json ]
  in
  reply_evidence_json ~schema:"masc.keeper-reply-evidence.v1" ~keeper ~reply_id ~turn_ref
    (("status", `String status) :: fields)
;;

let read_reply_evidence_part { include_message_origin; _ } ~config ~keeper (reply_id, index) =
  let open Result.Syntax in
  let* capture = resolve_exact_reply ~config ~keeper ~reply_id in
  match capture with
  | Reply_capture.Legacy _ | Unobserved _ | Storage_failed _ | Capture_unavailable _ -> Error Unknown_reply_part
  | Captured { turn_ref; manifest } ->
    (match Snapshot.read_manifest_part ~config ~keeper ~turn_ref ~index manifest with
     | Ok part ->
       let memory_search_tool_use_id =
         Server_dashboard_http_keeper_memory_formation.captured_search_tool_use_id ~config manifest part
       in
       let content =
         Snapshot.part_content_to_json ?memory_search_tool_use_id ~include_message_origin part
         |> with_dashboard_surface "/api/v1/keepers/:name/provider-input/part"
       in
       Ok (reply_evidence_json ~schema:"masc.keeper-reply-evidence-part.v1" ~keeper ~reply_id
             ~turn_ref:(Some turn_ref) [ "content", content ])
     | Error (Snapshot.Part_not_found _) -> Error Unknown_reply_part
     | Error (Snapshot.Unknown_keeper _ | Store_read_failed _ | Snapshot_not_found _ | Malformed_snapshot _
             | Invalid_artifact_reference _ | Artifact_read_failed _
             | Artifact_missing _ | Artifact_length_mismatch _) -> Error Reply_evidence_unavailable)
;;

let reply_representation (req : Httpun.Request.t) =
  let types =
    Httpun.Headers.get req.headers "accept"
    |> Option.fold ~none:[]
         ~some:(fun accept -> List.map String.trim (String.split_on_char ',' accept))
  in
  let include_wire_message_rows =
    List.mem "application/vnd.masc.reply-wire-message-rows+json" types
  in
  let include_message_origin =
    include_wire_message_rows || List.mem "application/vnd.masc.reply-message-origin+json" types
  in
  { include_message_origin; include_wire_message_rows }
;;

let handle_reply_evidence_read ~parse ~read state req reqd keeper =
  let representation = reply_representation req in
  let extra_headers =
    [ "cache-control", "no-store"; "referrer-policy", "no-referrer"; "vary", "Accept" ]
    @ Server_auth.admitted_cors_headers req
  in
  let respond_error ~status detail =
    Http.Response.json_value ~status ~request:req ~extra_headers
      (`Assoc [ "error", `String detail ]) reqd
  in
  if not (Keeper_config.validate_name keeper)
  then respond_error ~status:`Bad_request "invalid keeper name"
  else
    match parse (reply_coordinates req) with
    | Error detail -> respond_error ~status:`Bad_request detail
    | Ok coordinate ->
      let config = Mcp_server.workspace_config state in
      (match
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           read representation ~config ~keeper coordinate)
       with
       | Ok json -> Http.Response.json_value_on_cpu ~compress:true ~request:req ~extra_headers json reqd
       | Error Unknown_reply -> respond_error ~status:`Not_found "reply not found"
       | Error Unknown_reply_part -> respond_error ~status:`Not_found "reply input part not found"
       | Error Reply_evidence_unavailable ->
         respond_error ~status:`Service_unavailable "reply evidence unavailable")
;;

let handle_reply_evidence_get = handle_reply_evidence_read ~parse:parse_reply_id ~read:read_reply_evidence
let handle_reply_evidence_part_get = handle_reply_evidence_read ~parse:parse_reply_part ~read:read_reply_evidence_part

(* No cost row of a Keeper is older than the Keeper, so the ledger walk opens
   no day file before its creation. *)
let keeper_born_at ~config ~keeper =
  match Keeper_meta_store.read_meta_presence config keeper with
  | Error detail -> Error detail
  | Ok Keeper_meta_store.Meta_absent -> Error (Printf.sprintf "unknown keeper: %s" keeper)
  | Ok (Keeper_meta_store.Meta_not_current detail) -> Error detail
  | Ok (Keeper_meta_store.Meta_present meta) ->
    let created_at = meta.Keeper_meta_contract.created_at in
    (match Workspace_resilience.Time.parse_iso8601_opt created_at with
     | Some born_at -> Ok born_at
     | None ->
       Error
         (Printf.sprintf
            "keeper %s: created_at %S is not an ISO 8601 time"
            keeper
            created_at))
;;

(* The default lifetime of the provider that answers [runtime_id] in the
   running configuration. A runtime the configuration no longer holds names no
   provider, which is not the same as a provider that declares nothing. *)
let provider_default_cache_ttl_s runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | None -> Error Keeper_cache_outcome_reading.Runtime_inactive
  | Some runtime ->
    (match
       Llm_provider.Catalog_snapshot.default_cache_ttl_s
         (Llm_provider.Catalog_snapshot.current ())
         ~provider_id:(Runtime_schema.catalog_provider_id runtime.Runtime_instance.provider)
     with
     | Some lifetime_s -> Ok lifetime_s
     | None -> Error Keeper_cache_outcome_reading.Default_undeclared)
;;

let handle_cache_outcome_get state req reqd name =
  handle_turn_get
    state
    req
    reqd
    ~name
    ~surface:("/api/v1/keepers/:name" ^ Types.keeper_suffix_cache_outcome)
    ~read:(fun ~config ~keeper ~turn_ref ->
      Result.map
        (fun born_at () ->
          let key = turn_cache_key ~config ~keeper ~turn_ref in
          let pi_store = Keeper_types_support.keeper_provider_input_store config keeper in
          let cost_store =
            Cost_ledger.store_of_base_path ~base_path:config.Workspace.base_path
          in
          let current_stamp () =
            match latest_store_file_stamp pi_store, latest_store_file_stamp cost_store with
            | Some pi_s, Some cost_s -> Some (pi_s ^ "\000" ^ cost_s)
            | None, _ | Some _, None -> None
          in
          let stamp_opt = current_stamp () in
          match Option.bind stamp_opt (fun stamp ->
            Bounded_turn_cache.get cache_outcome_cache ~key ~stamp) with
          | Some json -> Ok json
          | None ->
            (match
               Keeper_cache_outcome.read
                 ~config
                 ~keeper
                 ~turn_ref
                 ~born_at
                 ~provider_default_s:provider_default_cache_ttl_s
             with
             | Ok reading ->
               let json = Keeper_cache_outcome_reading.to_json reading in
               if cache_outcome_is_settled reading
               then (
                 match stamp_opt, current_stamp () with
                 | Some before, Some after when String.equal before after ->
                   Bounded_turn_cache.set cache_outcome_cache ~key ~stamp:before json
                 | Some _, Some _ | Some _, None | None, _ -> ());
               Ok json
             | Error _ as err -> err))
        (keeper_born_at ~config ~keeper))
    ~error_status:(fun (Keeper_cache_outcome.Ledger_unreadable _) -> `Service_unavailable)
    ~error_to_string:Keeper_cache_outcome.read_error_to_string
;;
