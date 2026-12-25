(* Keeper_workspace_read_ops — read-side operation handlers for Grep.

   This module owns structured read/list/search operations so
   the Grep facade stays as the public dispatcher instead of reabsorbing
   read-backend and path-resolution details. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile
open Keeper_tool_shared_runtime

(* Ripgrep input validation for arguments that can be checked without
   crossing the execution boundary. Regex/glob semantics stay with the
   actual rg invocation so sandboxed keepers do not depend on a host rg
   preflight. *)
let rg_type_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> true
  | _ -> false
;;

let validate_rg_type file_type =
  if file_type = "" || String.for_all rg_type_name_char file_type
  then Ok ()
  else
    Error
      (Printf.sprintf
         "invalid ripgrep --type value %S. Type names may contain only letters, \
          digits, hyphens, and underscores."
         file_type)
;;

let validate_rg_inputs ~pattern:_ ~file_type =
  match validate_rg_type file_type with
  | Error _ as e -> e
  | Ok () -> Ok ()
;;

let rg_type_list_max_bytes = 1_000_000

(* The search asks its backend for one byte more than this, which tells an
   output of exactly this size from a longer one. *)
let rg_output_max_bytes = 1_000_000

(* [ -e path ] exits with this status when nothing can be found at the path. *)
let path_missing_exit = 1

let path_probe_max_bytes = 1_024

(* The path is a positional argument of [sh], never spliced into the script, as
   in [Keeper_sandbox_read_backend.confined_read_argv]. *)
let path_probe_argv path = [ "sh"; "-c"; {|[ -e "$1" ]|}; "sh"; path ]

(* Only the exit status of the probe proves a path missing. A probe that failed
   to run, or ended any other way, proves nothing. *)
let proves_path_missing = function
  | Ok (Unix.WEXITED code, _) -> code = path_missing_exit
  | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) | Error _ -> false
;;

(* One wording for a Grep path that is not there; [where] says who looked. *)
let path_not_found_message ~where path =
  Printf.sprintf
    "path_not_found: %s (%s; list your workspace root to see what is actually \
     there before searching)"
    path
    where
;;

(* rg exits 2 for a pattern it cannot compile, and also for a missing path, an
   unknown --type and a half-readable tree. [rg -e PATTERN /dev/null] searches
   nothing, so it exits 1 when rg accepts the pattern and 2 when it does not.
   [-e] keeps a pattern that starts with a dash a pattern, as in the search
   itself. *)
let pattern_invalid_exit = 2

let pattern_probe_max_bytes = 1_024

let pattern_probe_argv pattern = [ "rg"; "-e"; pattern; "/dev/null" ]

(* Only the exit status of the probe proves a pattern invalid. A probe that
   failed to run, or ended any other way, proves nothing. *)
let proves_pattern_invalid = function
  | Ok (Unix.WEXITED code, _) -> code = pattern_invalid_exit
  | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) | Error _ -> false
;;

let rg_type_names listing =
  String.split_on_char '\n' listing
  |> List.filter_map (fun line ->
    match String.index_opt line ':' with
    | Some index when index > 0 -> Some (String.sub line 0 index)
    | Some _ | None -> None)
;;

(* The failed rg and this inventory run on the same backend, so custom types
   from that backend's config are included. An incomplete or unavailable
   inventory cannot prove that the caller's type is invalid. *)
let type_is_unknown ~file_type ~read_type_list =
  if String.equal file_type ""
  then false
  else (
    match read_type_list () with
    | Some listing when String.length listing < rg_type_list_max_bytes ->
      (match rg_type_names listing with
       | _ :: _ as names -> not (List.mem file_type names)
       | [] -> false)
    | Some _ | None -> false)
;;

(* Exit 2 is the caller's when the type is not one the backend knows or the
   backend's own rg cannot compile the pattern. Any other exit 2 stays a
   runtime failure: the caller's arguments are not proven wrong. *)
let rg_error_class ~status ~file_type ~read_type_list ~pattern_is_invalid =
  match status with
  | Unix.WEXITED 2 ->
    if type_is_unknown ~file_type ~read_type_list || pattern_is_invalid ()
    then Tool_result.Policy_rejection
    else Tool_result.Runtime_failure
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Tool_result.Runtime_failure
;;

let try_handle_with_authority
      ~read_authority
      ~(turn_sandbox_factory : Keeper_sandbox_factory.t option)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(args : Yojson.Safe.t)
      ~op
      ~raw_path
  =
  (* The endpoint this search reaches is settled here, once: the call's own
     [endpoint] argument, or the authority its caller captured. *)
  match Keeper_tool_call_endpoint.read_route ~config ~meta ~args read_authority with
  | Error { Keeper_tool_call_endpoint.class_; detail } ->
    Some (Keeper_tool_execution.failure ~class_ (error_json detail))
  | Ok { Keeper_tool_call_endpoint.authority = read_authority; named } ->
  let asked_args = args in
  let args = match read_authority with
    | None -> args
    | Some authority -> Keeper_workspace_namespace.project_file_args
        ~remote_workspace_root:(Keeper_sandbox_remote_lane.read_authority_workspace_root authority)
        ~config ~meta args in
  let containment_check target =
    Keeper_sandbox_containment.check_read_target ~config ~meta ~target
  in
  let path_error ~class_ e =
    Keeper_tool_execution.failure
      ~class_
      (error_json
         ~fields:[ "ok", `Bool false; "op", `String op; "path", `String raw_path ]
         e)
  in
  let read_target () =
    let keeper_tree_target =
      match Keeper_tool_execute_path.resolve_tool_read_path ~config ~meta ~args with
      | Error e -> Error e
      | Ok target -> Result.map (fun () -> target) (containment_check target)
    in
    match keeper_tree_target with
    | Ok target -> Ok target
    | Error refusal ->
      (* Only what the keeper's own tree refused may be a path under the
         endpoint's declared roots (#38593): the endpoint's own name, which
         the backend reads as itself. So [path] and [cwd] are read from the
         call as it came: in [args] a folder of this host stands for the
         endpoint's. *)
      let arg key = Safe_ops.json_string ~default:"" key asked_args |> String.trim in
      let cwd =
        match arg "cwd" with
        | "" -> None
        | cwd -> Some cwd
      in
      (match
         (match read_authority with
          | None -> Keeper_sandbox_remote_lane.declared_endpoint_lookup_of_args ~config ~meta ~path:(arg "path") ~cwd
          | Some authority ->
            Keeper_sandbox_remote_lane.with_read_authority_endpoint authority ~config ~meta
              (fun _ -> Ok (Keeper_sandbox_remote_lane.read_authority_declared_lookup_of_args authority ~path:(arg "path") ~cwd)))
       with
       | Ok (Keeper_sandbox_remote_lane.Declared_path endpoint_path) -> Ok endpoint_path
       | Ok Keeper_sandbox_remote_lane.Not_an_endpoint_spelling -> Error refusal
       | Ok (Keeper_sandbox_remote_lane.Outside_declared_roots { declared_roots }) ->
         Error (Keeper_alerting_path.outside_declared_roots ~tree_refusal:refusal ~declared_roots)
       (* An endpoint that cannot be resolved is the operator's
          configuration, not the caller's path. *)
       | Error endpoint_error ->
         Error
           (Keeper_alerting_path.endpoint_unresolved ~tree_refusal:refusal ~endpoint_error))
  in
  let container_path_of_host ~host_path = match read_authority with
    | None -> Keeper_sandbox_read_runner.container_path_of_host ~config ~meta ~host_path
    | Some authority -> Keeper_sandbox_read_backend.container_path_of_host_with_authority
        ~read_authority:authority ~config ~meta ~host_path in
  let run_command_with_status ?exits ~config ~meta ~command_argv ~max_bytes ~timeout_sec () =
    match read_authority with
    | None -> Keeper_sandbox_read_runner.run_command_with_status ?turn_sandbox_factory
        ?exits ~config ~meta ~command_argv ~max_bytes ~timeout_sec ()
    | Some authority -> Keeper_sandbox_read_backend.run_command_with_status ~read_authority:authority
        ?turn_sandbox_factory ?exits ~config ~meta ~command_argv ~max_bytes ~timeout_sec () in
  let sandbox_read_error ~target msg =
    error_json ~fields:[ "op", `String op; "path", `String target ] msg
  in
  let run_readonly_in_sandbox ?exits ~target ~command_argv
      ~max_bytes ~timeout_sec () =
    (* A shared mount makes the host-side existence preflight precise and
       cheap. A tree the endpoint owns does not: the host path is bookkeeping
       only, and existence is authoritative on the endpoint. *)
    if
      Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile
      = Keeper_types_profile_sandbox.Shared_mount
      && not (Sys.file_exists target)
    then
      Error
        ( Tool_result.Policy_rejection
        , sandbox_read_error ~target
            (path_not_found_message ~where:"host path does not exist" target) )
    else
      (* An admitted path the backend cannot map, or a backend command that
         failed, is not claimed as the caller's: a declared endpoint path maps
         only through the endpoint's configuration. *)
      match
        container_path_of_host ~host_path:target
      with
      | Error e -> Error (Tool_result.Runtime_failure, sandbox_read_error ~target e)
      | Ok cpath -> (
          match
            run_command_with_status
              ?exits ~config ~meta ~command_argv:(command_argv cpath)
              ~max_bytes ~timeout_sec ()
          with
          | Error msg -> Error (Tool_result.Runtime_failure, sandbox_read_error ~target msg)
          | Ok payload -> Ok (cpath, payload))
  in
  match op with
  | "rg" ->
    Some
      (* A regex is source text: leading/trailing spaces and newlines have
         meaning. Let rg validate the original pattern instead of changing it. *)
      (let pattern = Safe_ops.json_string ~default:"" "pattern" args in
       let file_type = Safe_ops.json_string ~default:"" "type" args |> String.trim in
       if pattern = ""
       then
         Keeper_tool_execution.failure
           ~class_:Tool_result.Policy_rejection
           (error_json
              ~fields:[ "op", `String op ]
              "pattern is required for rg. Good: pattern='handle_request'. Bad: pattern=''.")
       else (
         match validate_rg_inputs ~pattern ~file_type with
         | Error msg ->
           Keeper_tool_execution.failure
             ~class_:Tool_result.Policy_rejection
             (error_json ~fields:[ "op", `String op ] msg)
         | Ok () -> (
           let limit = shell_readonly_limit args in
           let glob = Safe_ops.json_string ~default:"" "glob" args |> String.trim in
           (* The backend that ran rg is asked, so an endpoint-owned tree is
              judged by the endpoint and not by this host's filesystem. *)
           let backend_path_is_missing backend_path =
             proves_path_missing
               (run_command_with_status
                  ~exits:[ 0, Status_only; path_missing_exit, Status_only ]
                  ~config
                  ~meta
                  ~command_argv:(path_probe_argv backend_path)
                  ~max_bytes:path_probe_max_bytes
                  ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())
                  ())
           in
           (* Asked only after rg failed with exit 2, on the backend that ran
              it, so the answer is that backend's own rg. *)
           let backend_pattern_is_invalid () =
             proves_pattern_invalid
               (run_command_with_status
                  ~exits:[ 1, Status_only; pattern_invalid_exit, Status_only ]
                  ~config
                  ~meta
                  ~command_argv:(pattern_probe_argv pattern)
                  ~max_bytes:pattern_probe_max_bytes
                  ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())
                  ())
           in
           let rg_in_sandbox target =
               (* rg prints the path, the line number and the beginning of a line
                  above [--max-columns], so one long line cannot take the output
                  that the other matches need. [-m] bounds each file: one match
                  more than is shown tells a file with [limit] matches from one
                  with more. *)
               let base_argv =
                 [ "rg"; "-n"; "-m"; string_of_int (limit + 1)
                 ; "--max-columns"; string_of_int default_max_line_bytes
                 ; "--max-columns-preview"
                 ]
               in
               let type_argv = if file_type <> "" then [ "--type"; file_type ] else [] in
               let glob_argv = if glob <> "" then [ "--glob"; glob ] else [] in
               (match
                  run_readonly_in_sandbox ~target
                    ~command_argv:(fun cpath ->
                      (* [-e] marks the pattern as a pattern even when it
                         starts with a dash — without it a model-authored
                         leading-dash pattern parses as an rg flag (latent
                         argv-injection-shaped failure; 24h audit #7). *)
                      base_argv @ type_argv @ glob_argv @ [ "-e"; pattern; cpath ])
                    ~exits:[ 0, Stdout; 1, Stdout; 2, Diagnostic ]
                    ~max_bytes:(rg_output_max_bytes + 1)
                    ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())
                    ()
                with
                | Error (class_, response) -> Keeper_tool_execution.failure ~class_ response
                | Ok (cpath, (st, out)) ->
                  let is_ok =
                    match st with
                    | Unix.WEXITED 0 | Unix.WEXITED 1 -> true
                    | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false
                  in
                  let trimmed_out = String.trim out in
                  (* rg exits 2 when any file fails to open while others matched, and
                     its whole output lands here. One such call carried 1.04 MB
                     (2026-11-07, pattern ".*" over a shared tree). *)
                  let error_detail =
                    if is_ok || String.equal trimmed_out ""
                    then []
                    else
                      [ ( "error_detail"
                        , `String (cut_to_bytes ~max_bytes:search_result_max_bytes trimmed_out) )
                      ]
                  in
                  let shown_path =
                    match meta.sandbox_profile with
                    | Remote_ssh | Micro_vm -> cpath
                    | Docker -> target
                  in
                  let payload =
                    `Assoc
                        ([ "ok", `Bool is_ok
                         ; "op", `String op
                         ; "path", `String shown_path
                         ; "pattern", `String pattern
                         ; "via", `String (Keeper_sandbox_read_runner.backend_via ~meta)
                         ; "status", Keeper_alerting_path.process_status_to_json st
                         ; ( "matches"
                           , if is_ok
                             then
                               lines_to_json ~limit
                                 ~cut:(String.length out > rg_output_max_bytes) out
                             else `List [] )
                         ]
                         @ error_detail
                         @ Keeper_tool_call_endpoint.named_result_fields named)
                  in
                  if is_ok
                  then Keeper_tool_execution.success_data payload
                  else if
                    (* [exits] leaves exit 2 as the only failing status
                       here. rg exits 2 for a missing path, a bad pattern and a
                       half-readable tree alike, so only the backend's own
                       answer about the path makes this the caller's path. *)
                    (match st with
                     | Unix.WEXITED 2 -> backend_path_is_missing cpath
                     | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false)
                  then
                    (* The same class and wording as the host-side check above. *)
                    Keeper_tool_execution.failure
                      ~class_:Tool_result.Policy_rejection
                      (sandbox_read_error
                         ~target:shown_path
                         (path_not_found_message
                            ~where:"nothing could be found or reached at that path on the sandbox backend"
                            shown_path))
                  else
                    (* Preserve rg's own error payload. A missing --type can
                       be established from this backend's type inventory and a
                       pattern rg cannot compile from this backend's rg; other
                       exit-2 causes stay runtime failures. *)
                    Keeper_tool_execution.failure
                      ~class_:(rg_error_class ~status:st ~file_type
                        ~pattern_is_invalid:backend_pattern_is_invalid
                        ~read_type_list:(fun () ->
                        match
                          run_command_with_status
                            ~config ~meta ~command_argv:[ "rg"; "--type-list" ]
                            ~max_bytes:rg_type_list_max_bytes
                            ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())
                            ()
                        with
                        | Ok (Unix.WEXITED 0, listing) -> Some listing
                        | Ok ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _)
                        | Error _ -> None))
                      (Yojson.Safe.to_string payload))
           in
           match read_target () with
           | Error refusal ->
             path_error ~class_:refusal.Keeper_alerting_path.failure_class refusal.message
           (* A keeper-tree path and a path under the endpoint's declared
              roots (#38593) are both searched through the backend. *)
           | Ok target -> rg_in_sandbox target)))
  | _ -> None
;;

let try_handle_with_outcome ~turn_sandbox_factory ~config ~meta ~args ~op ~raw_path =
  try_handle_with_authority ~read_authority:None ~turn_sandbox_factory ~config ~meta ~args ~op ~raw_path
