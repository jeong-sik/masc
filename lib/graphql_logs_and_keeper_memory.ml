module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

let ( let* ) = Result.bind

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

type sandbox_logs_reader =
  config:Workspace.config ->
  keeper_name:string ->
  timeout_sec:float ->
  tail:int ->
  (Keeper_sandbox_control.sandbox_logs, Keeper_sandbox_control.sandbox_logs_error)
  result

let sandbox_logs_reader_ref : sandbox_logs_reader option Atomic.t =
  Atomic.make None

(* ------------------------------------------------------------------------- *)
(* Shared Keeper authorization helpers (fail closed on missing judge/state)  *)
(* ------------------------------------------------------------------------- *)

let require_reads_keeper (auth : authorized) :
    (string -> bool, Gql_field_error.t) result =
  match auth.reads_keeper with
  | Some judge -> Ok judge
  | None ->
      Error (Gql_field_error.Failed "Keeper read judge is not configured")

let require_readable_keeper (auth : authorized) keeper :
    (unit, Gql_field_error.t) result =
  let* reads_keeper = require_reads_keeper auth in
  if not (reads_keeper keeper) then
    Error
      (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  else if not (Keeper_config.validate_name keeper) then
    Error (Gql_field_error.Failed (Keeper_config.invalid_name_error keeper))
  else Ok ()

let require_sandbox_logs_access (auth : authorized) keeper :
    (unit, Gql_field_error.t) result =
  let* state =
    match auth.authz_state with
    | Some s -> Ok s
    | None ->
        Error
          (Gql_field_error.Failed
             "Keeper authorization state is not configured")
  in
  if
    not
      (Keeper_access.check ~state ~caller:(Keeper_access.Caller auth.caller)
         ~scope:Keeper_access_scope.Sandbox_or_stop ~keeper)
  then
    Error
      (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  else if not (Keeper_access.pat_allows_keeper_mutation auth.caller) then
    Error
      (Gql_field_error.Forbidden
         (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper))
  else Ok ()

(* ========================================================================= *)
(* Query.dashboardLogs (/api/v1/dashboard/logs)                              *)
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

(* ========================================================================= *)
(* Query.keeperSandboxLogs (/api/v1/gate/keeper-sandbox-logs)                *)
(* ========================================================================= *)

type sandbox_logs_state =
  | Sls_available
  | Sls_no_instance
  | Sls_no_local_stream

(* Runs directly on the caller's Eio fiber (main domain), never inside
   [Domain_pool_ref.submit_io_or_inline], because
   [Keeper_sandbox_control.logs] invokes [Process_eio.run_argv_with_status_split]
   which uses the main domain's [Eio.Switch], process manager, and clock. *)
let read_keeper_sandbox_logs ~(auth : authorized) ~keeper ~tail :
    ( string
      * ( Keeper_sandbox_control.sandbox_logs
        , Keeper_sandbox_control.sandbox_logs_error )
        result
    , Gql_field_error.t )
    result =
  let keeper_name = String.trim keeper in
  if String.equal keeper_name "" then
    Error (Gql_field_error.Failed "name is required")
  else
    let* () = require_sandbox_logs_access auth keeper_name in
    let tail =
      Option.value ~default:Keeper_sandbox_control.default_log_tail tail
    in
    let timeout_sec =
      Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()
    in
    let read =
      Option.value ~default:Keeper_sandbox_control.logs
        (Atomic.get sandbox_logs_reader_ref)
    in
    Ok (keeper_name, read ~config:auth.config ~keeper_name ~timeout_sec ~tail)

(* ========================================================================= *)
(* Query.keeperMemoryHealth                                                  *)
(* ========================================================================= *)

type memory_health_answer =
  { reading : Keeper_memory_health.row list Keeper_memory_health.reading
  ; asked : Keeper_memory_health.row option
        (** The row of the Keeper the query named. *)
  ; totals : Keeper_memory_health_totals.t
  }

let read_keeper_memory_health ~(auth : authorized) ~keeper :
    (memory_health_answer, Gql_field_error.t) result =
  let* reads_keeper = require_reads_keeper auth in
  let base_path = auth.config.Workspace.base_path in
  let on_worker read = Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ read) in
  let answer ~asked (reading : _ Keeper_memory_health.reading) =
    Ok { reading; asked; totals = Keeper_memory_health.totals reading.rows }
  in
  match Option.map String.trim keeper with
  | Some "" -> Error (Gql_field_error.Failed "keeper is empty")
  | Some keeper when not (reads_keeper keeper) ->
      Error
        (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  | Some keeper ->
      let reading =
        on_worker (fun () -> Keeper_memory_health.read_row ~base_path ~keeper)
      in
      answer ~asked:reading.rows
        { reading with rows = Option.to_list reading.rows }
  | None ->
      let reading =
        on_worker (fun () -> Keeper_memory_health.read_fleet ~base_path)
      in
      let readable (row : Keeper_memory_health.row) =
        reads_keeper row.health.keeper_id
      in
      answer ~asked:None
        { reading with rows = List.filter readable reading.rows }

(* ========================================================================= *)
(* GraphQL schema builders (polymorphic in ['ctx]; all enums inside!)        *)
(* ========================================================================= *)

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (authorized, Gql_field_error.t) result) =
  (* --- Logs enums & objects --- *)
  let dashboard_log_level_enum =
    Schema.enum "DashboardLogLevel"
      ~values:
        [ Schema.enum_value "DEBUG" ~value:Log.Debug
        ; Schema.enum_value "INFO" ~value:Log.Info
        ; Schema.enum_value "WARN" ~value:Log.Warn
        ; Schema.enum_value "ERROR" ~value:Log.Error
        ]
  in
  let dashboard_logs_source_enum =
    Schema.enum "DashboardLogsSource"
      ~values:
        [ Schema.enum_value "MASC_LOG_RING" ~value:Masc_log_ring
        ; Schema.enum_value "SYSTEM_LOG_DAILY_FILES"
            ~value:System_log_daily_files
        ]
  in
  let dashboard_logs_retention_typ =
    Schema.obj "DashboardLogsRetention"
      ~fields:
        [ Schema.field "scope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) -> r.dlr_scope)
        ; Schema.field "workspaceRoot"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) ->
              r.dlr_workspace_root)
        ; Schema.field "buffer"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) -> r.dlr_buffer)
        ; Schema.field "capacity"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) -> r.dlr_capacity)
        ; Schema.field "durableStore"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) ->
              r.dlr_durable_store)
        ; Schema.field "filePattern"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) ->
              r.dlr_file_pattern)
        ; Schema.field "keepDays"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) -> r.dlr_keep_days)
        ; Schema.field "cachePolicy"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_logs_retention) ->
              r.dlr_cache_policy)
        ]
  in
  let dashboard_logs_query_typ =
    Schema.obj "DashboardLogsQuery"
      ~fields:
        [ Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_limit)
        ; Schema.field "level"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_level)
        ; Schema.field "appliedLevel"
            ~typ:(Schema.non_null dashboard_log_level_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_applied_level)
        ; Schema.field "minLevel"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_min_level)
        ; Schema.field "module"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_module)
        ; Schema.field "sinceSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_since_seq)
        ; Schema.field "beforeSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_before_seq)
        ; Schema.field "category"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_category)
        ; Schema.field "excludeCategory"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) ->
              q.dlq_exclude_category)
        ; Schema.field "installation"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_installation)
        ; Schema.field "unreadableRows"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (q : dashboard_logs_query) -> q.dlq_unreadable_rows)
        ]
  in
  let dashboard_logs_ring_typ =
    Schema.obj "DashboardLogsRing"
      ~fields:
        [ Schema.field "startSeq"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Log.Ring.bounds) -> b.start_seq)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Log.Ring.bounds) -> b.total)
        ; Schema.field "droppedBefore"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Log.Ring.bounds) -> b.dropped_before)
        ]
  in
  let dashboard_log_entry_typ =
    Schema.obj "DashboardLogEntry"
      ~fields:
        [ Schema.field "seq"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.seq)
        ; Schema.field "ts"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.ts)
        ; Schema.field "level"
            ~typ:(Schema.non_null dashboard_log_level_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.level)
        ; Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> Log.source_to_string e.source)
        ; Schema.field "module"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.module_name)
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Option.value ~default:"system" e.keeper_name)
        ; Schema.field "turnId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.turn_id)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.message)
        ; Schema.field "detailsJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Yojson.Safe.to_string e.details)
        ; Schema.field "category"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Option.map
                (fun c -> Log.category_selector_to_string (Log.Category c))
                e.category)
        ; Schema.field "diagnosticKindJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) ->
              Option.map diagnostic_kind_to_json_string e.diagnostic_kind)
        ; Schema.field "diagnosticRecorded"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Log.Ring.entry) -> e.diagnostic_recorded)
        ]
  in
  let dashboard_logs_typ =
    Schema.obj "DashboardLogs"
      ~fields:
        [ Schema.field "generatedAtIso"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) ->
              s.dls_generated_at_iso)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) ->
              s.dls_dashboard_surface)
        ; Schema.field "source"
            ~typ:(Schema.non_null dashboard_logs_source_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_source)
        ; Schema.field "retention"
            ~typ:(Schema.non_null dashboard_logs_retention_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_retention)
        ; Schema.field "query"
            ~typ:(Schema.non_null dashboard_logs_query_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_query)
        ; Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_returned)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_total)
        ; Schema.field "latestSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_latest_seq)
        ; Schema.field "oldestSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_oldest_seq)
        ; Schema.field "latestTsIso"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_latest_ts_iso)
        ; Schema.field "ring"
            ~typ:(Schema.non_null dashboard_logs_ring_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_ring)
        ; Schema.field "entries"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null dashboard_log_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : dashboard_logs_snapshot) -> s.dls_entries)
        ]
  in
  (* --- Keeper Sandbox Logs enums, objects & union --- *)
  let sandbox_logs_state_enum =
    Schema.enum "KeeperSandboxLogsState"
      ~values:
        [ Schema.enum_value "AVAILABLE" ~value:Sls_available
        ; Schema.enum_value "NO_INSTANCE" ~value:Sls_no_instance
        ; Schema.enum_value "NO_LOCAL_STREAM" ~value:Sls_no_local_stream
        ]
  in
  let sandbox_kata_alignment_enum =
    Schema.enum "KeeperSandboxKataAlignment"
      ~values:
        [ Schema.enum_value "SELECTORS_MATCH" ~value:Keeper_sandbox_control.Kata_selectors_match
        ; Schema.enum_value "SELECTORS_DIFFER"
            ~value:Keeper_sandbox_control.Kata_selectors_differ
        ; Schema.enum_value "SELECTORS_UNAVAILABLE"
            ~value:Keeper_sandbox_control.Kata_selectors_unavailable
        ]
  in
  let sandbox_log_instance_typ =
    Schema.obj "KeeperSandboxLogInstance"
      ~fields:
        [ Schema.field "instanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_sandbox_control.sandbox_log_instance) ->
              i.instance_id)
        ; Schema.field "instanceName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_sandbox_control.sandbox_log_instance) ->
              i.instance_name)
        ; Schema.field "running"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_sandbox_control.sandbox_log_instance) ->
              i.running)
        ; Schema.field "stdout"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_sandbox_control.sandbox_log_instance) ->
              i.stdout)
        ; Schema.field "stderr"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_sandbox_control.sandbox_log_instance) ->
              i.stderr)
        ; Schema.field "error"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_sandbox_control.sandbox_log_instance) ->
              i.error)
        ]
  in
  let sandbox_logs_snapshot_typ =
    Schema.obj "KeeperSandboxLogsSnapshot"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) -> s.keeper)
        ; Schema.field "backend"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) ->
              match s.found with
              | Streams { backend; _ } ->
                  Some (Keeper_sandbox_control.sandbox_log_backend_label backend)
              | Kept_elsewhere _ -> None)
        ; Schema.field "state"
            ~typ:(Schema.non_null sandbox_logs_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) ->
              match s.found with
              | Streams { instances = []; _ } -> Sls_no_instance
              | Streams { instances = _ :: _; _ } -> Sls_available
              | Kept_elsewhere _ -> Sls_no_local_stream)
        ; Schema.field "reason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) ->
              match s.found with
              | Streams _ -> None
              | Kept_elsewhere { reason; _ } -> Some reason)
        ; Schema.field "reasonCode"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) ->
              match s.found with
              | Streams _ -> None
              | Kept_elsewhere { reason_code; _ } -> reason_code)
        ; Schema.field "kataHostEnvironmentAlignment"
            ~typ:sandbox_kata_alignment_enum
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) ->
              match s.found with
              | Streams { kata_alignment; _ } -> kata_alignment
              | Kept_elsewhere _ -> None)
        ; Schema.field "tail"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) -> s.tail)
        ; Schema.field "instances"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null sandbox_log_instance_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_sandbox_control.sandbox_logs) ->
              match s.found with
              | Streams { instances; _ } -> instances
              | Kept_elsewhere _ -> [])
        ]
  in
  let sandbox_logs_not_found_typ =
    Schema.obj "KeeperSandboxLogsNotFound"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((keeper, _) : string * string) -> keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, message) : string * string) -> message)
        ]
  in
  let sandbox_logs_meta_read_failed_typ =
    Schema.obj "KeeperSandboxLogsMetaReadFailed"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((keeper, _) : string * string) -> keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, message) : string * string) -> message)
        ]
  in
  let sandbox_logs_backend_failed_typ =
    Schema.obj "KeeperSandboxLogsBackendFailed"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((keeper, _) : string * string) -> keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, message) : string * string) -> message)
        ]
  in
  let sandbox_logs_result_typ :
      (ctx, [ `KeeperSandboxLogsResult ]) Schema.abstract_typ =
    Schema.union "KeeperSandboxLogsResult"
  in
  let slr_as_snapshot =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_snapshot_typ
  in
  let slr_as_not_found =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_not_found_typ
  in
  let slr_as_meta_read_failed =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_meta_read_failed_typ
  in
  let slr_as_backend_failed =
    Schema.add_type sandbox_logs_result_typ sandbox_logs_backend_failed_typ
  in
  (* --- Shared Keeper Memory OS basis / origin / source types --- *)
  let memory_fact_origin_enum =
    Schema.enum "KeeperMemoryFactOrigin"
      ~values:
        [ Schema.enum_value "AUTHORED" ~value:Keeper_memory_os_types.Authored
        ; Schema.enum_value "INJECTED" ~value:Keeper_memory_os_types.Injected
        ]
  in
  let memory_source_kind_enum =
    Schema.enum "KeeperMemorySourceKind"
      ~values:
        [ Schema.enum_value "LIBRARIAN"
            ~value:Keeper_memory_os_current.Librarian
        ; Schema.enum_value "EXPLICIT_WRITE"
            ~value:Keeper_memory_os_current.Explicit_write
        ; Schema.enum_value "EXPLICIT_RETRACT"
            ~value:Keeper_memory_os_current.Explicit_retract
        ]
  in
  let memory_update_source_typ =
    Schema.obj "KeeperMemoryUpdateSource"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null memory_source_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_os_current.source) -> s.kind)
        ; Schema.field "traceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_os_current.source) -> s.trace_id)
        ]
  in
  let memory_board_ref_typ =
    Schema.obj "KeeperMemoryBoardRef"
      ~fields:
        [ Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Keeper_memory_os_types.board_ref) ->
              Board_types.Post_id.to_string b.post_id)
        ; Schema.field "commentId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (b : Keeper_memory_os_types.board_ref) ->
              Option.map Board_types.Comment_id.to_string b.comment_id)
        ]
  in
  let memory_derivation_typ =
    Schema.obj "KeeperMemoryDerivation"
      ~fields:
        [ Schema.field "ruleId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_os_types.derivation) ->
              d.rule_id)
        ; Schema.field "premiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_os_types.derivation) ->
              d.premise_ids)
        ]
  in
  let memory_personal_scope_typ =
    Schema.obj "KeeperMemoryPersonalScope"
      ~fields:
        [ Schema.field "connector"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord _) = s in
              "discord")
        ; Schema.field "accountKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord _) = s in
              "discord_user")
        ; Schema.field "accountVersion"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord _) = s in
              1)
        ; Schema.field "accountUserId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord { account; _ }) = s in
              Connector_account_ref.discord_user_id account)
        ; Schema.field "guildId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord { guild_id; _ }) = s in
              guild_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Connector_memory_scope.t) ->
              let (Connector_memory_scope.Discord { channel_id; _ }) = s in
              channel_id)
        ]
  in
  let basis_observed_typ =
    Schema.obj "KeeperMemoryBasisObserved"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ () -> "observed")
        ]
  in
  let basis_observed_board_typ =
    Schema.obj "KeeperMemoryBasisObservedBoard"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_os_types.board_ref) -> "observed")
        ; Schema.field "board"
            ~typ:(Schema.non_null memory_board_ref_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Keeper_memory_os_types.board_ref) -> b)
        ]
  in
  let basis_derived_typ =
    Schema.obj "KeeperMemoryBasisDerived"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_os_types.derivation list) ->
              "derived")
        ; Schema.field "derivations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_derivation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (ds : Keeper_memory_os_types.derivation list) -> ds)
        ]
  in
  let basis_personal_typ =
    Schema.obj "KeeperMemoryBasisPersonal"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_os_types.personal_observation) ->
              "personal")
        ; Schema.field "scope"
            ~typ:(Schema.non_null memory_personal_scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_os_types.personal_observation) ->
              p.scope)
        ; Schema.field "messageIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_os_types.personal_observation) ->
              p.message_ids)
        ]
  in
  let memory_fact_basis_typ :
      (ctx, [ `KeeperMemoryFactBasis ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryFactBasis"
  in
  let basis_as_observed =
    Schema.add_type memory_fact_basis_typ basis_observed_typ
  in
  let basis_as_observed_board =
    Schema.add_type memory_fact_basis_typ basis_observed_board_typ
  in
  let basis_as_derived =
    Schema.add_type memory_fact_basis_typ basis_derived_typ
  in
  let basis_as_personal =
    Schema.add_type memory_fact_basis_typ basis_personal_typ
  in
  let inject_basis = function
    | Keeper_memory_os_types.Observed Keeper_memory_os_types.Transcript ->
        basis_as_observed ()
    | Keeper_memory_os_types.Observed (Keeper_memory_os_types.Board board_ref) ->
        basis_as_observed_board board_ref
    | Keeper_memory_os_types.Observed (Keeper_memory_os_types.Personal obs) ->
        basis_as_personal obs
    | Keeper_memory_os_types.Derived derivations ->
        basis_as_derived derivations
  in
  (* --- Keeper Memory Facts types --- *)
  let search_history_status_enum =
    Schema.enum "KeeperMemorySearchHistoryStatus"
      ~values:
        [ Schema.enum_value "AVAILABLE" ~value:Keeper_memory_search_history.Status_available
        ; Schema.enum_value "PARTIAL" ~value:Keeper_memory_search_history.Status_partial
        ; Schema.enum_value "ABSENT" ~value:Keeper_memory_search_history.Status_absent
        ; Schema.enum_value "UNAVAILABLE" ~value:Keeper_memory_search_history.Status_unavailable
        ]
  in
  let source_invalidation_reason_enum =
    Schema.enum "KeeperMemorySourceInvalidationReason"
      ~values:
        [ Schema.enum_value "SOURCE_CHANGED"
            ~value:Keeper_memory_source_current.Source_changed
        ; Schema.enum_value "SOURCE_UNAVAILABLE"
            ~value:Keeper_memory_source_current.Source_unavailable
        ]
  in
  let memory_search_turn_typ =
    Schema.obj "KeeperMemorySearchTurn"
      ~fields:
        [ Schema.field "turnRef"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_search_history.occurrence) ->
              Ids.Turn_ref.to_string t.turn_ref)
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_search_history.occurrence) -> t.recorded_at)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_search_history.occurrence) -> t.count)
        ]
  in
  let memory_fact_events_typ =
    Schema.obj "KeeperMemoryFactEvents"
      ~fields:
        [ Schema.field "searchTurns"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_search_turn_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) -> f.search_turns)
        ; Schema.field "retrievedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.events.retrieved_count)
        ; Schema.field "retrievedDistinctDays"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.events.retrieved_distinct_days)
        ; Schema.field "lastRetrievedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.events.last_retrieved_at)
        ; Schema.field "retractedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.events.retracted_count)
        ; Schema.field "revisedFrom"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.events.revised_from)
        ]
  in
  let memory_ordinary_fact_typ =
    Schema.obj "KeeperMemoryOrdinaryFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) -> f.memory_id)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) -> f.fact.claim)
        ; Schema.field "category"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              Keeper_memory_os_types.category_to_string f.fact.category)
        ; Schema.field "origin"
            ~typ:(Schema.non_null memory_fact_origin_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.fact.origin.kind)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.fact.first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              f.fact.last_seen)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) ->
              inject_basis f.fact.basis)
        ; Schema.field "mergedFrom"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) -> f.merged_from)
        ; Schema.field "events"
            ~typ:(Schema.non_null memory_fact_events_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_facts.ordinary_fact) -> f)
        ]
  in
  let memory_support_invalidation_typ =
    Schema.obj "KeeperMemorySupportInvalidation"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              Keeper_memory_os_types.memory_id inv.fact)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.fact.claim)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inject_basis inv.fact.basis)
        ; Schema.field "missingPremiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.missing_premise_ids)
        ]
  in
  let ordinary_absent_typ =
    Schema.obj "KeeperMemoryOrdinaryAbsent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> false)
        ]
  in
  let ordinary_read_error_typ =
    Schema.obj "KeeperMemoryOrdinaryReadError"
      ~fields:
        [ Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let ordinary_present_typ =
    Schema.obj "KeeperMemoryOrdinaryPresent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_facts.ordinary) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_facts.ordinary) -> p.revision)
        ; Schema.field "snapshotSha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_facts.ordinary) ->
              p.snapshot_sha256)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_facts.ordinary) ->
              p.updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_ordinary_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_facts.ordinary) -> p.facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_support_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_facts.ordinary) ->
              p.support_invalidations)
        ]
  in
  let ordinary_branch_typ :
      (ctx, [ `KeeperMemoryOrdinaryBranch ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryOrdinaryBranch"
  in
  let mob_as_absent = Schema.add_type ordinary_branch_typ ordinary_absent_typ in
  let mob_as_present =
    Schema.add_type ordinary_branch_typ ordinary_present_typ
  in
  let mob_as_read_error =
    Schema.add_type ordinary_branch_typ ordinary_read_error_typ
  in
  let source_fact_typ =
    Schema.obj "KeeperMemorySourceFact"
      ~fields:
        [ Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) -> f.claim)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) ->
              f.first_seen)
        ; Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) ->
              f.source.path)
        ; Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_source_current.fact) ->
              Keeper_memory_file.digest_to_wire f.source.sha256)
        ]
  in
  let source_invalidation_typ =
    Schema.obj "KeeperMemorySourceInvalidation"
      ~fields:
        [ Schema.field "sourcePath"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_memory_source_current.invalidation) ->
              i.source_path)
        ; Schema.field "invalidatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_memory_source_current.invalidation) ->
              i.invalidated_at)
        ; Schema.field "reason"
            ~typ:(Schema.non_null source_invalidation_reason_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (i : Keeper_memory_source_current.invalidation) ->
              i.reason)
        ]
  in
  let source_bound_absent_typ =
    Schema.obj "KeeperMemorySourceBoundAbsent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> false)
        ]
  in
  let source_bound_read_error_typ =
    Schema.obj "KeeperMemorySourceBoundReadError"
      ~fields:
        [ Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let source_bound_present_typ =
    Schema.obj "KeeperMemorySourceBoundPresent"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_source_current.t) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) -> s.revision)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) -> s.updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null source_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) -> s.facts)
        ; Schema.field "invalidations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null source_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_source_current.t) ->
              s.invalidations)
        ]
  in
  let source_bound_branch_typ :
      (ctx, [ `KeeperMemorySourceBoundBranch ]) Schema.abstract_typ =
    Schema.union "KeeperMemorySourceBoundBranch"
  in
  let msb_as_absent =
    Schema.add_type source_bound_branch_typ source_bound_absent_typ
  in
  let msb_as_present =
    Schema.add_type source_bound_branch_typ source_bound_present_typ
  in
  let msb_as_read_error =
    Schema.add_type source_bound_branch_typ source_bound_read_error_typ
  in
  let search_history_typ =
    Schema.obj "KeeperMemorySearchHistory"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_search_history.coverage) -> Keeper_memory_search_history.source)
        ; Schema.field "scope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_search_history.coverage) -> Keeper_memory_search_history.scope)
        ; Schema.field "status"
            ~typ:(Schema.non_null search_history_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_search_history.coverage) -> c.status)
        ; Schema.field "unreadableRows"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_search_history.coverage) ->
              c.unreadable_rows)
        ; Schema.field "unlinkedSearches"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_search_history.coverage) ->
              c.unlinked_searches)
        ]
  in
  let memory_facts_typ =
    Schema.obj "KeeperMemoryFacts"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_facts.t) -> v.keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_facts.t) ->
              Keeper_memory_facts.dashboard_surface)
        ; Schema.field "ordinary"
            ~typ:(Schema.non_null ordinary_branch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_facts.t) ->
              match v.ordinary with
              | Ok None -> mob_as_absent ()
              | Ok (Some p) -> mob_as_present p
              | Error msg -> mob_as_read_error msg)
        ; Schema.field "sourceBound"
            ~typ:(Schema.non_null source_bound_branch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_facts.t) ->
              match v.source_bound with
              | Ok None -> msb_as_absent ()
              | Ok (Some p) -> msb_as_present p
              | Error msg -> msb_as_read_error msg)
        ; Schema.field "searchHistory"
            ~typ:(Schema.non_null search_history_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_facts.t) -> v.search_history)
        ; Schema.field "eventsUnreadableLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_facts.t) ->
              v.events_unreadable_lines)
        ; Schema.field "eventsReadError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_facts.t) -> v.events_read_error)
        ]
  in
  (* --- Keeper Memory Journal & Activity types --- *)
  let memory_activity_kind_enum =
    Schema.enum "KeeperMemoryActivityKind"
      ~values:
        [ Schema.enum_value "CREATED" ~value:Keeper_memory_activity.Created
        ; Schema.enum_value "REOBSERVED"
            ~value:Keeper_memory_activity.Reobserved
        ; Schema.enum_value "REVISED" ~value:Keeper_memory_activity.Revised
        ; Schema.enum_value "ABSORBED" ~value:Keeper_memory_activity.Absorbed
        ; Schema.enum_value "RETRACTED" ~value:Keeper_memory_activity.Retracted
        ; Schema.enum_value "REMOVED" ~value:Keeper_memory_activity.Removed
        ; Schema.enum_value "INVALIDATED"
            ~value:Keeper_memory_activity.Invalidated
        ; Schema.enum_value "RELATION_UNAVAILABLE"
            ~value:Keeper_memory_activity.Relation_unavailable
        ]
  in
  let memory_snapshot_fact_typ =
    Schema.obj "KeeperMemorySnapshotFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              Keeper_memory_os_types.memory_id f)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.claim)
        ; Schema.field "category"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              Keeper_memory_os_types.category_to_string f.category)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.last_seen)
        ; Schema.field "originKind"
            ~typ:(Schema.non_null memory_fact_origin_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) -> f.origin.kind)
        ; Schema.field "originTraceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              f.origin.trace_id)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_os_types.fact) ->
              inject_basis f.basis)
        ]
  in
  let journal_invalidation_typ =
    Schema.obj "KeeperMemoryJournalInvalidation"
      ~fields:
        [ Schema.field "fact"
            ~typ:(Schema.non_null memory_snapshot_fact_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.fact)
        ; Schema.field "missingPremiseIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (inv : Keeper_memory_os_current.support_invalidation) ->
              inv.missing_premise_ids)
        ]
  in
  let journal_change_typ =
    Schema.obj "KeeperMemoryJournalChange"
      ~fields:
        [ Schema.field "added"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_snapshot_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) -> c.added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_snapshot_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) -> c.removed)
        ; Schema.field "retained"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) -> c.retained)
        ; Schema.field "invalidated"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_os_current.change) ->
              c.invalidated)
        ]
  in
  let journal_dropped_fact_typ =
    Schema.obj "KeeperMemoryDroppedFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_journal.dropped_fact) -> d.memory_id)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_journal.dropped_fact) -> d.reason)
        ]
  in
  let journal_committed_entry_typ =
    Schema.obj "KeeperMemoryJournalCommittedEntry"
      ~fields:
        [ Schema.field "structuralId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((structural_id, _) : string * Keeper_memory_journal.commit) ->
              structural_id)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string * Keeper_memory_journal.commit) -> true)
        ; Schema.field "outcome"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string * Keeper_memory_journal.commit) -> "committed")
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, e) : string * Keeper_memory_journal.commit) -> e.recorded_at)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, e) : string * Keeper_memory_journal.commit) -> e.revision)
        ; Schema.field "source"
            ~typ:(Schema.non_null memory_update_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, e) : string * Keeper_memory_journal.commit) -> e.source)
        ; Schema.field "change"
            ~typ:(Schema.non_null journal_change_typ)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, e) : string * Keeper_memory_journal.commit) -> e.change)
        ; Schema.field "dropped"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_dropped_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ ((_, e) : string * Keeper_memory_journal.commit) -> e.dropped)
        ]
  in
  let journal_undecodable_entry_typ =
    Schema.obj "KeeperMemoryJournalUndecodableEntry"
      ~fields:
        [ Schema.field "structuralId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((structural_id, _) : string * string) ->
              structural_id)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string * string) -> false)
        ; Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, error) : string * string) -> error)
        ]
  in
  let journal_entry_typ :
      (ctx, [ `KeeperMemoryJournalEntry ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryJournalEntry"
  in
  let je_as_committed =
    Schema.add_type journal_entry_typ journal_committed_entry_typ
  in
  let je_as_undecodable =
    Schema.add_type journal_entry_typ journal_undecodable_entry_typ
  in
  let memory_activity_fact_typ =
    Schema.obj "KeeperMemoryActivityFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_activity.fact) -> f.memory_id)
        ; Schema.field "claim"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_memory_activity.fact) -> f.claim)
        ]
  in
  let memory_activity_event_typ =
    Schema.obj "KeeperMemoryActivityEvent"
      ~fields:
        [ Schema.field "identity"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.identity)
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.recorded_at)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.revision)
        ; Schema.field "kind"
            ~typ:(Schema.non_null memory_activity_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.kind)
        ; Schema.field "before"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_activity_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.before)
        ; Schema.field "after"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_activity_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.after)
        ; Schema.field "reason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : Keeper_memory_activity.event) -> e.reason)
        ]
  in
  let memory_activity_typ =
    Schema.obj "KeeperMemoryActivity"
      ~fields:
        [ Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.limit)
        ; Schema.field "journalLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.journal_lines)
        ; Schema.field "events"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_activity_event_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.events)
        ; Schema.field "notes"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_activity.t) -> a.notes)
        ]
  in
  let journal_snapshot_typ =
    Schema.obj "KeeperMemoryJournalSnapshot"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_journal.t) -> s.keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_journal.t) ->
              Keeper_memory_journal.dashboard_surface)
        ; Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_journal.t) -> List.length s.entries)
        ; Schema.field "undecodableLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_journal.t) ->
              s.undecodable_lines)
        ; Schema.field "entries"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_journal.t) ->
              List.map
                (fun ({ structural_id; row } : Keeper_memory_journal.entry) ->
                  match row with
                  | Ok commit -> je_as_committed (structural_id, commit)
                  | Error error -> je_as_undecodable (structural_id, error))
                s.entries)
        ; Schema.field "activity"
            ~typ:memory_activity_typ
            ~args:Arg.[]
            ~resolve:(fun _ (s : Keeper_memory_journal.t) -> s.activity)
        ]
  in
  let journal_read_error_typ =
    Schema.obj "KeeperMemoryJournalReadError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((keeper, _) : string * string) -> keeper)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, error) : string * string) -> error)
        ]
  in
  let journal_result_typ :
      (ctx, [ `KeeperMemoryJournalResult ]) Schema.abstract_typ =
    Schema.union "KeeperMemoryJournalResult"
  in
  let jr_as_snapshot =
    Schema.add_type journal_result_typ journal_snapshot_typ
  in
  let jr_as_read_error =
    Schema.add_type journal_result_typ journal_read_error_typ
  in
  (* --- Keeper Memory OS Internals types --- *)
  let compaction_stats_typ =
    Schema.obj "KeeperMemoryCompactionStats"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) -> c.present)
        ; Schema.field "epochCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) -> c.epoch_count)
        ; Schema.field "archivedTurnsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) ->
              c.archived_turns_count)
        ; Schema.field "anchorBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) -> c.anchor_bytes)
        ; Schema.field "latestEpochId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) -> c.latest_epoch_id)
        ; Schema.field "coversThroughTurn"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) ->
              c.covers_through_turn)
        ; Schema.field "archivedEpochsThrough"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) ->
              c.archived_epochs_through)
        ; Schema.field "observationsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) ->
              c.observations_count)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.compaction) -> c.read_error)
        ]
  in
  let canonical_turns_stats_typ =
    Schema.obj "KeeperMemoryCanonicalTurnsStats"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) -> c.present)
        ; Schema.field "turnCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) -> c.turn_count)
        ; Schema.field "latestTurnId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.latest_turn_id)
        ; Schema.field "latestRuntimeKind"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.latest_runtime_kind)
        ; Schema.field "latestRuntimeId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.latest_runtime_id)
        ; Schema.field "latestCreatedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.latest_created_at)
        ; Schema.field "compactionWatermarkSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.compaction_watermark_seq)
        ; Schema.field "compactionWatermarkEpoch"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.compaction_watermark_epoch)
        ; Schema.field "historyResetsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.history_resets_count)
        ; Schema.field "latestResetAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) ->
              c.latest_reset_at)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_memory_internals.canonical_turns) -> c.read_error)
        ]
  in
  let memory_digest_meta_typ =
    Schema.obj "KeeperMemoryDigestMeta"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) -> d.present)
        ; Schema.field "revision"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) -> d.revision)
        ; Schema.field "digestSha256"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) ->
              d.digest_sha256)
        ; Schema.field "bytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) -> d.bytes)
        ; Schema.field "factCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) ->
              d.fact_count)
        ; Schema.field "derivedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Keeper_memory_digest.cached_meta) ->
              d.derived_count)
        ]
  in
  let librarian_molt_typ =
    let row_field read = fun _ writer ->
      Option.map read (Keeper_memory_writer_health.keeper_writer_row writer)
    in
    let row_list read = fun _ writer ->
      Keeper_memory_writer_health.keeper_writer_row writer
      |> Option.fold ~none:[] ~some:read
    in
    Schema.obj "KeeperMemoryLibrarianMolt"
      ~fields:
        [ Schema.field "writerKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ writer ->
              Keeper_memory_writer_health.keeper_writer_kind writer)
        ; Schema.field "writerState"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:
              (row_field (fun (row : Keeper_memory_writer_health.row) ->
                   Keeper_memory_writer_health.state_token_of row.state))
        ; Schema.field "pendingMoltJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ writer ->
              Option.bind (Keeper_memory_writer_health.keeper_writer_row writer)
                (fun (row : Keeper_memory_writer_health.row) -> row.pending_molt)
              |> Option.map (fun trigger ->
                     Librarian_lifecycle.molt_trigger_to_json trigger
                     |> Yojson.Safe.to_string))
        ; Schema.field "pendingMoltCategories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:
              (row_list (fun (row : Keeper_memory_writer_health.row) ->
                   List.map Keeper_memory_os_types.category_to_string
                     row.pending_molt_categories))
        ; Schema.field "availableActs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:
              (row_list (fun (row : Keeper_memory_writer_health.row) ->
                   List.map Keeper_memory_writer_health.act_token
                     row.available_acts))
        ]
  in
  let memory_os_internals_typ =
    Schema.obj "KeeperMemoryOsInternals"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_internals.t) -> v.keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_memory_internals.t) ->
              Keeper_memory_internals.dashboard_surface)
        ; Schema.field "compaction"
            ~typ:(Schema.non_null compaction_stats_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_internals.t) -> v.compaction)
        ; Schema.field "canonicalTurns"
            ~typ:(Schema.non_null canonical_turns_stats_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_internals.t) ->
              v.canonical_turns)
        ; Schema.field "memoryDigest"
            ~typ:(Schema.non_null memory_digest_meta_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_internals.t) ->
              v.memory_digest)
        ; Schema.field "librarianMolt"
            ~typ:(Schema.non_null librarian_molt_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Keeper_memory_internals.t) ->
              v.writer)
        ]
  in
  (* --- Keeper Personal Memory types --- *)
  let personal_memory_account_typ =
    Schema.obj "KeeperPersonalMemoryAccount"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Connector_account_ref.t) -> Connector_account_ref.kind a)
        ; Schema.field "version"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Connector_account_ref.t) -> Connector_account_ref.version a)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Connector_account_ref.t) -> Connector_account_ref.discord_user_id a)
        ]
  in
  let personal_memory_conversation_typ =
    Schema.obj "KeeperPersonalMemoryConversation"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (scope : Connector_memory_scope.t) ->
              Connector_memory_scope.destination_kind scope)
        ; Schema.field "guildId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (Discord { guild_id; _ } : Connector_memory_scope.t) ->
              guild_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (Discord { channel_id; _ } : Connector_memory_scope.t) ->
              channel_id)
        ]
  in
  let personal_memory_fact_typ =
    Schema.obj "KeeperPersonalMemoryFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              Keeper_memory_os_types.memory_id f.fact)
        ; Schema.field "account"
            ~typ:(Schema.non_null personal_memory_account_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              let (Connector_memory_scope.Discord { account; _ }) =
                f.observation.scope
              in
              account)
        ; Schema.field "accountName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              f.account_name)
        ; Schema.field "conversation"
            ~typ:(Schema.non_null personal_memory_conversation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              f.observation.scope)
        ; Schema.field "serverName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              f.server_name)
        ; Schema.field "channelName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              f.channel_name)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) -> f.fact.claim)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) -> f.fact.first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) -> f.fact.last_seen)
        ; Schema.field "evidenceMessageIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : Keeper_personal_memory.fact) ->
              f.observation.message_ids)
        ]
  in
  let personal_memory_absent_typ =
    Schema.obj "KeeperPersonalMemoryAbsent"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (k : string) -> k)
        ; Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string) -> false)
        ]
  in
  let personal_memory_present_typ =
    Schema.obj "KeeperPersonalMemoryPresent"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((keeper, _) : string * Keeper_personal_memory.inventory) ->
              keeper)
        ; Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string * Keeper_personal_memory.inventory) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, inventory) : string * Keeper_personal_memory.inventory) ->
              inventory.revision)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null personal_memory_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ ((_, inventory) : string * Keeper_personal_memory.inventory) ->
              inventory.facts)
        ]
  in
  let personal_memory_read_error_typ =
    Schema.obj "KeeperPersonalMemoryReadError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((keeper, _) : string * string) ->
              keeper)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, error) : string * string) -> error)
        ]
  in
  let personal_memory_result_typ :
      (ctx, [ `KeeperPersonalMemoryResult ]) Schema.abstract_typ =
    Schema.union "KeeperPersonalMemoryResult"
  in
  let pmr_as_absent =
    Schema.add_type personal_memory_result_typ personal_memory_absent_typ
  in
  let pmr_as_present =
    Schema.add_type personal_memory_result_typ personal_memory_present_typ
  in
  let pmr_as_read_error =
    Schema.add_type personal_memory_result_typ personal_memory_read_error_typ
  in
  (* --- Keeper Memory Health types --- *)
  let alert_severity_enum =
    Schema.enum "KeeperMemoryHealthAlertSeverity"
      ~values:
        [ Schema.enum_value "WARN"
            ~value:Keeper_memory_health_totals.Alert_warn
        ; Schema.enum_value "ERROR"
            ~value:Keeper_memory_health_totals.Alert_error
        ]
  in
  let facts_at_hour_typ =
    Schema.obj "KeeperMemoryFactsAtHour"
      ~fields:
        [ Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_journal_outcome.facts_at_hour) ->
              p.recorded_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Keeper_memory_journal_outcome.facts_at_hour) ->
              p.facts)
        ]
  in
  let vision_error_reason_typ =
    Schema.obj "KeeperMemoryVisionErrorReason"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((reason, _) : string * int) -> reason)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, count) : string * int) -> count)
        ]
  in
  let memory_health_alert_typ =
    Schema.obj "KeeperMemoryHealthAlert"
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_health_snapshot.alert) -> a.code)
        ; Schema.field "severity"
            ~typ:(Schema.non_null alert_severity_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_health_snapshot.alert) -> a.severity)
        ; Schema.field "target"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_health_snapshot.alert) -> a.target)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_health_snapshot.alert) -> a.label)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Keeper_memory_health_snapshot.alert) -> a.message)
        ]
  in
  let memory_health_row_typ =
    Schema.obj "KeeperMemoryHealthRow"
      ~fields:
        [ Schema.field "keeperId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.keeper_id)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.revision)
        ; Schema.field "updatedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.facts)
        ; Schema.field "observedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.observed_facts)
        ; Schema.field "derivedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.derived_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.support_invalidations)
        ; Schema.field "snapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.snapshot_bytes)
        ; Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.removed)
        ; Schema.field "snapshotPresent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.snapshot_present)
        ; Schema.field "ageBins"
            ~typ:(Schema.list (Schema.non_null Schema.int))
            ~args:Arg.[]
            ~resolve:(fun _ (now, (r : Keeper_memory_health.row)) ->
              Keeper_memory_health_snapshot.age_bins ~now r.health
              |> Option.map (fun counts ->
                     List.map (Keeper_memory_age_bins.count counts)
                       Keeper_memory_age_bins.bins))
        ; Schema.field "factsByHour"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null facts_at_hour_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (now, (r : Keeper_memory_health.row)) ->
              Keeper_memory_journal_outcome.within ~now r.health.facts_by_hour)
        ; Schema.field "writerKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              Keeper_memory_writer_health.keeper_writer_kind r.writer)
        ; Schema.field "writerJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              Keeper_memory_writer_health.keeper_writer_to_json r.writer
              |> Yojson.Safe.to_string)
        ; Schema.field "librarianFailures"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.librarian_failures)
        ; Schema.field "visionIngestErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.vision_ingest_errors)
        ; Schema.field "visionIngestErrorReasons"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null vision_error_reason_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.vision_ingest_error_reasons)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.read_error)
        ; Schema.field "sourceRevision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.source_revision)
        ; Schema.field "sourceFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) -> r.health.source_facts)
        ; Schema.field "sourceInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.source_invalidations)
        ; Schema.field "sourceSnapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.source_snapshot_bytes)
        ; Schema.field "sourceSnapshotPresent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.source_snapshot_present)
        ; Schema.field "sourceReadError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              r.health.source_read_error)
        ; Schema.field "alerts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_health_alert_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (_, (r : Keeper_memory_health.row)) ->
              Keeper_memory_health_snapshot.alerts r.health)
        ]
  in
  let memory_health_totals_typ =
    Schema.obj "KeeperMemoryHealthTotals"
      ~fields:
        [ Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) -> t.facts)
        ; Schema.field "observedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.observed_facts)
        ; Schema.field "derivedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.derived_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.support_invalidations)
        ; Schema.field "snapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.snapshot_bytes)
        ; Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) -> t.added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) -> t.removed)
        ; Schema.field "sourceFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_facts)
        ; Schema.field "sourceInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_invalidations)
        ; Schema.field "sourceSnapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_snapshot_bytes)
        ; Schema.field "librarianFailures"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.librarian_failures)
        ; Schema.field "visionIngestErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.vision_ingest_errors)
        ; Schema.field "readErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.read_errors)
        ; Schema.field "sourceReadErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_read_errors)
        ]
  in
  let memory_health_alert_summary_typ =
    Schema.obj "KeeperMemoryHealthAlertSummary"
      ~fields:
        [ Schema.field "totalAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.total_alerts)
        ; Schema.field "warnAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.warn_alerts)
        ; Schema.field "errorAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.error_alerts)
        ; Schema.field "keepersWithAlerts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.keepers_with_alerts)
        ; Schema.field "snapshotReadErrorKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.snapshot_read_error_keepers)
        ; Schema.field "sourceSnapshotReadErrorKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.source_snapshot_read_error_keepers)
        ; Schema.field "librarianStarvingKeepers"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Keeper_memory_health_totals.t) ->
              t.librarian_starving_keepers)
        ]
  in
  let memory_health_typ =
    Schema.obj "KeeperMemoryHealth"
      ~fields:
        [ Schema.field "schema"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : memory_health_answer) ->
              Keeper_memory_health_snapshot.schema)
        ; Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_answer) -> v.reading.generated_at)
        ; Schema.field "keepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_health_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_answer) ->
              List.map
                (fun row -> (v.reading.generated_at, row))
                v.reading.rows)
        ; Schema.field "keeper"
            ~typ:memory_health_row_typ
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_answer) ->
              Option.map (fun row -> (v.reading.generated_at, row)) v.asked)
        ; Schema.field "totals"
            ~typ:(Schema.non_null memory_health_totals_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_answer) -> v.totals)
        ; Schema.field "alertSummary"
            ~typ:(Schema.non_null memory_health_alert_summary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_answer) -> v.totals)
        ]
  in
  (* --- 7 Query fields --- *)
  [ Schema.io_field "dashboardLogs"
      ~typ:(Schema.non_null dashboard_logs_typ)
      ~args:
        Arg.
          [ Arg.arg "limit" ~typ:Arg.int
          ; Arg.arg "level" ~typ:Arg.string
          ; Arg.arg "module" ~typ:Arg.string
          ; Arg.arg "sinceSeq" ~typ:Arg.int
          ; Arg.arg "beforeSeq" ~typ:Arg.int
          ; Arg.arg "category" ~typ:(Arg.list (Arg.non_null Arg.string))
          ; Arg.arg "excludeCategory" ~typ:(Arg.list (Arg.non_null Arg.string))
          ; Arg.arg "installation" ~typ:Arg.string
          ]
      ~resolve:(fun info () limit level module_filter since_seq before_seq
                    category exclude_category installation ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"dashboardLogs" in
        read_dashboard_logs ~config:auth.config ~limit ~level ~module_filter
          ~since_seq ~before_seq ~category ~exclude_category ~installation)
  ; Schema.io_field "keeperSandboxLogs"
      ~typ:(Schema.non_null sandbox_logs_result_typ)
      ~args:
        Arg.
          [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "tail" ~typ:Arg.int
          ]
      ~resolve:(fun info () keeper tail ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperSandboxLogs"
        in
        let* keeper, logs = read_keeper_sandbox_logs ~auth ~keeper ~tail in
        match logs with
        | Ok logs -> Ok (slr_as_snapshot logs)
        | Error Sandbox_logs_keeper_not_found ->
            Ok (slr_as_not_found (keeper, "unknown keeper: " ^ keeper))
        | Error (Sandbox_logs_meta_read_failed detail) ->
            Ok (slr_as_meta_read_failed (keeper, detail))
        | Error (Sandbox_logs_backend_failed detail) ->
            Ok (slr_as_backend_failed (keeper, detail)))
  ; Schema.io_field "keeperMemoryFacts"
      ~typ:(Schema.non_null memory_facts_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryFacts"
        in
        let* () = require_readable_keeper auth keeper in
        Ok (Keeper_memory_facts.read ~config:auth.config ~keeper))
  ; Schema.io_field "keeperMemoryJournal"
      ~typ:(Schema.non_null journal_result_typ)
      ~args:
        Arg.
          [ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "limit" ~typ:Arg.int
          ; Arg.arg "includeActivity" ~typ:Arg.bool
          ]
      ~resolve:(fun info () keeper limit include_activity ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryJournal"
        in
        let* () = require_readable_keeper auth keeper in
        match
          Keeper_memory_journal.read ~config:auth.config ~keeper
            ~limit:
              (Option.value ~default:Keeper_memory_journal.default_limit limit)
            ~with_activity:(Option.value ~default:false include_activity)
        with
        | Ok journal -> Ok (jr_as_snapshot journal)
        | Error error -> Ok (jr_as_read_error (keeper, error)))
  ; Schema.io_field "keeperMemoryOsInternals"
      ~typ:(Schema.non_null memory_os_internals_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryOsInternals"
        in
        let* () = require_readable_keeper auth keeper in
        Ok (Keeper_memory_internals.read ~config:auth.config ~keeper))
  ; Schema.io_field "keeperPersonalMemory"
      ~typ:(Schema.non_null personal_memory_result_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperPersonalMemory"
        in
        let* () = require_readable_keeper auth keeper in
        let actor =
          Auth_gate.actor_of_principal auth.caller.Auth_gate.principal
        in
        match Keeper_personal_memory.read ~config:auth.config ~keeper ~actor with
        | Ok None -> Ok (pmr_as_absent keeper)
        | Ok (Some inventory) -> Ok (pmr_as_present (keeper, inventory))
        | Error error -> Ok (pmr_as_read_error (keeper, error)))
  ; Schema.io_field "keeperMemoryHealth"
      ~typ:(Schema.non_null memory_health_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:Arg.string ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryHealth"
        in
        read_keeper_memory_health ~auth ~keeper)
  ]

module For_testing = struct
  let with_sandbox_logs_reader reader f =
    let prev = Atomic.exchange sandbox_logs_reader_ref reader in
    Fun.protect
      ~finally:(fun () -> Atomic.set sandbox_logs_reader_ref prev)
      f
end
