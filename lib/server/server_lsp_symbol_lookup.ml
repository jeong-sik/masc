(* GET /api/v1/lsp/symbol-lookup: the operator looks up a symbol's definitions
   and other occurrences inside a Keeper's sandbox with rg + Universal Ctags
   (Keeper_code_lookup.by_name_structured). Nothing runs on the host and a
   stopped microVM guest is never booted (turn_sandbox_factory:None). *)

module Http = Http_server_eio
open Result.Syntax

type query =
  { keeper : string
  ; symbol : string
  ; path : string option
  }

type error_response =
  { status : Httpun.Status.t
  ; code : Server_refusal.Code.t option
  ; message : string
  ; log_detail : string option
  }

let max_keeper_bytes = 128
let max_symbol_bytes = 200
let failure_log_max_bytes = 4096

let private_headers =
  [ "cache-control", "private, no-store"
  ; "vary", "Cookie, Authorization"
  ]
;;

let host_tree_refusal =
  "symbol lookup runs only inside a Keeper's sandbox; name the Keeper with keeper=. \
   A repository or the project is on the host, and symbol lookup does not run there."
;;

let sanitize_log_value ~max_bytes s =
  let without_controls =
    String.map
      (fun c ->
         let code = Char.code c in
         if code < 0x20 || code = 0x7f then '_' else c)
      s
  in
  String_util.utf8_safe ~max_bytes ~suffix:"..." without_controls
  |> String_util.to_string
;;

let has_control_char s =
  String.exists
    (fun c ->
       let code = Char.code c in
       code < 0x20 || code = 0x7f)
    s
;;

let respond ~status request reqd json =
  Http.Response.json_value ~status ~extra_headers:private_headers ~request json reqd
;;

let refuse ?code ~status request reqd message =
  respond ~status request reqd (Server_refusal.json ?code ~fields:[ "ok", `Bool false ] message)
;;

let validate_keeper uri =
  match Uri.get_query_param uri "repo_id", Uri.get_query_param uri "endpoint" with
  | Some _, (Some _ | None) -> Error host_tree_refusal
  | None, Some _ -> Error "symbol lookup only uses the Keeper's own sandbox"
  | None, None ->
    (match Uri.get_query_param uri "keeper" with
     | None -> Error host_tree_refusal
     | Some raw ->
       if has_control_char raw
       then Error "keeper contains invalid control characters"
       else if not (String.is_valid_utf_8 raw)
       then Error "keeper must be valid UTF-8"
       else (
         let trimmed = String.trim raw in
         if String.equal trimmed ""
         then Error "keeper must not be blank"
         else if String.length trimmed > max_keeper_bytes
         then Error "keeper name is too long"
         else if
           String.contains trimmed '/'
           || String.contains trimmed '\\'
           || String.equal trimmed "."
           || String.equal trimmed ".."
           || String.starts_with ~prefix:"." trimmed
           || String_util.contains_substring trimmed ".."
         then Error "Invalid keeper name"
         else Ok trimmed))
;;

let validate_symbol uri =
  match Uri.get_query_param uri "symbol" with
  | None -> Error "symbol is required"
  | Some raw ->
    if has_control_char raw
    then Error "symbol must be one name on one line without control characters"
    else if not (String.is_valid_utf_8 raw)
    then Error "symbol must be valid UTF-8"
    else (
      let trimmed = String.trim raw in
      if String.equal trimmed ""
      then Error "symbol must not be blank"
      else if String.length trimmed > max_symbol_bytes
      then Error "symbol is too long"
      else Ok trimmed)
;;

let validate_optional_rel_path ~param uri =
  match Uri.get_query_param uri param with
  | None -> Ok None
  | Some raw ->
    if has_control_char raw
    then Error (Printf.sprintf "%s contains invalid control characters" param)
    else if not (String.is_valid_utf_8 raw)
    then Error (Printf.sprintf "%s must be valid UTF-8" param)
    else if String.contains raw '\\'
    then Error (Printf.sprintf "%s must use forward slashes" param)
    else (
      let trimmed = String.trim raw in
      if String.equal trimmed ""
      then Error (Printf.sprintf "%s must not be blank" param)
      else if (not (Filename.is_relative trimmed)) || String.starts_with ~prefix:"/" trimmed
      then Error (Printf.sprintf "%s must be relative to the Keeper root" param)
      else (
        let parts = String.split_on_char '/' trimmed in
        if List.exists (fun part -> String.equal part "." || String.equal part "..") parts
        then Error (Printf.sprintf "%s must stay within the Keeper root" param)
        else if List.exists Workspace_confidential_path.component_is_confidential parts
        then Error "Invalid path"
        else (
          match List.filter (fun part -> not (String.equal part "")) parts with
          | [] -> Error (Printf.sprintf "%s must not be blank" param)
          | _ :: _ as clean -> Ok (Some (String.concat "/" clean)))))
;;

let query_of_uri uri =
  let* keeper = validate_keeper uri in
  let* symbol = validate_symbol uri in
  let* cwd = validate_optional_rel_path ~param:"cwd" uri in
  let* rel = validate_optional_rel_path ~param:"path" uri in
  let path =
    match cwd, rel with
    | None, None -> None
    | Some dir, None -> Some dir
    | None, Some p -> Some p
    | Some dir, Some p -> Some (dir ^ "/" ^ p)
  in
  Ok { keeper; symbol; path }
;;

let sandbox_not_running_error detail =
  let code = Server_refusal.Code.(Workspace Workspace_sandbox_not_running) in
  { status = Server_refusal.Code.default_status code
  ; code = Some code
  ; message = "The Keeper's sandbox is not running"
  ; log_detail = Some detail
  }
;;

let sandbox_unreadable_error ?(message = "The Keeper's sandbox could not be read") detail =
  let code = Server_refusal.Code.(Workspace Workspace_sandbox_not_read) in
  { status = Server_refusal.Code.default_status code
  ; code = Some code
  ; message
  ; log_detail = Some detail
  }
;;

let error_of_refusal : Keeper_sandbox_code_lookup.refusal -> error_response = function
  | Path_missing ->
    let code = Server_refusal.Code.(Workspace Workspace_file_unavailable) in
    { status = Server_refusal.Code.default_status code
    ; code = Some code
    ; message = "The requested path does not exist in the Keeper's sandbox"
    ; log_detail = None
    }
  | Not_a_file_or_directory ->
    let code = Server_refusal.Code.(Workspace Invalid_path) in
    { status = Server_refusal.Code.default_status code
    ; code = Some code
    ; message = "The requested path is neither a file nor a directory"
    ; log_detail = None
    }
  | Outside_root | Is_a_directory | Name_breaks_line | Confidential_path ->
    let code = Server_refusal.Code.(Workspace Invalid_path) in
    { status = Server_refusal.Code.default_status code
    ; code = Some code
    ; message = "Invalid path"
    ; log_detail = None
    }
  | Place_changed ->
    let code = Server_refusal.Code.(Workspace Workspace_file_changed) in
    { status = Server_refusal.Code.default_status code
    ; code = Some code
    ; message = "The searched path changed during lookup; retry the request"
    ; log_detail = None
    }
  | Rg_missing ->
    sandbox_unreadable_error ~message:"The Keeper's sandbox does not have ripgrep (rg)" "rg missing"
  | Ctags_missing ->
    sandbox_unreadable_error
      ~message:"The Keeper's sandbox does not have Universal Ctags"
      "ctags missing"
  | Enter_failed ->
    sandbox_unreadable_error
      ~message:"The Keeper's sandbox could not resolve the requested path"
      "enter_failed"
  | Unresolved ->
    sandbox_unreadable_error
      ~message:"The Keeper's sandbox could not resolve the requested path"
      "unresolved"
  | Root_moved ->
    sandbox_unreadable_error
      ~message:"The Keeper's sandbox could not resolve the requested path"
      "root_moved"
;;

let error_of_failure : Keeper_code_lookup.failure -> error_response = function
  | Keeper_code_lookup.Lane (Keeper_sandbox_tree_read.Not_running detail) ->
    sandbox_not_running_error detail
  | Keeper_code_lookup.Lane (Keeper_sandbox_tree_read.Unreadable detail) ->
    sandbox_unreadable_error detail
  | Keeper_code_lookup.Lane (Keeper_sandbox_tree_read.Refused refusal) ->
    error_of_refusal refusal
  | Keeper_code_lookup.Search_failed ->
    { status = `Bad_gateway
    ; code = None
    ; message = "Symbol search failed in the Keeper's sandbox"
    ; log_detail = Some "rg search failed"
    }
  | Keeper_code_lookup.Unknown_language _ ->
    { status = `Bad_request
    ; code = Some Server_refusal.Code.Invalid_request
    ; message = "Unsupported file language for symbol lookup"
    ; log_detail = None
    }
  | Keeper_code_lookup.Outline_unfinished _ ->
    { status = `Bad_gateway
    ; code = None
    ; message = "Symbol lookup did not finish"
    ; log_detail = Some "outline unfinished"
    }
;;

let path_allowed path =
  not (Workspace_confidential_path.path_has_confidential_component path)
;;

let definition_entry_to_json (entry : Keeper_code_lookup.definition_entry) =
  `Assoc
    [ "path", `String entry.path
    ; "line", `Int entry.line
    ; "declaration", Option.fold ~none:`Null ~some:(fun s -> `String s) entry.declaration
    ; "comment", Option.fold ~none:`Null ~some:(fun s -> `String s) entry.comment
    ]
;;

let other_file_hits_to_json (entry : Keeper_code_lookup.other_file_hits) =
  `Assoc
    [ "path", `String entry.path
    ; "lines", `List (List.map (fun n -> `Int n) entry.lines)
    ]
;;

let result_to_json ~path (result : Keeper_code_lookup.by_name_result) =
  let definitions =
    result.definitions
    |> List.filter (fun (entry : Keeper_code_lookup.definition_entry) -> path_allowed entry.path)
    |> List.map definition_entry_to_json
  in
  let other_places =
    result.other_places
    |> List.filter (fun (entry : Keeper_code_lookup.other_file_hits) -> path_allowed entry.path)
    |> List.map other_file_hits_to_json
  in
  `Assoc
    [ "symbol", `String result.symbol
    ; "path", Option.fold ~none:`Null ~some:(fun p -> `String p) path
    ; "definitions", `List definitions
    ; "other_places", `List other_places
    ; "truncated", `Bool result.truncated
    ; "definitions_complete", `Bool result.definitions_complete
    ; "notes", `List (List.map (fun note -> `String note) result.notes)
    ]
;;

let lookup ~run ~budget_sec ~root ~sandbox_path ~(query : query) =
  match
    Keeper_code_lookup.by_name_structured
      ~exclude_confidential:true
      ~run
      ~budget_sec
      ~root
      ~path:sandbox_path
      ~symbol:query.symbol
  with
  | Ok result -> Ok (result_to_json ~path:query.path result)
  | Error failure -> Error (error_of_failure failure)
;;

(* Ensure raw stderr and host/endpoint paths from sandbox transport failures
   are logged server-side and never leak into either error bodies or partial
   result notes (e.g. when rg succeeded before a later ctags/windows command
   failed). *)
let sanitized_run ~keeper ~raw_run : Keeper_sandbox_code_lookup.run =
  fun ~timeout_sec argv ->
  match raw_run ~timeout_sec argv with
  | Ok _ as ok -> ok
  | Error (Keeper_sandbox_tree_read.Refused _ as refusal) -> Error refusal
  | Error (Keeper_sandbox_tree_read.Not_running detail) ->
    Log.Server.warn
      "lsp symbol-lookup sandbox not running keeper=%s err=%s"
      (sanitize_log_value ~max_bytes:64 keeper)
      (sanitize_log_value ~max_bytes:failure_log_max_bytes detail);
    Error (Keeper_sandbox_tree_read.Not_running "the Keeper's sandbox is not running")
  | Error (Keeper_sandbox_tree_read.Unreadable detail) ->
    Log.Server.warn
      "lsp symbol-lookup sandbox unreadable keeper=%s err=%s"
      (sanitize_log_value ~max_bytes:64 keeper)
      (sanitize_log_value ~max_bytes:failure_log_max_bytes detail);
    Error (Keeper_sandbox_tree_read.Unreadable "the Keeper's sandbox could not be read")
;;

let caller_may_open_keeper keeper =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; state = authz } ->
    Server_auth_context.can_read_keeper_sandbox ~state:authz caller ~keeper
    && Keeper_access.pat_allows_keeper_mutation caller
  | None -> false
;;

let resolve_sandbox_path ~config ~(meta : Keeper_meta_contract.keeper_meta) ~rel_path =
  let host_root =
    Keeper_sandbox.host_root_abs_of_meta ~config meta
    |> Keeper_alerting_path.normalize_path_for_check
    |> Keeper_alerting_path.strip_trailing_slashes
  in
  let host_path =
    match rel_path with
    | None -> host_root
    | Some rel -> Filename.concat host_root rel
  in
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Shared_mount ->
    let resolved_target =
      Keeper_alerting_path.normalize_path_for_check host_path
      |> Keeper_alerting_path.strip_trailing_slashes
    in
    let within_root =
      String.equal resolved_target host_root
      || String.starts_with ~prefix:(host_root ^ "/") resolved_target
    in
    let resolved_rel_confidential =
      if String.equal resolved_target host_root
      then false
      else if String.starts_with ~prefix:(host_root ^ "/") resolved_target
      then (
        let suffix =
          String.sub
            resolved_target
            (String.length host_root + 1)
            (String.length resolved_target - String.length host_root - 1)
        in
        Workspace_confidential_path.path_has_confidential_component suffix)
      else true
    in
    if (not within_root) || resolved_rel_confidential
    then
      Error
        { status = `Bad_request
        ; code = Some Server_refusal.Code.(Workspace Invalid_path)
        ; message = "Invalid path"
        ; log_detail = None
        }
    else (
      match Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path with
      | Ok confined -> Ok confined
      | Error detail ->
        Error
          { status = `Bad_request
          ; code = Some Server_refusal.Code.(Workspace Invalid_path)
          ; message = "Invalid path"
          ; log_detail = Some detail
          })
  | Keeper_types_profile_sandbox.Endpoint_owned ->
    (match Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path with
     | Ok confined -> Ok confined
     | Error detail -> Error (sandbox_unreadable_error detail))
;;

let respond_error ~keeper request reqd (err : error_response) =
  Option.iter
    (fun detail ->
       Log.Server.warn
         "lsp symbol-lookup failed keeper=%s status=%d err=%s"
         (sanitize_log_value ~max_bytes:64 keeper)
         (Httpun.Status.to_code err.status)
         (sanitize_log_value ~max_bytes:failure_log_max_bytes detail))
    err.log_detail;
  refuse ?code:err.code ~status:err.status request reqd err.message
;;

let handle (state : Server_route.state) (_identity : string) request reqd =
  let uri = Uri.of_string request.Httpun.Request.target in
  match query_of_uri uri with
  | Error message ->
    refuse ~code:Server_refusal.Code.Invalid_request ~status:`Bad_request request reqd message
  | Ok query ->
    if not (caller_may_open_keeper query.keeper)
    then
      refuse ~code:Server_refusal.Code.Not_found ~status:`Not_found request reqd
        ("no Keeper is named " ^ query.keeper)
    else (
      let config = Mcp_server.workspace_config state in
      match Keeper_meta_store.read_effective_meta config query.keeper with
      | Error detail ->
        Log.Server.warn
          "lsp symbol-lookup keeper meta unreadable keeper=%s err=%s"
          (sanitize_log_value ~max_bytes:64 query.keeper)
          (sanitize_log_value ~max_bytes:failure_log_max_bytes detail);
        refuse ~code:Server_refusal.Code.Internal_error ~status:`Internal_server_error request reqd
          "The Keeper could not be read"
      | Ok None ->
        refuse ~code:Server_refusal.Code.Not_found ~status:`Not_found request reqd
          ("no Keeper is named " ^ query.keeper)
      | Ok (Some meta) ->
        (match resolve_sandbox_path ~config ~meta ~rel_path:query.path with
         | Error err -> respond_error ~keeper:query.keeper request reqd err
         | Ok { Keeper_sandbox_read_backend.root; path = sandbox_path } ->
           let budget_sec =
             Env_config_sandbox.Shell_timeout.timeout_sec
               ~bucket:Env_config_sandbox.Shell_timeout.Read
               ()
           in
           (match
              Keeper_sandbox_remote_lane.replace_guest_of_another_build
                ~timeout_sec:budget_sec ~config ~meta
            with
            | Error detail ->
              respond_error ~keeper:query.keeper request reqd (sandbox_unreadable_error detail)
            | Ok () ->
              let outcome =
                Keeper_sandbox_remote.with_workspace_dispatch (fun () ->
                  let raw_run =
                    Keeper_sandbox_code_lookup.run_in_sandbox
                      ~turn_sandbox_factory:None ~config ~meta
                  in
                  let run = sanitized_run ~keeper:query.keeper ~raw_run in
                  lookup ~run ~budget_sec ~root ~sandbox_path ~query)
              in
              (match outcome with
               | Ok data ->
                 respond ~status:`OK request reqd (`Assoc [ "ok", `Bool true; "data", data ])
               | Error err -> respond_error ~keeper:query.keeper request reqd err))))
;;
