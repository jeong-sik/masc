(** What Keepers wrote in a registered repository, read back from the durable
    tool-call log, and the workspace status read. *)

module Http = Http_server_eio

let base_path_of_state state = (Mcp_server.workspace_config state).base_path

let json_error ?code message =
  Server_refusal.json ?code ~fields:[ "ok", `Bool false ] message
;;

let json_ok data = `Assoc [ "ok", `Bool true; "data", data ]

(* A read parses every tool-call row in the day files its window touches, so
   its cost is a straight line in days: measured over the rows of
   2026-08-22..24, one Keeper's changes took 4.4s over 24h, 8.3s over 48h and
   11.0s over 72h. Three days is what an operator can wait for. *)
let default_window_hours = 24.0
let max_window_hours = 72.0

let file_activity_window_hours uri =
  match Uri.get_query_param uri "window_hours" with
  | None -> Ok default_window_hours
  | Some raw -> (
      match float_of_string_opt (String.trim raw) with
      | Some hours when hours > 0. ->
        Ok (Float.min hours max_window_hours)
      | Some _ | None ->
        Error (Printf.sprintf "window_hours must be a positive number: %s" raw))

let required_query_param uri name =
  match Uri.get_query_param uri name with
  | Some raw when String.trim raw <> "" -> Ok (String.trim raw)
  | Some _ | None -> Error (Printf.sprintf "%s is required" name)

let optional_query_param uri name =
  match Uri.get_query_param uri name with
  | Some raw when String.trim raw <> "" -> Some (String.trim raw)
  | Some _ | None -> None

let canonical_path path =
  try Unix.realpath path with
  | Unix.Unix_error _ -> path

let find_registered_repository ~base_path ~repo_id =
  match Repo_store.load_all ~base_path with
  | Error detail -> Error (`Unavailable detail)
  | Ok (catalog : Repo_store.catalog) -> (
      let matches =
        match repo_id with
        | Some repo_id ->
          List.filter
            (fun (repository : Repo_manager_types.repository) ->
              String.equal repository.id repo_id)
            catalog.repositories
        | None ->
          let project_path = canonical_path base_path in
          List.filter
            (fun (repository : Repo_manager_types.repository) ->
              String.equal
                (canonical_path (Repo_store.local_path ~base_path repository))
                project_path)
            catalog.repositories
      in
      let may_be_the_one (row : Repo_store.unreadable_row) =
        match repo_id with
        | Some repo_id -> String.equal row.row_id repo_id
        | None -> true
      in
      match matches, List.find_opt may_be_the_one catalog.unreadable with
      | [], Some row -> Error (`Unavailable row.reason)
      | [], None ->
        Error
          (`Not_found
            (match repo_id with
             | Some repo_id -> "repository is not registered: " ^ repo_id
             | None ->
               "the project base path is not a registered repository checkout"))
      | _ :: _ :: _, _ ->
        Error
          (`Ambiguous
            (match repo_id with
             | Some repo_id ->
               "more than one registered repository uses id " ^ repo_id
             | None ->
               "more than one registered repository resolves to the project base path"))
      | [ repository ], _ -> Ok repository)

(* File activity keys rows by codebase as well as repository, so it also needs
   the remote's canonical form. Repository activity filters by the exact
   repository ID alone and uses [find_registered_repository] directly. *)
let resolve_file_activity_repository ~base_path ~repo_id =
  match find_registered_repository ~base_path ~repo_id with
  | Error (`Unavailable _ | `Not_found _ | `Ambiguous _ as error) -> Error error
  | Ok (repository : Repo_manager_types.repository) -> (
      match Agent_observation.canonical_url_of_remote (repository.url :> string) with
      | Some codebase -> Ok (repository, codebase)
      | None ->
        Error
          (`No_codebase
            (Printf.sprintf
               "repository %s has no canonical codebase"
               repository.id)))

let file_activity_json ~codebase ~repo_id ~file_path ~window_hours =
  let tally = Keeper_tool_call_log.file_change_tally ~window_hours () in
  let changes =
    Keeper_tool_call_file_change.for_repo_file
      ~repo_id ~codebase:(Some codebase) ~relative_path:file_path tally.changes
  in
  let incomplete =
    Keeper_tool_call_file_change.unreadable_for_repo_file
      ~repo_id ~codebase:(Some codebase) ~relative_path:file_path tally.unreadable_rows
  in
  let count_reason reason =
    List.fold_left
      (fun total row -> if row.Keeper_tool_call_file_change.ur_reason = reason then total + 1 else total)
      0
  in
  let incomplete_over_budget = count_reason Keeper_tool_call_file_change.Input_exceeded_log_budget incomplete in
  let incomplete_malformed =
    List.fold_left
      (fun total row ->
        match row.Keeper_tool_call_file_change.ur_reason with
        | Keeper_tool_call_file_change.Malformed _ -> total + 1
        | Keeper_tool_call_file_change.Input_exceeded_log_budget -> total)
      0 incomplete
  in
  let unattributed =
    List.filter
      (fun row -> Option.is_none row.Keeper_tool_call_file_change.ur_location)
      tally.unreadable_rows
  in
  let unattributed_over_budget =
    count_reason Keeper_tool_call_file_change.Input_exceeded_log_budget unattributed
  in
  let unattributed_malformed =
    List.length unattributed - unattributed_over_budget
  in
  `Assoc
    [ "schema", `String "masc.ide.file_activity.v1"
    ; "codebase", `String codebase
    ; "repo_id", `String repo_id
    ; "file_path", `String file_path
    ; "window_hours", `Float window_hours
      (* Same source as the keeper route: the tally already partitions what
         was read. *)
    ; "calls_in_window", `Int (Keeper_tool_call_file_change.rows_counted tally)
    ; "changes", `List (List.map Keeper_tool_call_file_change.to_json changes)
    ; "incomplete_over_budget", `Int incomplete_over_budget
    ; "incomplete_malformed", `Int incomplete_malformed
    (* These rows lost even their independent action-radius target. Keep the
       counts explicitly fleet-wide; do not imply that they belong to this
       file or silently omit them. *)
    ; "unattributed_over_budget", `Int unattributed_over_budget
    ; "unattributed_malformed", `Int unattributed_malformed
    ]
;;

(* A write belongs to the repository by its recorded attribution, joined on
   the catalog URL's canonical form, or, for a row attributed nowhere, by its
   [repos/<id>/] path (#57318). *)
let repository_activity_json ~repo_id ~codebase ~window_hours =
  (* The fleet tally advances its shared ledger cursor once, independent of
     roster size or assignment. No keeper-specific scan or row cap. *)
  let tally = Keeper_tool_call_log.file_change_tally ~window_hours () in
  let changes = Keeper_tool_call_file_change.in_repository ~repo_id ~codebase tally.changes in
  let incomplete =
    List.length
      (Keeper_tool_call_file_change.unreadable_in_repository ~repo_id ~codebase
         tally.unreadable_rows)
  in
  let unattributed =
    List.length
      (List.filter
         (fun (row : Keeper_tool_call_file_change.unreadable_row) ->
           Option.is_none row.ur_location && Option.is_none row.ur_address)
         tally.unreadable_rows)
  in
  `Assoc ["repo_id", `String repo_id; "window_hours", `Float window_hours;
          "changes", `List (List.map Keeper_tool_call_file_change.to_json changes);
          "incomplete", `Int incomplete; "unattributed", `Int unattributed]
;;

let status_http_cache_mu = Stdlib.Mutex.create ()
let status_http_cache : (string * float, Server_cached_read_http.prepared_http) Hashtbl.t =
  Hashtbl.create 4
let status_http_cache_max = 16

let status_http_prepared ~project ~tempo_interval_s =
  let key = project, tempo_interval_s in
  match
    Stdlib.Mutex.protect status_http_cache_mu (fun () ->
      Hashtbl.find_opt status_http_cache key)
  with
  | Some prepared -> prepared
  | None ->
    let json =
      json_ok
        (`Assoc
          [ "project", `String project
          ; "tempo_interval_s", `Float tempo_interval_s
          ])
    in
    let prepared = Server_cached_read_http.prepare_json json in
    Stdlib.Mutex.protect status_http_cache_mu (fun () ->
      if Hashtbl.length status_http_cache >= status_http_cache_max
         && not (Hashtbl.mem status_http_cache key)
      then Hashtbl.clear status_http_cache;
      Hashtbl.replace status_http_cache key prepared);
    prepared
;;

let add_routes router =
  router
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/status" (fun state request reqd ->
         let config = Mcp_server.workspace_config state in
         let workspace_state = Workspace.read_state config in
         let tempo = Tempo.get_tempo () in
         let prepared =
           status_http_prepared ~project:workspace_state.project
             ~tempo_interval_s:tempo.current_interval_s
         in
         Server_cached_read_http.respond_prepared ~request reqd prepared)
  (* Exact before/after content has the same admin gate as file activity. *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/ide/repository-activity" (fun state _agent_name request reqd ->
        let uri = Uri.of_string request.target in
        match required_query_param uri "repo_id", file_activity_window_hours uri with
        | Error detail, _ | _, Error detail ->
          Http.Response.json_value ~status:`Bad_request ~request (json_error detail) reqd
        | Ok repo_id, Ok window_hours ->
          match find_registered_repository ~base_path:(base_path_of_state state) ~repo_id:(Some repo_id) with
          | Error (`Unavailable detail) ->
            Http.Response.json_value ~status:`Service_unavailable ~request (json_error detail) reqd
          | Error (`Not_found detail) ->
            Http.Response.json_value ~status:`Not_found ~request (json_error detail) reqd
          | Error (`Ambiguous detail) ->
            Http.Response.json_value ~status:`Conflict ~request (json_error detail) reqd
          | Ok (repository : Repo_manager_types.repository) ->
            let codebase = Agent_observation.canonical_url_of_remote (repository.url :> string) in
            let data = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              repository_activity_json ~repo_id ~codebase ~window_hours) in
            Http.Response.json_value ~compress:true ~request (json_ok data) reqd)
  (* Every row carries the exact text a Keeper wrote (before and after
     strings, whole file bodies), fleet-wide over the window, so the read
     needs [CanAdmin]. *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/ide/file-activity" (fun state _agent_name request reqd ->
        let uri = Uri.of_string request.target in
        match required_query_param uri "file_path", file_activity_window_hours uri with
        | Error detail, _ | _, Error detail ->
          Http.Response.json_value
            ~status:`Bad_request ~request (json_error detail) reqd
        | Ok file_path, Ok window_hours ->
          let base_path = base_path_of_state state in
          let requested_repo_id = optional_query_param uri "repo_id" in
          (match
             resolve_file_activity_repository ~base_path
               ~repo_id:requested_repo_id
           with
              | Error (`Unavailable detail) ->
                Http.Response.json_value
                  ~status:`Internal_server_error ~request
                  (json_error
                     ~code:Server_refusal.Code.(Repository Repository_catalog_unavailable)
                     detail)
                  reqd
              | Error (`Not_found detail) ->
                Http.Response.json_value
                  ~status:`Not_found ~request
                  (json_error
                     ~code:Server_refusal.Code.(Repository Repository_not_found)
                     detail)
                  reqd
              | Error (`Ambiguous detail) ->
                Http.Response.json_value
                  ~status:`Conflict ~request
                  (json_error
                     ~code:Server_refusal.Code.(Repository Repository_ambiguous)
                     detail)
                  reqd
              | Error (`No_codebase detail) ->
                Http.Response.json_value
                  ~status:`Bad_request ~request
                  (json_error
                     ~code:Server_refusal.Code.(Repository Repository_has_no_codebase)
                     detail)
                  reqd
              | Ok (repository, codebase) ->
                let repo_id = repository.Repo_manager_types.id in
                (match Agent_observation.Code_address.v ~codebase ~path:file_path with
                 | Error invalid ->
                   Http.Response.json_value
                     ~status:`Bad_request ~request
                     (json_error
                        ~code:Server_refusal.Code.(Ide Invalid_file_path)
                        (Agent_observation.Code_address.invalid_to_string invalid))
                     reqd
                 | Ok _ ->
                   Http.Response.json_value_of_work ~request
                     (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                        `OK, json_ok (file_activity_json ~codebase ~repo_id ~file_path ~window_hours)))
                     reqd)))
;;
