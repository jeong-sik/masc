module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module By_id = Set_util.StringMap

let ( let* ) = Result.bind

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

type server_memory_health_reader =
  { read_fleet : base_path:string -> Yojson.Safe.t
  ; read_row : base_path:string -> keeper:string -> Yojson.Safe.t
  }

let server_memory_health_reader_ref : server_memory_health_reader option Atomic.t
    =
  Atomic.make None

let install_server_memory_health_reader reader =
  Atomic.set server_memory_health_reader_ref reader

type sandbox_logs_reader =
  config:Workspace.config ->
  keeper_name:string ->
  timeout_sec:float ->
  tail:int ->
  (Yojson.Safe.t, Keeper_sandbox_control.sandbox_logs_error) result

let sandbox_logs_reader_ref : sandbox_logs_reader option Atomic.t =
  Atomic.make None

(* ------------------------------------------------------------------------- *)
(* Shared JSON decoding helpers (strict, zero wildcard catch-alls)           *)
(* ------------------------------------------------------------------------- *)

let assoc_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let req_string key json =
  match assoc_member key json with
  | Some (`String s) -> Ok s
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected string field %S" key)

let opt_string key json =
  match assoc_member key json with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
      Error (Printf.sprintf "expected nullable string field %S" key)

let req_int key json =
  match assoc_member key json with
  | Some (`Int n) -> Ok n
  | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected int field %S" key)

let req_float key json =
  match assoc_member key json with
  | Some (`Float f) -> Ok f
  | Some (`Int n) -> Ok (float_of_int n)
  | Some (`Null | `Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _) | None ->
      Error (Printf.sprintf "expected float field %S" key)

let opt_float key json =
  match assoc_member key json with
  | None | Some `Null -> Ok None
  | Some (`Float f) -> Ok (Some f)
  | Some (`Int n) -> Ok (Some (float_of_int n))
  | Some (`Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _) ->
      Error (Printf.sprintf "expected nullable float field %S" key)

let req_bool key json =
  match assoc_member key json with
  | Some (`Bool b) -> Ok b
  | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected bool field %S" key)

let opt_bool key json =
  match assoc_member key json with
  | None | Some `Null -> Ok None
  | Some (`Bool b) -> Ok (Some b)
  | Some (`Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) ->
      Error (Printf.sprintf "expected nullable bool field %S" key)

let req_list key json =
  match assoc_member key json with
  | Some (`List xs) -> Ok xs
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected list field %S" key)

let map_result f xs =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | x :: rest ->
        let* y = f x in
        go (y :: acc) rest
  in
  go [] xs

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

(* ========================================================================= *)
(* 2. Query.keeperSandboxLogs (/api/v1/gate/keeper-sandbox-logs)             *)
(* ========================================================================= *)

type sandbox_logs_state =
  | Sls_available
  | Sls_no_instance
  | Sls_no_local_stream

type sandbox_kata_alignment =
  | Ska_selectors_match
  | Ska_selectors_differ
  | Ska_selectors_unavailable

type sandbox_log_instance =
  { sli_instance_id : string
  ; sli_instance_name : string
  ; sli_running : bool option
  ; sli_stdout : string
  ; sli_stderr : string
  ; sli_error : string option
  }

type sandbox_logs_snapshot =
  { sl_keeper : string
  ; sl_backend : string option
  ; sl_state : sandbox_logs_state
  ; sl_reason : string option
  ; sl_reason_code : string option
  ; sl_kata_alignment : sandbox_kata_alignment option
  ; sl_tail : int
  ; sl_instances : sandbox_log_instance list
  }

type sandbox_logs_failure =
  { slf_keeper : string
  ; slf_message : string
  }

type sandbox_logs_result =
  | Slr_snapshot of sandbox_logs_snapshot
  | Slr_not_found of sandbox_logs_failure
  | Slr_meta_read_failed of sandbox_logs_failure
  | Slr_backend_failed of sandbox_logs_failure

let decode_sandbox_logs_state = function
  | "available" -> Ok Sls_available
  | "no_instance" -> Ok Sls_no_instance
  | "no_local_stream" -> Ok Sls_no_local_stream
  | other -> Error (Printf.sprintf "unknown sandbox logs state %S" other)

let decode_sandbox_kata_alignment = function
  | None -> Ok None
  | Some "selectors_match" -> Ok (Some Ska_selectors_match)
  | Some "selectors_differ" -> Ok (Some Ska_selectors_differ)
  | Some "selectors_unavailable" -> Ok (Some Ska_selectors_unavailable)
  | Some other ->
      Error (Printf.sprintf "unknown kata_host_environment_alignment %S" other)

let decode_sandbox_log_instance json =
  let* sli_instance_id = req_string "instance_id" json in
  let* sli_instance_name = req_string "instance_name" json in
  let* sli_running = opt_bool "running" json in
  let* sli_stdout = req_string "stdout" json in
  let* sli_stderr = req_string "stderr" json in
  let* sli_error = opt_string "error" json in
  Ok
    { sli_instance_id
    ; sli_instance_name
    ; sli_running
    ; sli_stdout
    ; sli_stderr
    ; sli_error
    }

let decode_sandbox_logs_snapshot json =
  let* sl_keeper = req_string "keeper" json in
  let* sl_backend = opt_string "backend" json in
  let* raw_state = req_string "state" json in
  let* sl_state = decode_sandbox_logs_state raw_state in
  let* sl_reason = opt_string "reason" json in
  let* sl_reason_code = opt_string "reason_code" json in
  let* raw_alignment = opt_string "kata_host_environment_alignment" json in
  let* sl_kata_alignment = decode_sandbox_kata_alignment raw_alignment in
  let* sl_tail = req_int "tail" json in
  let* raw_instances = req_list "instances" json in
  let* sl_instances = map_result decode_sandbox_log_instance raw_instances in
  Ok
    { sl_keeper
    ; sl_backend
    ; sl_state
    ; sl_reason
    ; sl_reason_code
    ; sl_kata_alignment
    ; sl_tail
    ; sl_instances
    }

(* Runs directly on the caller's Eio fiber (main domain), never inside
   [Domain_pool_ref.submit_io_or_inline], because
   [Keeper_sandbox_control.logs_json] invokes [Process_eio.run_argv_with_status_split]
   which uses the main domain's [Eio.Switch], process manager, and clock. *)
let read_keeper_sandbox_logs ~(auth : authorized) ~keeper ~tail :
    (sandbox_logs_result, Gql_field_error.t) result =
  let keeper_name = String.trim keeper in
  if String.equal keeper_name "" then
    Error (Gql_field_error.Failed "name is required")
  else
    let* () = require_sandbox_logs_access auth keeper_name in
    let tail = Option.value ~default:200 tail |> max 1 |> min 500 in
    let timeout_sec =
      Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()
    in
    let outcome =
      match Atomic.get sandbox_logs_reader_ref with
      | Some reader ->
          reader ~config:auth.config ~keeper_name ~timeout_sec ~tail
      | None ->
          Keeper_sandbox_control.logs_json ~config:auth.config ~keeper_name
            ~timeout_sec ~tail ()
    in
    match outcome with
    | Ok json -> (
        match decode_sandbox_logs_snapshot json with
        | Ok snap -> Ok (Slr_snapshot snap)
        | Error detail ->
            Error
              (Gql_field_error.Failed
                 ("sandbox logs projection decode failed: " ^ detail)))
    | Error Keeper_sandbox_control.Sandbox_logs_keeper_not_found ->
        Ok
          (Slr_not_found
             { slf_keeper = keeper_name
             ; slf_message = "unknown keeper: " ^ keeper_name
             })
    | Error (Keeper_sandbox_control.Sandbox_logs_meta_read_failed detail) ->
        Ok
          (Slr_meta_read_failed
             { slf_keeper = keeper_name; slf_message = detail })
    | Error (Keeper_sandbox_control.Sandbox_logs_backend_failed detail) ->
        Ok
          (Slr_backend_failed
             { slf_keeper = keeper_name; slf_message = detail })

(* ========================================================================= *)
(* 3. Query.keeperMemoryFacts (/api/v1/keepers/:k/memory-facts)              *)
(* ========================================================================= *)

type search_turn_occurrence =
  { sto_turn_ref : Ids.Turn_ref.t
  ; sto_recorded_at : float
  ; sto_count : int
  }

type search_history_records =
  { shr_by_fact : search_turn_occurrence By_id.t By_id.t
  ; shr_unreadable : int
  ; shr_unlinked : int
  }

type search_history_raw =
  | Sh_absent
  | Sh_unavailable
  | Sh_read of
      { sh_records : search_history_records
      ; sh_from_start : bool
      ; sh_partial_tail : bool
      }

type search_history_status =
  | Shs_available
  | Shs_partial
  | Shs_absent
  | Shs_unavailable

type search_history_coverage =
  { shc_source : string
  ; shc_scope : string
  ; shc_status : search_history_status
  ; shc_unreadable_rows : int
  ; shc_unlinked_searches : int
  }

let empty_search_records =
  { shr_by_fact = By_id.empty; shr_unreadable = 0; shr_unlinked = 0 }

let add_search_occurrence ~turn_ref ~recorded_at by_fact memory_id =
  let add turns =
    By_id.update (Ids.Turn_ref.to_string turn_ref)
      (function
        | None ->
            Some
              { sto_turn_ref = turn_ref
              ; sto_recorded_at = recorded_at
              ; sto_count = 1
              }
        | Some prior ->
            Some
              { sto_turn_ref = turn_ref
              ; sto_recorded_at = Float.max recorded_at prior.sto_recorded_at
              ; sto_count = prior.sto_count + 1
              })
      turns
  in
  By_id.update memory_id
    (fun previous -> Some (add (Option.value previous ~default:By_id.empty)))
    by_fact

let ordinary_ids_of_json values =
  let rec loop acc = function
    | [] -> Some (List.sort_uniq String.compare acc)
    | `String id :: rest when Keeper_memory_os_types.is_ordinary_memory_id id ->
        loop (id :: acc) rest
    | ( `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
      | `Assoc _ )
      :: _ ->
        None
  in
  loop [] values

let add_search_record ~keeper records fields =
  let bad = { records with shr_unreadable = records.shr_unreadable + 1 } in
  let keys = List.map fst fields in
  let timestamp =
    match List.assoc_opt "ts_unix" fields with
    | Some (`Float at) when Float.is_finite at && at >= 0. -> Some at
    | Some (`Int at) when at >= 0 -> Some (float_of_int at)
    | Some
        ( `Float _ | `Int _ | `Null | `Bool _ | `Intlit _ | `String _ | `List _
        | `Assoc _ )
    | None ->
        None
  in
  let owner_matches =
    match List.assoc_opt "keeper_name" fields with
    | None -> true
    | Some (`String owner) -> String.equal keeper owner
    | Some
        (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
      ->
        false
  in
  if
    (not owner_matches)
    || List.length (List.sort_uniq String.compare keys) <> List.length keys
  then bad
  else
    match (List.assoc_opt "matched_memory_ids" fields, timestamp) with
    | Some (`List raw_ids), Some recorded_at -> (
        match (ordinary_ids_of_json raw_ids, List.assoc_opt "turn_ref" fields) with
        | None, _ -> bad
        | Some [], _ -> records
        | Some (_ :: _), (Some `Null | None) ->
            { records with shr_unlinked = records.shr_unlinked + 1 }
        | Some ids, Some (`String raw) -> (
            match Ids.Turn_ref.of_string raw with
            | Some turn_ref
              when Ids.Turn_ref.absolute_turn turn_ref >= 0
                   && String.equal (Ids.Turn_ref.to_string turn_ref) raw ->
                { records with
                  shr_by_fact =
                    List.fold_left
                      (add_search_occurrence ~turn_ref ~recorded_at)
                      records.shr_by_fact ids
                }
            | Some _ | None -> bad)
        | ( Some (_ :: _)
          , Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
          ) ->
            bad)
    | ( ( Some
            ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
            | `Assoc _ )
        | None )
      , _ )
    | Some (`List _), None ->
        bad

let add_search_line ~keeper records line =
  match Yojson.Safe.from_string line with
  | `Assoc fields -> (
      match List.assoc_opt "event" fields with
      | Some (`String "memory_search") -> add_search_record ~keeper records fields
      | Some
          ( `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
          | `List _ | `Assoc _ )
      | None ->
          records)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _
  | exception Yojson.Json_error _ ->
      { records with shr_unreadable = records.shr_unreadable + 1 }

let read_search_history_inline ~config ~keeper =
  let path = Keeper_types_support.keeper_decision_log_path config keeper in
  match
    Keeper_memory_recall.read_tail_of_file path
      ~max_bytes:Dashboard_http_keeper_types.decision_tail_max_bytes
      ~max_lines:max_int
  with
  | Error cause ->
      Keeper_memory_recall.record_memory_recall_read_error
        ~site:"memory_search_turns" path cause;
      Sh_unavailable
  | Ok Keeper_memory_recall.No_file -> Sh_absent
  | Ok (Keeper_memory_recall.Tail tail) ->
      let lines, partial_tail =
        match (tail.completion, List.rev tail.lines) with
        | Keeper_memory_recall.Partial_last_line, _unfinished :: complete ->
            (List.rev complete, true)
        | Keeper_memory_recall.Partial_last_line, [] ->
            ([], not tail.from_file_start)
        | Keeper_memory_recall.Complete, _ -> (tail.lines, false)
      in
      Sh_read
        { sh_records =
            List.fold_left (add_search_line ~keeper) empty_search_records lines
        ; sh_from_start = tail.from_file_start
        ; sh_partial_tail = partial_tail
        }

let search_turns_for history ~memory_id =
  let turns =
    match history with
    | Sh_absent | Sh_unavailable -> []
    | Sh_read { sh_records; _ } -> (
        match By_id.find_opt memory_id sh_records.shr_by_fact with
        | None -> []
        | Some rows -> List.map snd (By_id.bindings rows))
  in
  let latest_first a b = Float.compare b.sto_recorded_at a.sto_recorded_at in
  List.stable_sort latest_first turns

let search_history_coverage_of history =
  let shc_status, shc_unreadable_rows, shc_unlinked_searches =
    match history with
    | Sh_absent -> (Shs_absent, 0, 0)
    | Sh_unavailable -> (Shs_unavailable, 0, 0)
    | Sh_read { sh_records; sh_from_start; sh_partial_tail } ->
        let partial =
          (not sh_from_start) || sh_partial_tail
          || sh_records.shr_unreadable > 0
          || sh_records.shr_unlinked > 0
        in
        ( (if partial then Shs_partial else Shs_available)
        , sh_records.shr_unreadable
        , sh_records.shr_unlinked )
  in
  { shc_source = "keeper_memory_search"
  ; shc_scope = "current_decision_log"
  ; shc_status
  ; shc_unreadable_rows
  ; shc_unlinked_searches
  }

type memory_fact_events_view =
  { mfe_search_turns : search_turn_occurrence list
  ; mfe_summary : Keeper_memory_os_events.summary
  }

type memory_ordinary_fact_view =
  { mof_memory_id : string
  ; mof_fact : Keeper_memory_os_types.fact
  ; mof_merged_from : string list
  ; mof_events : memory_fact_events_view
  }

type memory_ordinary_present_view =
  { mop_revision : int
  ; mop_snapshot_sha256 : string
  ; mop_updated_at : float
  ; mop_facts : memory_ordinary_fact_view list
  ; mop_support_invalidations : Keeper_memory_os_current.support_invalidation list
  }

type memory_ordinary_branch =
  | Mob_absent
  | Mob_present of memory_ordinary_present_view
  | Mob_read_error of string

type memory_source_bound_branch =
  | Msb_absent
  | Msb_present of Keeper_memory_source_current.t
  | Msb_read_error of string

type memory_facts_view =
  { mf_keeper : string
  ; mf_dashboard_surface : string
  ; mf_ordinary : memory_ordinary_branch
  ; mf_source_bound : memory_source_bound_branch
  ; mf_search_history : search_history_coverage
  ; mf_events_unreadable_lines : int
  ; mf_events_read_error : string option
  }

let memory_os_keepers_dir (config : Workspace.config) =
  (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir

let read_commit_lineage_inline ~keepers_dir ~keeper_id =
  let log_path =
    Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id
  in
  let collect (revisions, merges) (fact, removal) =
    match (removal : Librarian_effects.removal) with
    | (Revised_into into_id | Superseded_by into_id)
      when Keeper_memory_os_types.is_ordinary fact ->
        ( { Keeper_memory_os_types.superseded =
              Keeper_memory_os_types.memory_id fact
          ; superseded_by = into_id
          }
          :: revisions
        , merges )
    | Merged_into into_id when Keeper_memory_os_types.is_ordinary fact ->
        ( revisions
        , { Keeper_memory_os_types.absorbed =
              Keeper_memory_os_types.memory_id fact
          ; into = into_id
          }
          :: merges )
    | Revised_into _ | Superseded_by _ | Merged_into _ | Retracted _ | Dropped _
    | Support_lost _ | Molted _ ->
        (revisions, merges)
  in
  Librarian_archive.history log_path
  |> Result.map (fun history ->
         let { Librarian_archive.active = history; counts; coverage } =
           Librarian_archive.lineage history
         in
         let old =
           List.fold_left
             (fun acc (entry : Librarian_archive.left) ->
               collect acc (entry.fact, entry.removal))
             ([], []) history.Librarian_archive.unsequenced
         in
         let revisions, merges =
           List.fold_left
             (fun acc (c : Librarian_memory_change.t) ->
               List.fold_left collect acc c.removed)
             old history.changes
         in
         let detail =
           match coverage with
           | Librarian_observation_laws.Counts.Live_only ->
               let damage =
                 if history.unreadable = 0 then ""
                 else
                   Printf.sprintf
                     "%d unreadable or conflicting memory history records. "
                     history.unreadable
               in
               Some
                 (damage
                  ^ "Only events from the active journal generation were \
                     counted. Retraction counts are lower bounds.")
           | Librarian_observation_laws.Counts.Lower_bound
             when history.unreadable > 0 ->
               Some
                 (Printf.sprintf
                    "%d unreadable or conflicting memory history records; \
                     retraction counts are lower bounds"
                    history.unreadable)
           | Librarian_observation_laws.Counts.Lower_bound
             when Librarian_archive.missing_folded_counters history ->
               Some "older history was folded without complete retraction counts"
           | Librarian_observation_laws.Counts.Lower_bound ->
               Some
                 "Memory journal coverage is incomplete. Retraction counts are \
                  lower bounds."
           | Librarian_observation_laws.Counts.Complete -> None
         in
         (List.rev revisions, List.rev merges, counts, detail))
  |> Result.map_error Private_jsonl_scan.error_to_string

let read_keeper_memory_facts_inline ~(config : Workspace.config) ~keeper :
    memory_facts_view =
  let keepers_dir = memory_os_keepers_dir config in
  let event_rows, sidecar_read_error =
    match Keeper_memory_os_events.read ~keepers_dir ~keeper_id:keeper with
    | Ok rows -> (rows, None)
    | Error error ->
        ([], Some (Keeper_memory_os_events.file_read_error_to_string error))
  in
  let revisions, merges, counts, lineage_read_error =
    match read_commit_lineage_inline ~keepers_dir ~keeper_id:keeper with
    | Ok result -> result
    | Error detail ->
        ( []
        , []
        , Memory_id_clset.empty
        , Some ("memory commit log lineage read failed: " ^ detail) )
  in
  let merged_from_index : (string, string list) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (link : Keeper_memory_os_types.absorbed_statement) ->
      if not (String.equal link.absorbed link.into) then
        let prev =
          Option.value ~default:[]
            (Hashtbl.find_opt merged_from_index link.into)
        in
        Hashtbl.replace merged_from_index link.into (link.absorbed :: prev))
    merges;
  let merged_from_for memory_id =
    Option.value ~default:[] (Hashtbl.find_opt merged_from_index memory_id)
    |> List.sort_uniq String.compare
  in
  let events_read_error =
    match (sidecar_read_error, lineage_read_error) with
    | None, None -> None
    | Some detail, None | None, Some detail -> Some detail
    | Some sidecar, Some journal -> Some (sidecar ^ "; " ^ journal)
  in
  let events =
    List.filter_map
      (fun (_, row) -> match row with Ok event -> Some event | Error _ -> None)
      event_rows
  in
  let events_unreadable_lines =
    List.length
      (List.filter
         (fun (_, row) -> match row with Ok _ -> false | Error _ -> true)
         event_rows)
  in
  let search_history = read_search_history_inline ~config ~keeper in
  let ordinary =
    match
      Keeper_memory_os_current.read_with_snapshot_sha256 ~keepers_dir
        ~keeper_id:keeper
    with
    | Error detail -> Mob_read_error detail
    | Ok None -> Mob_absent
    | Ok (Some (snapshot, snapshot_sha256)) ->
        let facts =
          match snapshot.Keeper_memory_os_current.facts with
          | [] -> []
          | raw_facts ->
              let pairs =
                List.map
                  (fun fact -> (Keeper_memory_os_types.memory_id fact, fact))
                  raw_facts
              in
              let summaries =
                Keeper_memory_os_events.summaries_for
                  ~memory_ids:(List.map fst pairs) ~revisions
                  ~retracted_count:(fun id ->
                    (Memory_id_clset.find counts id).retracted)
                  events
              in
              List.map2
                (fun (memory_id, fact) summary ->
                  { mof_memory_id = memory_id
                  ; mof_fact = fact
                  ; mof_merged_from = merged_from_for memory_id
                  ; mof_events =
                      { mfe_search_turns =
                          search_turns_for search_history ~memory_id
                      ; mfe_summary = summary
                      }
                  })
                pairs summaries
        in
        Mob_present
          { mop_revision = snapshot.Keeper_memory_os_current.revision
          ; mop_snapshot_sha256 = snapshot_sha256
          ; mop_updated_at = snapshot.Keeper_memory_os_current.updated_at
          ; mop_facts = facts
          ; mop_support_invalidations = snapshot.change.invalidated
          }
  in
  let source_bound =
    match
      Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir
        ~keeper_id:keeper
    with
    | Error detail -> Msb_read_error detail
    | Ok None -> Msb_absent
    | Ok (Some snapshot) -> Msb_present snapshot
  in
  { mf_keeper = keeper
  ; mf_dashboard_surface = "/api/v1/keepers/:name/memory-facts"
  ; mf_ordinary = ordinary
  ; mf_source_bound = source_bound
  ; mf_search_history = search_history_coverage_of search_history
  ; mf_events_unreadable_lines = events_unreadable_lines
  ; mf_events_read_error = events_read_error
  }

(* ========================================================================= *)
(* 4. Query.keeperMemoryJournal (/api/v1/keepers/:k/memory-journal)          *)
(* ========================================================================= *)

type journal_dropped_fact =
  { jdf_memory_id : string
  ; jdf_reason : string
  }

type journal_committed_entry =
  { jce_structural_id : string
  ; jce_recorded_at : float
  ; jce_revision : int
  ; jce_source : Keeper_memory_os_current.source
  ; jce_change : Keeper_memory_os_current.change
  ; jce_dropped : journal_dropped_fact list
  }

type journal_undecodable_entry =
  { jue_structural_id : string
  ; jue_error : string
  }

type journal_entry_view =
  | Je_committed of journal_committed_entry
  | Je_undecodable of journal_undecodable_entry

type journal_snapshot_view =
  { jsv_keeper : string
  ; jsv_dashboard_surface : string
  ; jsv_returned : int
  ; jsv_undecodable_lines : int
  ; jsv_entries : journal_entry_view list
  ; jsv_activity : Keeper_memory_activity.t option
  }

type journal_read_error_view =
  { jre_keeper : string
  ; jre_read_error : string
  }

type journal_result_view =
  | Jr_snapshot of journal_snapshot_view
  | Jr_read_error of journal_read_error_view

let undecodable_log_line_to_string = function
  | Librarian_log_store.Not_json -> "commit log line is not valid JSON"
  | Librarian_log_store.Inconsistent fault ->
      Librarian_log_store.inconsistency_to_string fault
  | Librarian_log_store.Malformed err ->
      Keeper_memory_os_types.wire_error_to_string err

let journal_projection_identity ~keeper_id line_offset =
  Printf.sprintf "memory:journal:%d:%s:%d" (String.length keeper_id) keeper_id
    line_offset

let read_memory_journal_entries_inline ~keepers_dir ~keeper_id ~limit =
  if limit <= 0 then Ok []
  else
    let log_path =
      Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id
    in
    let tail_q :
        (int * (Librarian_log.commit, Librarian_log_store.undecodable) result)
        Queue.t =
      Queue.create ()
    in
    let pre_tail_count = ref 0 in
    let push_row row =
      Queue.add row tail_q;
      if Queue.length tail_q > limit then
        match Queue.take tail_q with
        | _, Error _ -> ()
        | _, Ok (evicted : Librarian_log.commit) ->
            let added_n = List.length evicted.effects.added in
            let removed_n = List.length evicted.effects.removed in
            let retained = max 0 (!pre_tail_count - removed_n) in
            pre_tail_count := max 0 (retained + added_n)
    in
    match
      Librarian_log_store.fold log_path ~init:()
        ~f:(fun () ({ at; line } : Librarian_log_store.scanned) ->
          match line with
          | Ok (Librarian_log.Started _) -> ()
          | Ok (Librarian_log.Committed commit) ->
              let effects = Librarian_effects.ordinary_projection commit.effects in
              push_row (at, Ok { commit with effects })
          | Error err -> push_row (at, Error err))
    with
    | Error err -> Error (Private_jsonl_scan.error_to_string err)
    | Ok () ->
        let tail_rows =
          Queue.fold (fun acc item -> item :: acc) [] tail_q |> List.rev
        in
        let anchored =
          match
            Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir
              ~keeper_id
          with
          | Ok (Some snap) ->
              let rec walk_back running acc = function
                | [] -> acc
                | (at, Error err) :: older ->
                    walk_back running ((at, Error err) :: acc) older
                | (at, Ok (commit : Librarian_log.commit)) :: older ->
                    let added_n = List.length commit.effects.added in
                    let removed_n = List.length commit.effects.removed in
                    let retained = max 0 (running - added_n) in
                    let before = max 0 (running - added_n + removed_n) in
                    walk_back before ((at, Ok (commit, retained)) :: acc) older
              in
              walk_back (List.length snap.facts) [] (List.rev tail_rows)
          | Ok None | Error _ ->
              let rec walk_forward running acc = function
                | [] -> List.rev acc
                | (at, Error err) :: newer ->
                    walk_forward running ((at, Error err) :: acc) newer
                | (at, Ok (commit : Librarian_log.commit)) :: newer ->
                    let added_n = List.length commit.effects.added in
                    let removed_n = List.length commit.effects.removed in
                    let retained = max 0 (running - removed_n) in
                    let after = max 0 (retained + added_n) in
                    walk_forward after ((at, Ok (commit, retained)) :: acc) newer
              in
              walk_forward !pre_tail_count [] tail_rows
        in
        Ok
          (List.map
             (fun (line_offset, row) ->
               let structural_id =
                 journal_projection_identity ~keeper_id line_offset
               in
               match row with
               | Error err ->
                   Je_undecodable
                     { jue_structural_id = structural_id
                     ; jue_error = undecodable_log_line_to_string err
                     }
               | Ok ((commit : Librarian_log.commit), retained) ->
                   let source = Librarian_log.memory_source commit.cause in
                   let invalidated =
                     List.filter_map
                       (fun ((fact : Keeper_memory_os_types.fact), removal) ->
                         match (removal, fact.basis) with
                         | ( Librarian_effects.Support_lost { missing }
                           , Keeper_memory_os_types.Derived _ ) ->
                             let ids =
                               List.filter Keeper_memory_os_types.is_memory_id
                                 missing
                               |> List.sort_uniq String.compare
                             in
                             if ids = [] then None
                             else
                               Some
                                 { Keeper_memory_os_current.fact
                                 ; missing_premise_ids = ids
                                 }
                         | ( Librarian_effects.Support_lost _
                           , Keeper_memory_os_types.Observed _ )
                         | ( ( Librarian_effects.Dropped _
                             | Librarian_effects.Merged_into _
                             | Librarian_effects.Revised_into _
                             | Librarian_effects.Superseded_by _
                             | Librarian_effects.Retracted _
                             | Librarian_effects.Molted _ )
                           , Keeper_memory_os_types.(Observed _ | Derived _) )
                           ->
                             None)
                       commit.effects.removed
                   in
                   let dropped =
                     List.filter_map
                       (fun ((fact : Keeper_memory_os_types.fact), removal) ->
                         match removal with
                         | Librarian_effects.Dropped { reason }
                         | Librarian_effects.Retracted { reason; _ }
                         | Librarian_effects.Molted { reason } ->
                             if String.equal (String.trim reason) "" then None
                             else
                               Some
                                 { jdf_memory_id =
                                     Keeper_memory_os_types.memory_id fact
                                 ; jdf_reason = reason
                                 }
                         | Librarian_effects.Merged_into _
                         | Librarian_effects.Revised_into _
                         | Librarian_effects.Superseded_by _
                         | Librarian_effects.Support_lost _ ->
                             None)
                       commit.effects.removed
                   in
                   let change : Keeper_memory_os_current.change =
                     { added = commit.effects.added
                     ; removed = List.map fst commit.effects.removed
                     ; retained
                     ; invalidated
                     }
                   in
                   Je_committed
                     { jce_structural_id = structural_id
                     ; jce_recorded_at = commit.at
                     ; jce_revision = commit.revision
                     ; jce_source = source
                     ; jce_change = change
                     ; jce_dropped = dropped
                     })
             anchored)

let read_keeper_memory_journal ~(config : Workspace.config) ~keeper ~limit
    ~include_activity : journal_result_view =
  let limit = Option.value ~default:50 limit |> max 1 |> min 500 in
  let keepers_dir = memory_os_keepers_dir config in
  let entries_res =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_logs_and_keeper_memory.keeperMemoryJournal" (fun () ->
        read_memory_journal_entries_inline ~keepers_dir ~keeper_id:keeper ~limit)
  in
  match entries_res with
  | Error detail ->
      Jr_read_error { jre_keeper = keeper; jre_read_error = detail }
  | Ok entries ->
      let undecodable =
        List.length
          (List.filter
             (function
               | Je_undecodable _ -> true
               | Je_committed _ -> false)
             entries)
      in
      (* [Keeper_memory_activity.read] offloads via [Executor_pool_ref] itself;
         call it after the journal projection finishes rather than nesting. *)
      let activity =
        if include_activity then
          Some (Keeper_memory_activity.read ~keepers_dir ~keeper_id:keeper ~limit)
        else None
      in
      Jr_snapshot
        { jsv_keeper = keeper
        ; jsv_dashboard_surface = "/api/v1/keepers/:name/memory-journal"
        ; jsv_returned = List.length entries
        ; jsv_undecodable_lines = undecodable
        ; jsv_entries = entries
        ; jsv_activity = activity
        }

(* ========================================================================= *)
(* 5. Query.keeperMemoryOsInternals (/api/v1/keepers/:k/memory-os-internals) *)
(* ========================================================================= *)

type compaction_stats_view =
  { cs_present : bool
  ; cs_epoch_count : int
  ; cs_archived_turns_count : int
  ; cs_anchor_bytes : int
  ; cs_latest_epoch_id : int option
  ; cs_covers_through_turn : string option
  ; cs_archived_epochs_through : int option
  ; cs_observations_count : int
  ; cs_read_error : string option
  }

type canonical_turns_stats_view =
  { cts_present : bool
  ; cts_turn_count : int
  ; cts_latest_turn_id : string option
  ; cts_latest_runtime_kind : string option
  ; cts_latest_runtime_id : string option
  ; cts_latest_created_at : float option
  ; cts_compaction_watermark_seq : int option
  ; cts_compaction_watermark_epoch : int option
  ; cts_history_resets_count : int
  ; cts_latest_reset_at : float option
  ; cts_read_error : string option
  }

type librarian_molt_view =
  { lm_writer_kind : string
  ; lm_writer_state : string option
  ; lm_pending_molt_json : string option
  ; lm_pending_molt_categories : string list
  ; lm_available_acts : string list
  }

type memory_os_internals_view =
  { moi_keeper : string
  ; moi_dashboard_surface : string
  ; moi_compaction : compaction_stats_view
  ; moi_canonical_turns : canonical_turns_stats_view
  ; moi_memory_digest : Keeper_memory_digest.cached_meta
  ; moi_librarian_molt : librarian_molt_view
  }

let string_list_of_json_field key fields =
  match List.assoc_opt key fields with
  | Some (`List items) ->
      List.filter_map
        (function
          | `String s -> Some s
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _
            ->
              None)
        items
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None ->
      []

let extract_librarian_molt writer_row : librarian_molt_view =
  let empty kind =
    { lm_writer_kind = kind
    ; lm_writer_state = None
    ; lm_pending_molt_json = None
    ; lm_pending_molt_categories = []
    ; lm_available_acts = []
    }
  in
  match writer_row with
  | `Assoc fields -> (
      match (List.assoc_opt "kind" fields, List.assoc_opt "row" fields) with
      | Some (`String "writer"), Some (`Assoc row_fields) ->
          let writer_state =
            match List.assoc_opt "state" row_fields with
            | Some (`String s) -> Some s
            | Some
                ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
                | `Assoc _ )
            | None ->
                None
          in
          let pending_molt_json =
            match List.assoc_opt "pending_molt" row_fields with
            | None | Some `Null -> None
            | Some v -> Some (Yojson.Safe.to_string v)
          in
          { lm_writer_kind = "writer"
          ; lm_writer_state = writer_state
          ; lm_pending_molt_json = pending_molt_json
          ; lm_pending_molt_categories =
              string_list_of_json_field "pending_molt_categories" row_fields
          ; lm_available_acts =
              string_list_of_json_field "available_acts" row_fields
          }
      | Some (`String kind), _ -> empty kind
      | ( ( Some
              ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
              | `Assoc _ )
          | None )
        , _ ) ->
          empty "unknown")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      empty "unknown"

let read_keeper_memory_os_internals ~(config : Workspace.config) ~keeper :
    memory_os_internals_view =
  let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
  let config_keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let compaction =
    match
      Keeper_compaction.inspect_stats ~keepers_dir:config_keepers_dir
        ~keeper_id:keeper
    with
    | Error err ->
        { cs_present = false
        ; cs_epoch_count = 0
        ; cs_archived_turns_count = 0
        ; cs_anchor_bytes = 0
        ; cs_latest_epoch_id = None
        ; cs_covers_through_turn = None
        ; cs_archived_epochs_through = None
        ; cs_observations_count = 0
        ; cs_read_error = Some (Keeper_compaction.store_error_to_string err)
        }
    | Ok s ->
        let latest_epoch_id, covers_through_turn, archived_epochs_through, obs =
          match s.latest_anchor with
          | None -> (None, None, None, 0)
          | Some a ->
              ( Some a.epoch_id
              , Some (Keeper_compaction_atom.coverage_to_string a.coverage)
              , a.archived_epochs_through
              , List.length a.observations )
        in
        { cs_present = s.present
        ; cs_epoch_count = s.epoch_count
        ; cs_archived_turns_count = s.archived_atom_count
        ; cs_anchor_bytes = s.anchor_bytes
        ; cs_latest_epoch_id = latest_epoch_id
        ; cs_covers_through_turn = covers_through_turn
        ; cs_archived_epochs_through = archived_epochs_through
        ; cs_observations_count = obs
        ; cs_read_error = None
        }
  in
  let canonical_turns =
    match
      Keeper_canonical_turn_store.inspect_stats ~keepers_dir:config_keepers_dir
        ~keeper_id:keeper
    with
    | Error err ->
        { cts_present = false
        ; cts_turn_count = 0
        ; cts_latest_turn_id = None
        ; cts_latest_runtime_kind = None
        ; cts_latest_runtime_id = None
        ; cts_latest_created_at = None
        ; cts_compaction_watermark_seq = None
        ; cts_compaction_watermark_epoch = None
        ; cts_history_resets_count = 0
        ; cts_latest_reset_at = None
        ; cts_read_error =
            Some (Keeper_canonical_turn_store.store_error_to_string err)
        }
    | Ok s ->
        { cts_present = s.present
        ; cts_turn_count = s.turn_count
        ; cts_latest_turn_id = Option.map Ids.Turn_id.to_string s.latest_turn_id
        ; cts_latest_runtime_kind =
            Option.map Keeper_canonical_turn_store.runtime_kind_to_string
              s.latest_runtime_kind
        ; cts_latest_runtime_id = s.latest_runtime_id
        ; cts_latest_created_at = s.latest_created_at
        ; cts_compaction_watermark_seq =
            Option.map Int64.to_int s.compaction_watermark_seq
        ; cts_compaction_watermark_epoch = s.compaction_watermark_epoch
        ; cts_history_resets_count = s.history_resets_count
        ; cts_latest_reset_at = s.latest_reset_at
        ; cts_read_error = None
        }
  in
  let memory_digest =
    Keeper_memory_digest.read_cached_meta ~keepers_dir:binding.keepers_dir
      ~keeper_id:keeper
  in
  let writer_row =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_logs_and_keeper_memory.keeperMemoryOsInternals.writer"
      (fun () ->
        Keeper_memory_writer_health.keeper_rows_for_binding ~config binding
          keeper)
  in
  { moi_keeper = keeper
  ; moi_dashboard_surface = "/api/v1/keepers/:name/memory-os-internals"
  ; moi_compaction = compaction
  ; moi_canonical_turns = canonical_turns
  ; moi_memory_digest = memory_digest
  ; moi_librarian_molt = extract_librarian_molt writer_row
  }

(* ========================================================================= *)
(* 6. Query.keeperPersonalMemory (/api/v1/keepers/:k/memory/personal)        *)
(* ========================================================================= *)

type personal_memory_account_view =
  { pma_kind : string
  ; pma_version : int
  ; pma_user_id : string
  }

type personal_memory_conversation_view =
  { pmc_kind : string
  ; pmc_guild_id : string option
  ; pmc_channel_id : string
  }

type personal_memory_fact_view =
  { pmf_memory_id : string
  ; pmf_account : personal_memory_account_view
  ; pmf_account_name : string option
  ; pmf_conversation : personal_memory_conversation_view
  ; pmf_server_name : string option
  ; pmf_channel_name : string option
  ; pmf_claim : string
  ; pmf_first_seen : float
  ; pmf_last_seen : float
  ; pmf_evidence_message_ids : string list
  }

type personal_memory_present_view =
  { pmp_keeper : string
  ; pmp_revision : int
  ; pmp_facts : personal_memory_fact_view list
  }

type personal_memory_read_error_view =
  { pmre_keeper : string
  ; pmre_read_error : string
  }

type personal_memory_result_view =
  | Pmr_absent of string
  | Pmr_present of personal_memory_present_view
  | Pmr_read_error of personal_memory_read_error_view

let seen_discord_name ~base_path scope id =
  Keeper_connector_names.recall ~base_dir:base_path
    ~connector:Channel_gate_discord_state.channel ~scope ~id

let project_personal_fact ~base_path
    ((fact : Keeper_memory_os_types.fact),
     (observation : Keeper_memory_os_types.personal_observation)) :
    personal_memory_fact_view =
  let (Connector_memory_scope.Discord { account; guild_id; channel_id }) =
    observation.scope
  in
  let user_id = Connector_account_ref.discord_user_id account in
  { pmf_memory_id = Keeper_memory_os_types.memory_id fact
  ; pmf_account =
      { pma_kind = "discord_user"; pma_version = 1; pma_user_id = user_id }
  ; pmf_account_name =
      seen_discord_name ~base_path Keeper_connector_names.Person user_id
  ; pmf_conversation =
      { pmc_kind = "discord"
      ; pmc_guild_id = guild_id
      ; pmc_channel_id = channel_id
      }
  ; pmf_server_name =
      Option.bind guild_id (fun id ->
          seen_discord_name ~base_path Keeper_connector_names.Server id)
  ; pmf_channel_name =
      seen_discord_name ~base_path Keeper_connector_names.Channel channel_id
  ; pmf_claim = fact.claim
  ; pmf_first_seen = fact.first_seen
  ; pmf_last_seen = fact.last_seen
  ; pmf_evidence_message_ids = observation.message_ids
  }

let read_keeper_personal_memory ~(auth : authorized) ~keeper :
    personal_memory_result_view =
  let base_path = auth.config.Workspace.base_path in
  let keepers_dir = memory_os_keepers_dir auth.config in
  let outcome =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_logs_and_keeper_memory.keeperPersonalMemory" (fun () ->
        match
          Keeper_memory_os_current.read_personal_inventory ~keepers_dir
            ~keeper_id:keeper
        with
        | Error detail -> Error detail
        | Ok None -> Ok None
        | Ok
            (Some
               ({ snapshot_revision; personal_facts } :
                 Keeper_memory_os_current.personal_inventory)) ->
            let facts =
              List.map (project_personal_fact ~base_path) personal_facts
            in
            Ok
              (Some
                 { pmp_keeper = keeper
                 ; pmp_revision = snapshot_revision
                 ; pmp_facts = facts
                 }))
  in
  match outcome with
  | Error detail ->
      Pmr_read_error { pmre_keeper = keeper; pmre_read_error = detail }
  | Ok inventory_opt -> (
      let actor = Auth_gate.actor_of_principal auth.caller.Auth_gate.principal in
      Log.Keeper.info "admin personal Memory read keeper=%s actor=%s" keeper
        actor;
      match inventory_opt with
      | None -> Pmr_absent keeper
      | Some present -> Pmr_present present)

(* ========================================================================= *)
(* 7. Query.keeperMemoryHealth (/api/v1/dashboard/keeper-memory-health)      *)
(* ========================================================================= *)

let memory_health_schema = "keeper.memory_os.current_health.v19"

type pass_changes_view =
  { pc_added : int
  ; pc_absorbed : int
  ; pc_superseded : int
  ; pc_dropped : int
  }

type changes_since_start_view =
  { css_admission : pass_changes_view
  ; css_durable : pass_changes_view
  ; css_continuity : pass_changes_view
  ; css_cleanup : pass_changes_view
  ; css_keeper_write : pass_changes_view
  ; css_keeper_delete : pass_changes_view
  ; css_operator_delete : pass_changes_view
  }

type vision_error_reason_view =
  { ver_reason : string
  ; ver_count : int
  }

type memory_health_alert_view =
  { mha_code : string
  ; mha_severity : Keeper_memory_health_totals.alert_severity
  ; mha_target : string
  ; mha_label : string
  ; mha_message : string
  }

type memory_health_row_view =
  { mhr_keeper_id : string
  ; mhr_revision : int
  ; mhr_updated_at : float option
  ; mhr_facts : int
  ; mhr_observed_facts : int
  ; mhr_derived_facts : int
  ; mhr_support_invalidations : int
  ; mhr_snapshot_bytes : int
  ; mhr_added : int
  ; mhr_removed : int
  ; mhr_snapshot_present : bool
  ; mhr_age_bins : int list option
  ; mhr_facts_by_hour : Keeper_memory_journal_outcome.facts_at_hour list
  ; mhr_changes_since_start : changes_since_start_view
  ; mhr_writer_kind : string
  ; mhr_writer_json : string
  ; mhr_librarian_failures : int
  ; mhr_vision_ingest_errors : int
  ; mhr_vision_ingest_error_reasons : vision_error_reason_view list
  ; mhr_read_error : string option
  ; mhr_source_revision : int
  ; mhr_source_facts : int
  ; mhr_source_invalidations : int
  ; mhr_source_snapshot_bytes : int
  ; mhr_source_snapshot_present : bool
  ; mhr_source_read_error : string option
  ; mhr_alerts : memory_health_alert_view list
  }

type memory_health_view =
  { mh_schema : string
  ; mh_generated_at : float
  ; mh_keepers : memory_health_row_view list
  ; mh_keeper : memory_health_row_view option
  ; mh_totals : Keeper_memory_health_totals.t
  }

let zero_pass_changes =
  { pc_added = 0; pc_absorbed = 0; pc_superseded = 0; pc_dropped = 0 }

let empty_changes_since_start =
  { css_admission = zero_pass_changes
  ; css_durable = zero_pass_changes
  ; css_continuity = zero_pass_changes
  ; css_cleanup = zero_pass_changes
  ; css_keeper_write = zero_pass_changes
  ; css_keeper_delete = zero_pass_changes
  ; css_operator_delete = zero_pass_changes
  }

let totals_row_of_view (r : memory_health_row_view) :
    Keeper_memory_health_totals.Row.t =
  { Keeper_memory_health_totals.Row.facts = r.mhr_facts
  ; observed_facts = r.mhr_observed_facts
  ; derived_facts = r.mhr_derived_facts
  ; support_invalidations = r.mhr_support_invalidations
  ; snapshot_bytes = r.mhr_snapshot_bytes
  ; added = r.mhr_added
  ; removed = r.mhr_removed
  ; source_facts = r.mhr_source_facts
  ; source_invalidations = r.mhr_source_invalidations
  ; source_snapshot_bytes = r.mhr_source_snapshot_bytes
  ; librarian_failures = r.mhr_librarian_failures
  ; vision_ingest_errors = r.mhr_vision_ingest_errors
  ; read_error = Option.is_some r.mhr_read_error
  ; source_read_error = Option.is_some r.mhr_source_read_error
  ; snapshot_present = r.mhr_snapshot_present
  ; alerts = List.map (fun a -> a.mha_severity) r.mhr_alerts
  }

let decode_pass_changes json =
  let* pc_added = req_int "added" json in
  let* pc_absorbed = req_int "absorbed" json in
  let* pc_superseded = req_int "superseded" json in
  let* pc_dropped = req_int "dropped" json in
  Ok { pc_added; pc_absorbed; pc_superseded; pc_dropped }

let decode_changes_since_start json =
  let field k =
    match assoc_member k json with
    | Some v -> decode_pass_changes v
    | None -> Error (Printf.sprintf "missing changes_since_start.%s" k)
  in
  let* css_admission = field "admission" in
  let* css_durable = field "durable" in
  let* css_continuity = field "continuity" in
  let* css_cleanup = field "cleanup" in
  let* css_keeper_write = field "keeper_write" in
  let* css_keeper_delete = field "keeper_delete" in
  let* css_operator_delete = field "operator_delete" in
  Ok
    { css_admission
    ; css_durable
    ; css_continuity
    ; css_cleanup
    ; css_keeper_write
    ; css_keeper_delete
    ; css_operator_delete
    }

let decode_alert_severity = function
  | "warn" -> Ok Keeper_memory_health_totals.Alert_warn
  | "error" -> Ok Keeper_memory_health_totals.Alert_error
  | other -> Error (Printf.sprintf "unknown alert severity %S" other)

let decode_health_alert json =
  let* mha_code = req_string "code" json in
  let* sev_str = req_string "severity" json in
  let* mha_severity = decode_alert_severity sev_str in
  let* mha_target = req_string "target" json in
  let* mha_label = req_string "label" json in
  let* mha_message = req_string "message" json in
  Ok { mha_code; mha_severity; mha_target; mha_label; mha_message }

let decode_age_bins json =
  match assoc_member "age_bins" json with
  | None | Some `Null -> Ok None
  | Some (`List xs) ->
      let* bins =
        map_result
          (function
            | `Int n -> Ok n
            | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _
            | `Assoc _ ->
                Error "expected int in age_bins")
          xs
      in
      Ok (Some bins)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
      Error "expected list or null for age_bins"

let decode_facts_at_hour json =
  let* recorded_at = req_float "recorded_at" json in
  let* facts = req_int "facts" json in
  Ok { Keeper_memory_journal_outcome.recorded_at; facts }

let decode_vision_error_reason json =
  let* ver_reason = req_string "reason" json in
  let* ver_count = req_int "count" json in
  Ok { ver_reason; ver_count }

let writer_kind_of_json json =
  match assoc_member "kind" json with
  | Some (`String k) -> k
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
  | None ->
      "unknown"

let decode_memory_health_row json =
  let* mhr_keeper_id = req_string "keeper_id" json in
  let* mhr_revision = req_int "revision" json in
  let* mhr_updated_at = opt_float "updated_at" json in
  let* mhr_facts = req_int "facts" json in
  let* mhr_observed_facts = req_int "observed_facts" json in
  let* mhr_derived_facts = req_int "derived_facts" json in
  let* mhr_support_invalidations = req_int "support_invalidations" json in
  let* mhr_snapshot_bytes = req_int "snapshot_bytes" json in
  let* mhr_added = req_int "added" json in
  let* mhr_removed = req_int "removed" json in
  let* mhr_snapshot_present = req_bool "snapshot_present" json in
  let* mhr_age_bins = decode_age_bins json in
  let* raw_fbh = req_list "facts_by_hour" json in
  let* mhr_facts_by_hour = map_result decode_facts_at_hour raw_fbh in
  let* mhr_changes_since_start =
    match assoc_member "changes_since_start" json with
    | Some v -> decode_changes_since_start v
    | None -> Error "missing changes_since_start"
  in
  let* writer_val =
    match assoc_member "writer" json with
    | Some v -> Ok v
    | None -> Error "missing writer"
  in
  let mhr_writer_kind = writer_kind_of_json writer_val in
  let mhr_writer_json = Yojson.Safe.to_string writer_val in
  let* mhr_librarian_failures = req_int "librarian_failures" json in
  let* mhr_vision_ingest_errors = req_int "vision_ingest_errors" json in
  let* raw_reasons = req_list "vision_ingest_error_reasons" json in
  let* mhr_vision_ingest_error_reasons =
    map_result decode_vision_error_reason raw_reasons
  in
  let* mhr_read_error = opt_string "read_error" json in
  let* mhr_source_revision = req_int "source_revision" json in
  let* mhr_source_facts = req_int "source_facts" json in
  let* mhr_source_invalidations = req_int "source_invalidations" json in
  let* mhr_source_snapshot_bytes = req_int "source_snapshot_bytes" json in
  let* mhr_source_snapshot_present = req_bool "source_snapshot_present" json in
  let* mhr_source_read_error = opt_string "source_read_error" json in
  let* raw_alerts = req_list "alerts" json in
  let* mhr_alerts = map_result decode_health_alert raw_alerts in
  Ok
    { mhr_keeper_id
    ; mhr_revision
    ; mhr_updated_at
    ; mhr_facts
    ; mhr_observed_facts
    ; mhr_derived_facts
    ; mhr_support_invalidations
    ; mhr_snapshot_bytes
    ; mhr_added
    ; mhr_removed
    ; mhr_snapshot_present
    ; mhr_age_bins
    ; mhr_facts_by_hour
    ; mhr_changes_since_start
    ; mhr_writer_kind
    ; mhr_writer_json
    ; mhr_librarian_failures
    ; mhr_vision_ingest_errors
    ; mhr_vision_ingest_error_reasons
    ; mhr_read_error
    ; mhr_source_revision
    ; mhr_source_facts
    ; mhr_source_invalidations
    ; mhr_source_snapshot_bytes
    ; mhr_source_snapshot_present
    ; mhr_source_read_error
    ; mhr_alerts
    }

let decode_server_fleet_json json =
  let* schema = req_string "schema" json in
  let* generated_at = req_float "generated_at" json in
  let* raw_keepers = req_list "keepers" json in
  let* keepers = map_result decode_memory_health_row raw_keepers in
  Ok (schema, generated_at, keepers)

let decode_server_row_json json =
  let* schema = req_string "schema" json in
  let* generated_at = req_float "generated_at" json in
  let* row_opt =
    match assoc_member "keeper" json with
    | None | Some `Null -> Ok None
    | Some row_json ->
        let* row = decode_memory_health_row row_json in
        Ok (Some row)
  in
  Ok (schema, generated_at, row_opt)

(* Standalone fallback computation when no live [masc.server] reader is
   installed (e.g., offline unit tests). Uses the exact same domain modules and
   alert rules as [Server_dashboard_http_keeper_memory_health]. *)

let librarian_failures_metric =
  Keeper_metrics.(to_string MemoryOsLibrarianFailures)

let vision_ingest_error_metric =
  Keeper_metrics.(to_string VisionIngestErrors)

let rendered_source_bytes ~facts ~invalidations =
  List.fold_left
    (fun total fact ->
      total + String.length (Keeper_memory_source_current.render_fact fact))
    0 facts
  + List.fold_left
      (fun total inv ->
        total
        + String.length (Keeper_memory_source_current.render_invalidation inv))
      0 invalidations

let health_keeper_ids ~keepers_dir =
  let configured =
    Keeper_types_profile.discover_keepers_toml keepers_dir
    |> List.map Keeper_types_profile.keeper_toml_discovery_name
  in
  configured
  @ Keeper_memory_os_current.list_keeper_ids_for_keepers_dir ~keepers_dir
  @ Keeper_memory_source_current.list_keeper_ids_for_keepers_dir ~keepers_dir
  |> List.sort_uniq String.compare

let compute_standalone_row ~now ~keepers_dir ~writer keeper_id :
    memory_health_row_view =
  let source_revision, source_facts, source_invalidations, source_snapshot_bytes
      , source_snapshot_present, source_read_error =
    match
      Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id
    with
    | Ok None -> (0, 0, 0, 0, false, None)
    | Ok (Some snap) ->
        ( snap.revision
        , List.length snap.facts
        , List.length snap.invalidations
        , rendered_source_bytes ~facts:snap.facts
            ~invalidations:snap.invalidations
        , true
        , None )
    | Error msg -> (0, 0, 0, 0, false, Some msg)
  in
  let journal = Keeper_memory_journal_outcome.read ~keepers_dir ~keeper_id in
  let journal_error =
    Option.map (fun err -> "memory commit log: " ^ err) journal.read_error
  in
  let librarian_failures =
    Otel_metric_store.metric_value_or_zero librarian_failures_metric
      ~labels:[ ("keeper", keeper_id); ("site", "memory_os_librarian") ]
      ()
    |> int_of_float
  in
  let vision_reasons =
    List.filter_map
      (fun reason ->
        let count =
          Otel_metric_store.metric_value_or_zero vision_ingest_error_metric
            ~labels:[ ("keeper", keeper_id); ("reason", reason) ]
            ()
          |> int_of_float
        in
        if count > 0 then Some { ver_reason = reason; ver_count = count }
        else None)
      Keeper_vision_ingest.error_reasons
  in
  let vision_ingest_errors =
    List.fold_left (fun total r -> total + r.ver_count) 0 vision_reasons
  in
  let revision, updated_at, facts, observed_facts, derived_facts
      , support_invalidations, snapshot_bytes, added, removed, snapshot_present
      , first_seen, read_error =
    match
      Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id
    with
    | Ok None -> (0, None, 0, 0, 0, 0, 0, 0, 0, false, None, journal_error)
    | Ok (Some snap) ->
        let obs, der =
          List.fold_left
            (fun (o, d) (fact : Keeper_memory_os_types.fact) ->
              match fact.basis with
              | Keeper_memory_os_types.Observed _ -> (o + 1, d)
              | Keeper_memory_os_types.Derived _ -> (o, d + 1))
            (0, 0) snap.facts
        in
        let times =
          List.map (fun (f : Keeper_memory_os_types.fact) -> f.first_seen)
            snap.facts
        in
        let first_seen =
          if List.for_all Keeper_memory_time.displayable times then Some times
          else None
        in
        ( snap.revision
        , Some snap.updated_at
        , List.length snap.facts
        , obs
        , der
        , List.length snap.change.invalidated
        , String.length (Keeper_memory_os_render.render_facts snap.facts)
        , List.length snap.change.added
        , List.length snap.change.removed
        , true
        , first_seen
        , journal_error )
    | Error msg ->
        let combined =
          match journal_error with
          | None -> msg
          | Some j -> msg ^ "; " ^ j
        in
        (0, None, 0, 0, 0, 0, 0, 0, 0, false, None, Some combined)
  in
  let mk_alert ~code ~severity ~target ~label ~message =
    { mha_code = code
    ; mha_severity = severity
    ; mha_target = target
    ; mha_label = label
    ; mha_message = message
    }
  in
  let alerts =
    (match read_error with
     | None -> []
     | Some message ->
         [ mk_alert ~code:"snapshot_read_error"
             ~severity:Keeper_memory_health_totals.Alert_warn
             ~target:"snapshot_read_error" ~label:"읽기" ~message
         ])
    @ (match journal.skipped_rows with
       | None -> []
       | Some skipped ->
           [ mk_alert ~code:"commit_log_rows_skipped"
               ~severity:Keeper_memory_health_totals.Alert_warn
               ~target:"commit_log_rows_skipped" ~label:"Memory commit log"
               ~message:
                 (Keeper_memory_journal_outcome.skipped_rows_message skipped)
           ])
    @ (match source_read_error with
       | None -> []
       | Some message ->
           [ mk_alert ~code:"source_snapshot_read_error"
               ~severity:Keeper_memory_health_totals.Alert_warn
               ~target:"source_snapshot_read_error" ~label:"소스 읽기" ~message
           ])
    @ (if librarian_failures <= 0 then []
       else if snapshot_present then
         [ mk_alert ~code:"librarian_failures"
             ~severity:Keeper_memory_health_totals.Alert_warn
             ~target:"librarian_failures" ~label:"Librarian"
             ~message:
               "Librarian runs have failed since server start. The \
                current-memory snapshot is available."
         ]
       else
         [ mk_alert ~code:"librarian_starvation"
             ~severity:Keeper_memory_health_totals.Alert_error
             ~target:"librarian_starvation" ~label:"Librarian"
             ~message:
               (if source_snapshot_present then
                  "Librarian runs failed and no ordinary current-memory \
                   snapshot exists. A source-bound snapshot remains available, \
                   but it does not demonstrate or repair Librarian selection."
                else
                  "Librarian runs failed and no ordinary or source-bound \
                   current-memory snapshot exists; recall has no stored \
                   snapshot at this observation.")
         ])
    @
    if vision_ingest_errors <= 0 then []
    else
      [ mk_alert ~code:"vision_ingest_errors"
          ~severity:Keeper_memory_health_totals.Alert_warn
          ~target:"vision_ingest_errors" ~label:"Vision"
          ~message:
            (Printf.sprintf
               "Image ingestion failed %d times; those images reached the \
                keeper as text placeholders. Reasons: %s."
               vision_ingest_errors
               (String.concat ", "
                  (List.map
                     (fun r -> Printf.sprintf "%s x%d" r.ver_reason r.ver_count)
                     vision_reasons)))
      ]
  in
  let age_bins =
    Option.map
      (fun timestamps ->
        let counts = Keeper_memory_age_bins.of_first_seen ~now timestamps in
        List.map (Keeper_memory_age_bins.count counts) Keeper_memory_age_bins.bins)
      first_seen
  in
  let writer_val = writer keeper_id in
  { mhr_keeper_id = keeper_id
  ; mhr_revision = revision
  ; mhr_updated_at = updated_at
  ; mhr_facts = facts
  ; mhr_observed_facts = observed_facts
  ; mhr_derived_facts = derived_facts
  ; mhr_support_invalidations = support_invalidations
  ; mhr_snapshot_bytes = snapshot_bytes
  ; mhr_added = added
  ; mhr_removed = removed
  ; mhr_snapshot_present = snapshot_present
  ; mhr_age_bins = age_bins
  ; mhr_facts_by_hour =
      Keeper_memory_journal_outcome.within ~now journal.facts_by_hour
  ; mhr_changes_since_start = empty_changes_since_start
  ; mhr_writer_kind = writer_kind_of_json writer_val
  ; mhr_writer_json = Yojson.Safe.to_string writer_val
  ; mhr_librarian_failures = librarian_failures
  ; mhr_vision_ingest_errors = vision_ingest_errors
  ; mhr_vision_ingest_error_reasons = vision_reasons
  ; mhr_read_error = read_error
  ; mhr_source_revision = source_revision
  ; mhr_source_facts = source_facts
  ; mhr_source_invalidations = source_invalidations
  ; mhr_source_snapshot_bytes = source_snapshot_bytes
  ; mhr_source_snapshot_present = source_snapshot_present
  ; mhr_source_read_error = source_read_error
  ; mhr_alerts = alerts
  }

let read_keeper_memory_health ~(auth : authorized) ~keeper :
    (memory_health_view, Gql_field_error.t) result =
  let* reads_keeper = require_reads_keeper auth in
  let base_path = auth.config.Workspace.base_path in
  match Option.map String.trim keeper with
  | Some "" -> Error (Gql_field_error.Failed "keeper is empty")
  | Some k -> (
      if not (reads_keeper k) then
        Error
          (Gql_field_error.Forbidden
             "caller is not authorized for this Keeper")
      else
        match Atomic.get server_memory_health_reader_ref with
        | Some reader -> (
            (* Runs directly on the caller's fiber so [Pool_work] / [Dashboard_cache]
               never touch the main-domain switch from a worker domain. *)
            let json = reader.read_row ~base_path ~keeper:k in
            match decode_server_row_json json with
            | Error detail ->
                Error
                  (Gql_field_error.Failed
                     ("keeper memory health row decode failed: " ^ detail))
            | Ok (schema, generated_at, row_opt) ->
                let rows =
                  match row_opt with None -> [] | Some r -> [ r ]
                in
                let totals =
                  Keeper_memory_health_totals.of_rows
                    (List.map totals_row_of_view rows)
                in
                Ok
                  { mh_schema = schema
                  ; mh_generated_at = generated_at
                  ; mh_keepers = rows
                  ; mh_keeper = row_opt
                  ; mh_totals = totals
                  })
        | None ->
            let generated_at, row_opt =
              Domain_pool_ref.submit_io_or_inline
                ~name:"Graphql_logs_and_keeper_memory.keeperMemoryHealth.row"
                (fun () ->
                  let now = Time_compat.now () in
                  let binding = Keeper_memory_writers.binding ~base_path in
                  let keepers_dir = binding.keepers_dir in
                  let row_opt =
                    if
                      List.exists (String.equal k)
                        (health_keeper_ids ~keepers_dir)
                    then
                      let writer =
                        Keeper_memory_writer_health.keeper_rows_for_binding
                          ~config:auth.config binding
                      in
                      Some (compute_standalone_row ~now ~keepers_dir ~writer k)
                    else None
                  in
                  (now, row_opt))
            in
            let rows = match row_opt with None -> [] | Some r -> [ r ] in
            let totals =
              Keeper_memory_health_totals.of_rows
                (List.map totals_row_of_view rows)
            in
            Ok
              { mh_schema = memory_health_schema
              ; mh_generated_at = generated_at
              ; mh_keepers = rows
              ; mh_keeper = row_opt
              ; mh_totals = totals
              })
  | None -> (
      match Atomic.get server_memory_health_reader_ref with
      | Some reader -> (
          (* Runs directly on the caller's fiber so [Dashboard_cache] stale-while-revalidate
             may safely schedule on the root switch without crossing domains. *)
          let json = reader.read_fleet ~base_path in
          match decode_server_fleet_json json with
          | Error detail ->
              Error
                (Gql_field_error.Failed
                   ("keeper memory health fleet decode failed: " ^ detail))
          | Ok (schema, generated_at, all_rows) ->
              let visible_rows =
                List.filter (fun r -> reads_keeper r.mhr_keeper_id) all_rows
              in
              let totals =
                Keeper_memory_health_totals.of_rows
                  (List.map totals_row_of_view visible_rows)
              in
              Ok
                { mh_schema = schema
                ; mh_generated_at = generated_at
                ; mh_keepers = visible_rows
                ; mh_keeper = None
                ; mh_totals = totals
                })
      | None ->
          let generated_at, visible_rows =
            Domain_pool_ref.submit_io_or_inline
              ~name:"Graphql_logs_and_keeper_memory.keeperMemoryHealth.fleet"
              (fun () ->
                let now = Time_compat.now () in
                let binding = Keeper_memory_writers.binding ~base_path in
                let keepers_dir = binding.keepers_dir in
                let writer =
                  Keeper_memory_writer_health.keeper_rows_for_binding
                    ~config:auth.config binding
                in
                let rows =
                  health_keeper_ids ~keepers_dir
                  |> List.filter reads_keeper
                  |> List.map (compute_standalone_row ~now ~keepers_dir ~writer)
                  |> List.sort (fun left right ->
                         compare
                           (right.mhr_snapshot_bytes
                            + right.mhr_source_snapshot_bytes)
                           (left.mhr_snapshot_bytes
                            + left.mhr_source_snapshot_bytes))
                in
                (now, rows))
          in
          let totals =
            Keeper_memory_health_totals.of_rows
              (List.map totals_row_of_view visible_rows)
          in
          Ok
            { mh_schema = memory_health_schema
            ; mh_generated_at = generated_at
            ; mh_keepers = visible_rows
            ; mh_keeper = None
            ; mh_totals = totals
            })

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
        [ Schema.enum_value "SELECTORS_MATCH" ~value:Ska_selectors_match
        ; Schema.enum_value "SELECTORS_DIFFER" ~value:Ska_selectors_differ
        ; Schema.enum_value "SELECTORS_UNAVAILABLE"
            ~value:Ska_selectors_unavailable
        ]
  in
  let sandbox_log_instance_typ =
    Schema.obj "KeeperSandboxLogInstance"
      ~fields:
        [ Schema.field "instanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : sandbox_log_instance) -> i.sli_instance_id)
        ; Schema.field "instanceName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : sandbox_log_instance) -> i.sli_instance_name)
        ; Schema.field "running"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (i : sandbox_log_instance) -> i.sli_running)
        ; Schema.field "stdout"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : sandbox_log_instance) -> i.sli_stdout)
        ; Schema.field "stderr"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : sandbox_log_instance) -> i.sli_stderr)
        ; Schema.field "error"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (i : sandbox_log_instance) -> i.sli_error)
        ]
  in
  let sandbox_logs_snapshot_typ =
    Schema.obj "KeeperSandboxLogsSnapshot"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_keeper)
        ; Schema.field "backend"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_backend)
        ; Schema.field "state"
            ~typ:(Schema.non_null sandbox_logs_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_state)
        ; Schema.field "reason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_reason)
        ; Schema.field "reasonCode"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_reason_code)
        ; Schema.field "kataHostEnvironmentAlignment"
            ~typ:sandbox_kata_alignment_enum
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_kata_alignment)
        ; Schema.field "tail"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_tail)
        ; Schema.field "instances"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null sandbox_log_instance_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : sandbox_logs_snapshot) -> s.sl_instances)
        ]
  in
  let sandbox_logs_not_found_typ =
    Schema.obj "KeeperSandboxLogsNotFound"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : sandbox_logs_failure) -> f.slf_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : sandbox_logs_failure) -> f.slf_message)
        ]
  in
  let sandbox_logs_meta_read_failed_typ =
    Schema.obj "KeeperSandboxLogsMetaReadFailed"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : sandbox_logs_failure) -> f.slf_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : sandbox_logs_failure) -> f.slf_message)
        ]
  in
  let sandbox_logs_backend_failed_typ =
    Schema.obj "KeeperSandboxLogsBackendFailed"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : sandbox_logs_failure) -> f.slf_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : sandbox_logs_failure) -> f.slf_message)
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
        [ Schema.enum_value "AVAILABLE" ~value:Shs_available
        ; Schema.enum_value "PARTIAL" ~value:Shs_partial
        ; Schema.enum_value "ABSENT" ~value:Shs_absent
        ; Schema.enum_value "UNAVAILABLE" ~value:Shs_unavailable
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
            ~resolve:(fun _ (t : search_turn_occurrence) ->
              Ids.Turn_ref.to_string t.sto_turn_ref)
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : search_turn_occurrence) -> t.sto_recorded_at)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : search_turn_occurrence) -> t.sto_count)
        ]
  in
  let memory_fact_events_typ =
    Schema.obj "KeeperMemoryFactEvents"
      ~fields:
        [ Schema.field "searchTurns"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_search_turn_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : memory_fact_events_view) -> e.mfe_search_turns)
        ; Schema.field "retrievedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : memory_fact_events_view) ->
              e.mfe_summary.retrieved_count)
        ; Schema.field "retrievedDistinctDays"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : memory_fact_events_view) ->
              e.mfe_summary.retrieved_distinct_days)
        ; Schema.field "lastRetrievedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (e : memory_fact_events_view) ->
              e.mfe_summary.last_retrieved_at)
        ; Schema.field "retractedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : memory_fact_events_view) ->
              e.mfe_summary.retracted_count)
        ; Schema.field "revisedFrom"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : memory_fact_events_view) ->
              e.mfe_summary.revised_from)
        ]
  in
  let memory_ordinary_fact_typ =
    Schema.obj "KeeperMemoryOrdinaryFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) -> f.mof_memory_id)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) -> f.mof_fact.claim)
        ; Schema.field "category"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) ->
              Keeper_memory_os_types.category_to_string f.mof_fact.category)
        ; Schema.field "origin"
            ~typ:(Schema.non_null memory_fact_origin_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) ->
              f.mof_fact.origin.kind)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) ->
              f.mof_fact.first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) ->
              f.mof_fact.last_seen)
        ; Schema.field "basis"
            ~typ:(Schema.non_null memory_fact_basis_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) ->
              inject_basis f.mof_fact.basis)
        ; Schema.field "mergedFrom"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) -> f.mof_merged_from)
        ; Schema.field "events"
            ~typ:(Schema.non_null memory_fact_events_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : memory_ordinary_fact_view) -> f.mof_events)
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
            ~resolve:(fun _ (_ : memory_ordinary_present_view) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : memory_ordinary_present_view) -> p.mop_revision)
        ; Schema.field "snapshotSha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : memory_ordinary_present_view) ->
              p.mop_snapshot_sha256)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : memory_ordinary_present_view) ->
              p.mop_updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_ordinary_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : memory_ordinary_present_view) -> p.mop_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_support_invalidation_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : memory_ordinary_present_view) ->
              p.mop_support_invalidations)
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
              f.source.sha256)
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
            ~resolve:(fun _ (c : search_history_coverage) -> c.shc_source)
        ; Schema.field "scope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : search_history_coverage) -> c.shc_scope)
        ; Schema.field "status"
            ~typ:(Schema.non_null search_history_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (c : search_history_coverage) -> c.shc_status)
        ; Schema.field "unreadableRows"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : search_history_coverage) ->
              c.shc_unreadable_rows)
        ; Schema.field "unlinkedSearches"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : search_history_coverage) ->
              c.shc_unlinked_searches)
        ]
  in
  let memory_facts_typ =
    Schema.obj "KeeperMemoryFacts"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) -> v.mf_keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) -> v.mf_dashboard_surface)
        ; Schema.field "ordinary"
            ~typ:(Schema.non_null ordinary_branch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) ->
              match v.mf_ordinary with
              | Mob_absent -> mob_as_absent ()
              | Mob_present p -> mob_as_present p
              | Mob_read_error msg -> mob_as_read_error msg)
        ; Schema.field "sourceBound"
            ~typ:(Schema.non_null source_bound_branch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) ->
              match v.mf_source_bound with
              | Msb_absent -> msb_as_absent ()
              | Msb_present p -> msb_as_present p
              | Msb_read_error msg -> msb_as_read_error msg)
        ; Schema.field "searchHistory"
            ~typ:(Schema.non_null search_history_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) -> v.mf_search_history)
        ; Schema.field "eventsUnreadableLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) ->
              v.mf_events_unreadable_lines)
        ; Schema.field "eventsReadError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_facts_view) -> v.mf_events_read_error)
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
            ~resolve:(fun _ (d : journal_dropped_fact) -> d.jdf_memory_id)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : journal_dropped_fact) -> d.jdf_reason)
        ]
  in
  let journal_committed_entry_typ =
    Schema.obj "KeeperMemoryJournalCommittedEntry"
      ~fields:
        [ Schema.field "structuralId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_committed_entry) -> e.jce_structural_id)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : journal_committed_entry) -> true)
        ; Schema.field "outcome"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : journal_committed_entry) -> "committed")
        ; Schema.field "recordedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_committed_entry) -> e.jce_recorded_at)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_committed_entry) -> e.jce_revision)
        ; Schema.field "source"
            ~typ:(Schema.non_null memory_update_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_committed_entry) -> e.jce_source)
        ; Schema.field "change"
            ~typ:(Schema.non_null journal_change_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_committed_entry) -> e.jce_change)
        ; Schema.field "dropped"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_dropped_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_committed_entry) -> e.jce_dropped)
        ]
  in
  let journal_undecodable_entry_typ =
    Schema.obj "KeeperMemoryJournalUndecodableEntry"
      ~fields:
        [ Schema.field "structuralId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_undecodable_entry) ->
              e.jue_structural_id)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : journal_undecodable_entry) -> false)
        ; Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_undecodable_entry) -> e.jue_error)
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
            ~resolve:(fun _ (s : journal_snapshot_view) -> s.jsv_keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : journal_snapshot_view) ->
              s.jsv_dashboard_surface)
        ; Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : journal_snapshot_view) -> s.jsv_returned)
        ; Schema.field "undecodableLines"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : journal_snapshot_view) ->
              s.jsv_undecodable_lines)
        ; Schema.field "entries"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null journal_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : journal_snapshot_view) ->
              List.map
                (function
                  | Je_committed e -> je_as_committed e
                  | Je_undecodable e -> je_as_undecodable e)
                s.jsv_entries)
        ; Schema.field "activity"
            ~typ:memory_activity_typ
            ~args:Arg.[]
            ~resolve:(fun _ (s : journal_snapshot_view) -> s.jsv_activity)
        ]
  in
  let journal_read_error_typ =
    Schema.obj "KeeperMemoryJournalReadError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_read_error_view) -> e.jre_keeper)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : journal_read_error_view) -> e.jre_read_error)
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
            ~resolve:(fun _ (c : compaction_stats_view) -> c.cs_present)
        ; Schema.field "epochCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) -> c.cs_epoch_count)
        ; Schema.field "archivedTurnsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) ->
              c.cs_archived_turns_count)
        ; Schema.field "anchorBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) -> c.cs_anchor_bytes)
        ; Schema.field "latestEpochId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) -> c.cs_latest_epoch_id)
        ; Schema.field "coversThroughTurn"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) ->
              c.cs_covers_through_turn)
        ; Schema.field "archivedEpochsThrough"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) ->
              c.cs_archived_epochs_through)
        ; Schema.field "observationsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) ->
              c.cs_observations_count)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : compaction_stats_view) -> c.cs_read_error)
        ]
  in
  let canonical_turns_stats_typ =
    Schema.obj "KeeperMemoryCanonicalTurnsStats"
      ~fields:
        [ Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) -> c.cts_present)
        ; Schema.field "turnCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) -> c.cts_turn_count)
        ; Schema.field "latestTurnId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_latest_turn_id)
        ; Schema.field "latestRuntimeKind"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_latest_runtime_kind)
        ; Schema.field "latestRuntimeId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_latest_runtime_id)
        ; Schema.field "latestCreatedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_latest_created_at)
        ; Schema.field "compactionWatermarkSeq"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_compaction_watermark_seq)
        ; Schema.field "compactionWatermarkEpoch"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_compaction_watermark_epoch)
        ; Schema.field "historyResetsCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_history_resets_count)
        ; Schema.field "latestResetAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) ->
              c.cts_latest_reset_at)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : canonical_turns_stats_view) -> c.cts_read_error)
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
    Schema.obj "KeeperMemoryLibrarianMolt"
      ~fields:
        [ Schema.field "writerKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : librarian_molt_view) -> m.lm_writer_kind)
        ; Schema.field "writerState"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (m : librarian_molt_view) -> m.lm_writer_state)
        ; Schema.field "pendingMoltJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (m : librarian_molt_view) -> m.lm_pending_molt_json)
        ; Schema.field "pendingMoltCategories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (m : librarian_molt_view) ->
              m.lm_pending_molt_categories)
        ; Schema.field "availableActs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (m : librarian_molt_view) -> m.lm_available_acts)
        ]
  in
  let memory_os_internals_typ =
    Schema.obj "KeeperMemoryOsInternals"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_os_internals_view) -> v.moi_keeper)
        ; Schema.field "dashboardSurface"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_os_internals_view) ->
              v.moi_dashboard_surface)
        ; Schema.field "compaction"
            ~typ:(Schema.non_null compaction_stats_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_os_internals_view) -> v.moi_compaction)
        ; Schema.field "canonicalTurns"
            ~typ:(Schema.non_null canonical_turns_stats_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_os_internals_view) ->
              v.moi_canonical_turns)
        ; Schema.field "memoryDigest"
            ~typ:(Schema.non_null memory_digest_meta_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_os_internals_view) ->
              v.moi_memory_digest)
        ; Schema.field "librarianMolt"
            ~typ:(Schema.non_null librarian_molt_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_os_internals_view) ->
              v.moi_librarian_molt)
        ]
  in
  (* --- Keeper Personal Memory types --- *)
  let personal_memory_account_typ =
    Schema.obj "KeeperPersonalMemoryAccount"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : personal_memory_account_view) -> a.pma_kind)
        ; Schema.field "version"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (a : personal_memory_account_view) -> a.pma_version)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : personal_memory_account_view) -> a.pma_user_id)
        ]
  in
  let personal_memory_conversation_typ =
    Schema.obj "KeeperPersonalMemoryConversation"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : personal_memory_conversation_view) ->
              c.pmc_kind)
        ; Schema.field "guildId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : personal_memory_conversation_view) ->
              c.pmc_guild_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : personal_memory_conversation_view) ->
              c.pmc_channel_id)
        ]
  in
  let personal_memory_fact_typ =
    Schema.obj "KeeperPersonalMemoryFact"
      ~fields:
        [ Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) -> f.pmf_memory_id)
        ; Schema.field "account"
            ~typ:(Schema.non_null personal_memory_account_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) -> f.pmf_account)
        ; Schema.field "accountName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) ->
              f.pmf_account_name)
        ; Schema.field "conversation"
            ~typ:(Schema.non_null personal_memory_conversation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) ->
              f.pmf_conversation)
        ; Schema.field "serverName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) ->
              f.pmf_server_name)
        ; Schema.field "channelName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) ->
              f.pmf_channel_name)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) -> f.pmf_claim)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) -> f.pmf_first_seen)
        ; Schema.field "lastSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) -> f.pmf_last_seen)
        ; Schema.field "evidenceMessageIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : personal_memory_fact_view) ->
              f.pmf_evidence_message_ids)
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
            ~resolve:(fun _ (p : personal_memory_present_view) -> p.pmp_keeper)
        ; Schema.field "present"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : personal_memory_present_view) -> true)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : personal_memory_present_view) -> p.pmp_revision)
        ; Schema.field "facts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null personal_memory_fact_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : personal_memory_present_view) -> p.pmp_facts)
        ]
  in
  let personal_memory_read_error_typ =
    Schema.obj "KeeperPersonalMemoryReadError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : personal_memory_read_error_view) ->
              e.pmre_keeper)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : personal_memory_read_error_view) ->
              e.pmre_read_error)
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
  let pass_changes_typ =
    Schema.obj "KeeperMemoryPassChanges"
      ~fields:
        [ Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pass_changes_view) -> p.pc_added)
        ; Schema.field "absorbed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pass_changes_view) -> p.pc_absorbed)
        ; Schema.field "superseded"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pass_changes_view) -> p.pc_superseded)
        ; Schema.field "dropped"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pass_changes_view) -> p.pc_dropped)
        ]
  in
  let changes_since_start_typ =
    Schema.obj "KeeperMemoryChangesSinceStart"
      ~fields:
        [ Schema.field "admission"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) -> c.css_admission)
        ; Schema.field "durable"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) -> c.css_durable)
        ; Schema.field "continuity"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) -> c.css_continuity)
        ; Schema.field "cleanup"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) -> c.css_cleanup)
        ; Schema.field "keeperWrite"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) -> c.css_keeper_write)
        ; Schema.field "keeperDelete"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) ->
              c.css_keeper_delete)
        ; Schema.field "operatorDelete"
            ~typ:(Schema.non_null pass_changes_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : changes_since_start_view) ->
              c.css_operator_delete)
        ]
  in
  let vision_error_reason_typ =
    Schema.obj "KeeperMemoryVisionErrorReason"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : vision_error_reason_view) -> r.ver_reason)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : vision_error_reason_view) -> r.ver_count)
        ]
  in
  let memory_health_alert_typ =
    Schema.obj "KeeperMemoryHealthAlert"
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : memory_health_alert_view) -> a.mha_code)
        ; Schema.field "severity"
            ~typ:(Schema.non_null alert_severity_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (a : memory_health_alert_view) -> a.mha_severity)
        ; Schema.field "target"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : memory_health_alert_view) -> a.mha_target)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : memory_health_alert_view) -> a.mha_label)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : memory_health_alert_view) -> a.mha_message)
        ]
  in
  let memory_health_row_typ =
    Schema.obj "KeeperMemoryHealthRow"
      ~fields:
        [ Schema.field "keeperId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_keeper_id)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_revision)
        ; Schema.field "updatedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_updated_at)
        ; Schema.field "facts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_facts)
        ; Schema.field "observedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_observed_facts)
        ; Schema.field "derivedFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_derived_facts)
        ; Schema.field "supportInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_support_invalidations)
        ; Schema.field "snapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_snapshot_bytes)
        ; Schema.field "added"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_added)
        ; Schema.field "removed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_removed)
        ; Schema.field "snapshotPresent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_snapshot_present)
        ; Schema.field "ageBins"
            ~typ:(Schema.list (Schema.non_null Schema.int))
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_age_bins)
        ; Schema.field "factsByHour"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null facts_at_hour_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_facts_by_hour)
        ; Schema.field "changesSinceStart"
            ~typ:(Schema.non_null changes_since_start_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_changes_since_start)
        ; Schema.field "writerKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_writer_kind)
        ; Schema.field "writerJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_writer_json)
        ; Schema.field "librarianFailures"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_librarian_failures)
        ; Schema.field "visionIngestErrors"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_vision_ingest_errors)
        ; Schema.field "visionIngestErrorReasons"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null vision_error_reason_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_vision_ingest_error_reasons)
        ; Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_read_error)
        ; Schema.field "sourceRevision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_source_revision)
        ; Schema.field "sourceFacts"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_source_facts)
        ; Schema.field "sourceInvalidations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_source_invalidations)
        ; Schema.field "sourceSnapshotBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_source_snapshot_bytes)
        ; Schema.field "sourceSnapshotPresent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_source_snapshot_present)
        ; Schema.field "sourceReadError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) ->
              r.mhr_source_read_error)
        ; Schema.field "alerts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_health_alert_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : memory_health_row_view) -> r.mhr_alerts)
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
            ~resolve:(fun _ (v : memory_health_view) -> v.mh_schema)
        ; Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_view) -> v.mh_generated_at)
        ; Schema.field "keepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_health_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_view) -> v.mh_keepers)
        ; Schema.field "keeper"
            ~typ:memory_health_row_typ
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_view) -> v.mh_keeper)
        ; Schema.field "totals"
            ~typ:(Schema.non_null memory_health_totals_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_view) -> v.mh_totals)
        ; Schema.field "alertSummary"
            ~typ:(Schema.non_null memory_health_alert_summary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (v : memory_health_view) -> v.mh_totals)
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
        let* outcome = read_keeper_sandbox_logs ~auth ~keeper ~tail in
        match outcome with
        | Slr_snapshot snap -> Ok (slr_as_snapshot snap)
        | Slr_not_found nf -> Ok (slr_as_not_found nf)
        | Slr_meta_read_failed mrf -> Ok (slr_as_meta_read_failed mrf)
        | Slr_backend_failed bf -> Ok (slr_as_backend_failed bf))
  ; Schema.io_field "keeperMemoryFacts"
      ~typ:(Schema.non_null memory_facts_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryFacts"
        in
        let* () = require_readable_keeper auth keeper in
        let view =
          Domain_pool_ref.submit_io_or_inline
            ~name:"Graphql_logs_and_keeper_memory.keeperMemoryFacts" (fun () ->
              read_keeper_memory_facts_inline ~config:auth.config ~keeper)
        in
        Ok view)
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
        let include_activity = Option.value ~default:false include_activity in
        match
          read_keeper_memory_journal ~config:auth.config ~keeper ~limit
            ~include_activity
        with
        | Jr_snapshot snap -> Ok (jr_as_snapshot snap)
        | Jr_read_error err -> Ok (jr_as_read_error err))
  ; Schema.io_field "keeperMemoryOsInternals"
      ~typ:(Schema.non_null memory_os_internals_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperMemoryOsInternals"
        in
        let* () = require_readable_keeper auth keeper in
        Ok (read_keeper_memory_os_internals ~config:auth.config ~keeper))
  ; Schema.io_field "keeperPersonalMemory"
      ~typ:(Schema.non_null personal_memory_result_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperPersonalMemory"
        in
        let* () = require_readable_keeper auth keeper in
        match read_keeper_personal_memory ~auth ~keeper with
        | Pmr_absent k -> Ok (pmr_as_absent k)
        | Pmr_present p -> Ok (pmr_as_present p)
        | Pmr_read_error e -> Ok (pmr_as_read_error e))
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
  let with_server_memory_health_reader reader f =
    let prev = Atomic.exchange server_memory_health_reader_ref reader in
    Fun.protect
      ~finally:(fun () -> Atomic.set server_memory_health_reader_ref prev)
      f

  let with_sandbox_logs_reader reader f =
    let prev = Atomic.exchange sandbox_logs_reader_ref reader in
    Fun.protect
      ~finally:(fun () -> Atomic.set sandbox_logs_reader_ref prev)
      f
end
