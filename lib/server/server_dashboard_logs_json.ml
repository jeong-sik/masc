(* Dashboard /logs endpoint JSON builder.

   Wraps a slice of [Log.Ring] entries with retention metadata,
   the applied query parameters, and cursor information (latest_seq /
   oldest_seq) so the dashboard can fetch deltas via [since_seq].

   Extracted from [Server_routes_http_routes_dashboard] (godfile decomp).
   Pure JSON builder over [Log.Ring.entry list] - the ring read happens
   in the caller. *)


let store_path ~masc_root =
  Filename.concat
    (Filename.concat masc_root Common.logs_dirname)
    (Printf.sprintf
       "system_log_%s.jsonl"
       (Log.format_utc_date_of (Unix.gettimeofday ())))
;;

let selectors_json = function
  | None -> `Null
  | Some selectors ->
    `List
      (List.map
         (fun selector -> `String (Log.category_selector_to_string selector))
         selectors)
;;

type installation_answer =
  { installation : string
  ; unreadable_rows : int
  }

let installation_query_fields = function
  | None -> []
  | Some { installation; unreadable_rows } ->
    [ "installation", `String installation; "unreadable_rows", `Int unreadable_rows ]
;;

let build
      ?installation
      ~(config : Workspace.config)
      ~limit
      ~level_filter
      ~applied_level
      ~min_level
      ~module_filter
      ~since_seq
      ~before_seq
      ~categories
      ~exclude_categories
      ~(ring_bounds : Log.Ring.bounds)
      (entries : Log.Ring.entry list)
  : Yojson.Safe.t
  =
  let masc_root = Workspace.masc_dir config in
  let newest =
    match entries with
    | [] -> None
    | entry :: _ -> Some entry
  in
  let oldest = List.fold_left (fun _ entry -> Some entry) None entries in
  let entry_seq_json = Option.map (fun (entry : Log.Ring.entry) -> entry.seq) in
  let entry_ts_json = Option.map (fun (entry : Log.Ring.entry) -> entry.ts) in
  match Log.Ring.to_json entries with
  | `Assoc fields ->
    `Assoc
      ([ "generated_at_iso", `String (Masc_domain.now_iso ())
       ; "dashboard_surface", `String "/api/v1/dashboard/logs"
       ; ( "source"
         , `String
             (match installation with
              | None -> "masc_log_ring"
              | Some _ -> "system_log_daily_files") )
       ; ( "retention"
         , `Assoc
             [ "scope", `String "dashboard_logs"
             ; "workspace_root", `String masc_root
             ; "buffer", `String "Log.Ring"
             ; "capacity", `Int Log.Ring.capacity
             ; "durable_store", `String (store_path ~masc_root)
             ; "file_pattern", `String "system_log_YYYY-MM-DD.jsonl"
             ; "keep_days", `Int 7
             ; ( "cache_policy"
               , `String
                   "uncached; reads in-memory ring backed by daily JSONL sink; \
                    delta cursor via since_seq" )
             ] )
       ; ( "query"
         , `Assoc
             ([ "limit", `Int limit
             ; "level", `String level_filter
             ; "applied_level", `String (Log.level_to_string applied_level)
             ; "min_level", `Int min_level
             ; "module", `String module_filter
             ; "since_seq", Json_util.int_opt_to_json since_seq
             ; "before_seq", Json_util.int_opt_to_json before_seq
             ; "category", selectors_json categories
             ; "exclude_category", selectors_json exclude_categories
             ]
             @ installation_query_fields installation) )
       ; "returned", `Int (List.length entries)
       ; "latest_seq", Json_util.int_opt_to_json (entry_seq_json newest)
       ; "oldest_seq", Json_util.int_opt_to_json (entry_seq_json oldest)
       ; "latest_ts_iso", Json_util.string_opt_to_json (entry_ts_json newest)
         (* Live-window truth: with [dropped_before] true, an empty or
            thin result below [start_seq] means "outside the ring
            window" (consult [retention.durable_store]), not "did not
            happen". *)
       ; ( "ring"
         , `Assoc
             [ "start_seq", `Int ring_bounds.Log.Ring.start_seq
             ; "total", `Int ring_bounds.Log.Ring.total
             ; "dropped_before", `Bool ring_bounds.Log.Ring.dropped_before
             ] )
       ]
       @ fields)
  | json -> json
;;
