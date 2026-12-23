open Result.Syntax

(* ========================================================================= *)
(* 1. Query.dashboardLogs (/api/v1/dashboard/logs)                           *)
(* ========================================================================= *)

let default_logs_limit = 200
let max_logs_limit = 3000

type dashboard_logs_source =
  | Masc_log_ring
  | System_log_daily_files

type dashboard_logs_retention =
  { dlr_scope : string
  ; dlr_workspace_root : string
  ; dlr_buffer : string
  ; dlr_capacity : int
  ; dlr_durable_store : string
  ; dlr_file_pattern : string
  ; dlr_keep_days : int
  ; dlr_cache_policy : string
  }

type dashboard_logs_query =
  { dlq_limit : int
  ; dlq_level : string
  ; dlq_applied_level : Log.level
  ; dlq_min_level : int
  ; dlq_module : string
  ; dlq_since_seq : int option
  ; dlq_before_seq : int option
  ; dlq_category : string list option
  ; dlq_exclude_category : string list option
  ; dlq_installation : string option
  ; dlq_unreadable_rows : int option
  }

type dashboard_logs_snapshot =
  { dls_generated_at_iso : string
  ; dls_dashboard_surface : string
  ; dls_source : dashboard_logs_source
  ; dls_retention : dashboard_logs_retention
  ; dls_query : dashboard_logs_query
  ; dls_returned : int
  ; dls_total : int
  ; dls_latest_seq : int option
  ; dls_oldest_seq : int option
  ; dls_latest_ts_iso : string option
  ; dls_ring : Log.Ring.bounds
  ; dls_entries : Log.Ring.entry list
  }

let dashboard_logs_store_path ~masc_root =
  Filename.concat
    (Filename.concat masc_root Common.logs_dirname)
    (Printf.sprintf "system_log_%s.jsonl"
       (Log.format_utc_date_of (Time_compat.now ())))

let parse_category_selectors ~param (raw_opt : string list option) :
    (Log.category_selector list option, Gql_field_error.t) result =
  match raw_opt with
  | None -> Ok None
  | Some names ->
      let cleaned =
        List.concat_map
          (fun raw ->
            raw |> String.split_on_char ',' |> List.map String.trim
            |> List.filter (fun s -> not (String.equal s "")))
          names
      in
      let rec loop acc = function
        | [] ->
            Ok
              (match List.rev acc with
               | [] -> None
               | selectors -> Some selectors)
        | name :: rest -> (
            match Log.category_selector_of_string_opt name with
            | Some selector -> loop (selector :: acc) rest
            | None ->
                Error
                  (Gql_field_error.Failed
                     (Printf.sprintf
                        "invalid_log_category: %s=%S (each name must be a log \
                         category or uncategorized)"
                        param name)))
      in
      loop [] cleaned

let row_installation (entry : Log.Ring.entry) =
  match entry.details with
  | `Assoc fields -> (
      match List.assoc_opt "installation_id" fields with
      | Some (`String installation) -> Some installation
      | Some
          (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
      | None ->
          None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let fold_file_lines path ~init ~f =
  if not (Sys.file_exists path) then Ok init
  else
    match open_in_bin path with
    | exception Sys_error message -> Error message
    | channel ->
        let rec go acc line_no =
          match input_line channel with
          | exception End_of_file -> Ok acc
          | exception Sys_error message ->
              Error (Printf.sprintf "%s: %s" path message)
          | line -> (
              match f acc ~line_no line with
              | Ok acc -> go acc (line_no + 1)
              | Error _ as error -> error)
        in
        Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
            go init 1)

type installation_rows =
  { ir_entries : Log.Ring.entry list
  ; ir_unreadable_rows : int
  }

let read_installation_rows ~logs_dir ~now ~installation ~limit ~min_level =
  let needle =
    "\"installation_id\":" ^ Yojson.Safe.to_string (`String installation)
  in
  let kept = Queue.create () in
  let unreadable = ref 0 in
  let read_day path =
    fold_file_lines path ~init:() ~f:(fun () ~line_no line ->
        if not (String_util.contains_substring line needle) then Ok ()
        else
          match Yojson.Safe.from_string line with
          | exception Yojson.Json_error _ ->
              incr unreadable;
              Ok ()
          | json -> (
              match Log.Ring.entry_of_json json with
              | exception Log.Ring.Entry_decode_error message ->
                  Error (Printf.sprintf "%s line %d: %s" path line_no message)
              | entry ->
                  if
                    Option.equal String.equal (row_installation entry)
                      (Some installation)
                    && Log.level_to_int entry.level >= min_level
                  then (
                    Queue.add entry kept;
                    if Queue.length kept > limit then ignore (Queue.pop kept));
                  Ok ()))
  in
  let day offset =
    Log.Ring.log_file_path logs_dir (Log.format_utc_date_of (now -. offset))
  in
  let* () = read_day (day 86_400.) in
  let* () = read_day (day 0.) in
  Ok
    { ir_entries = List.rev (List.of_seq (Queue.to_seq kept))
    ; ir_unreadable_rows = !unreadable
    }

let diagnostic_kind_to_json_string = function
  | Log.External_signal signal ->
      Yojson.Safe.to_string
        (`Assoc
           [ ("kind", `String "external_signal")
           ; ("signal", `String (Log.external_signal_to_string signal))
           ])
  | Log.Agent_decode_failure ->
      Yojson.Safe.to_string (`Assoc [ ("kind", `String "agent_decode_failure") ])

let read_dashboard_logs ~(config : Workspace.config) ~limit ~level ~module_filter
    ~since_seq ~before_seq ~category ~exclude_category ~installation :
    (dashboard_logs_snapshot, Gql_field_error.t) result =
  let limit =
    Option.value ~default:default_logs_limit limit
    |> max 1 |> min max_logs_limit
  in
  let level_filter = Option.value ~default:"DEBUG" level in
  let* applied_level =
    match Log.level_of_string_opt level_filter with
    | Some l -> Ok l
    | None ->
        Error
          (Gql_field_error.Failed
             (Printf.sprintf
                "invalid_log_level: level %S must be one of debug, info, warn, \
                 warning, error"
                level_filter))
  in
  let min_level = Log.level_to_int applied_level in
  let* categories = parse_category_selectors ~param:"category" category in
  let* exclude_categories =
    parse_category_selectors ~param:"excludeCategory" exclude_category
  in
  let module_filter = Option.value ~default:"" module_filter in
  let norm_seq = function
    | Some n when n >= 0 -> Some n
    | Some _ | None -> None
  in
  let since_seq = norm_seq since_seq in
  let before_seq = norm_seq before_seq in
  let installation_opt =
    match installation with
    | None -> None
    | Some raw -> (
        match String.trim raw with "" -> None | trimmed -> Some trimmed)
  in
  let build_snapshot ~source ~installation_query ~unreadable_rows ~ring_bounds
      (entries : Log.Ring.entry list) =
    let masc_root = Workspace.masc_dir config in
    let newest =
      match entries with [] -> None | entry :: _ -> Some entry
    in
    let oldest = List.fold_left (fun _ entry -> Some entry) None entries in
    let selectors_to_strings =
      Option.map (List.map Log.category_selector_to_string)
    in
    { dls_generated_at_iso = Masc_domain.now_iso ()
    ; dls_dashboard_surface = "/api/v1/dashboard/logs"
    ; dls_source = source
    ; dls_retention =
        { dlr_scope = "dashboard_logs"
        ; dlr_workspace_root = masc_root
        ; dlr_buffer = "Log.Ring"
        ; dlr_capacity = Log.Ring.capacity
        ; dlr_durable_store = dashboard_logs_store_path ~masc_root
        ; dlr_file_pattern = "system_log_YYYY-MM-DD.jsonl"
        ; dlr_keep_days = 7
        ; dlr_cache_policy =
            "uncached; reads in-memory ring backed by daily JSONL sink; delta \
             cursor via since_seq"
        }
    ; dls_query =
        { dlq_limit = limit
        ; dlq_level = level_filter
        ; dlq_applied_level = applied_level
        ; dlq_min_level = min_level
        ; dlq_module = module_filter
        ; dlq_since_seq = since_seq
        ; dlq_before_seq = before_seq
        ; dlq_category = selectors_to_strings categories
        ; dlq_exclude_category = selectors_to_strings exclude_categories
        ; dlq_installation = installation_query
        ; dlq_unreadable_rows = unreadable_rows
        }
    ; dls_returned = List.length entries
    ; dls_total = ring_bounds.Log.Ring.total
    ; dls_latest_seq = Option.map (fun (e : Log.Ring.entry) -> e.seq) newest
    ; dls_oldest_seq = Option.map (fun (e : Log.Ring.entry) -> e.seq) oldest
    ; dls_latest_ts_iso = Option.map (fun (e : Log.Ring.entry) -> e.ts) newest
    ; dls_ring = ring_bounds
    ; dls_entries = entries
    }
  in
  match installation_opt with
  | None ->
      let entries =
        Log.Ring.recent ~limit ~min_level ~module_filter ?since_seq ?before_seq
          ?categories ?exclude_categories ()
      in
      let ring_bounds = Log.Ring.bounds () in
      Ok
        (build_snapshot ~source:Masc_log_ring ~installation_query:None
           ~unreadable_rows:None ~ring_bounds entries)
  | Some inst ->
      let conflicts =
        List.filter_map Fun.id
          [ (if String.equal module_filter "" then None else Some "module")
          ; Option.map (fun _ -> "category") categories
          ; Option.map (fun _ -> "excludeCategory") exclude_categories
          ; Option.map (fun _ -> "sinceSeq") since_seq
          ; Option.map (fun _ -> "beforeSeq") before_seq
          ]
      in
      if conflicts <> [] then
        Error
          (Gql_field_error.Failed
             (Printf.sprintf
                "installation_query_conflict: installation reads the daily \
                 files and takes only limit and level (conflicts: %s)"
                (String.concat ", " conflicts)))
      else
        let logs_dir =
          Filename.concat (Workspace.masc_dir config) Common.logs_dirname
        in
        let read_result =
          Domain_pool_ref.submit_io_or_inline
            ~name:"Graphql_logs_and_keeper_memory.dashboardLogs.installation"
            (fun () ->
              read_installation_rows ~logs_dir ~now:(Time_compat.now ())
                ~installation:inst ~limit ~min_level)
        in
        match read_result with
        | Error message ->
            Error
              (Gql_field_error.Failed
                 (Printf.sprintf "log_files_unreadable (%s): %s" inst message))
        | Ok { ir_entries; ir_unreadable_rows } ->
            let ring_bounds = Log.Ring.bounds () in
            Ok
              (build_snapshot ~source:System_log_daily_files
                 ~installation_query:(Some inst)
                 ~unreadable_rows:(Some ir_unreadable_rows) ~ring_bounds
                 ir_entries)
