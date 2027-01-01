open Keeper_meta_contract
open Keeper_types_profile
open Keeper_tool_shared_runtime
open Result.Syntax
open Keeper_tool_read_window
open Keeper_tool_filesystem_guidance
open Keeper_tool_filesystem_runtime_shared

(** Read max_bytes clamp. [read_file_default_max_bytes] is the
    canonical default; [Tool_shard_limits.read_file_default_max_bytes]
    re-exports it at a leaf module so the tool schema in tool_shard.ml
    can reference the same value without creating a dependency cycle. *)
let read_file_default_max_bytes = Tool_shard_limits.read_file_default_max_bytes

let read_file_min_max_bytes = 512
let read_file_max_max_bytes = Tool_shard_limits.read_file_max_max_bytes

(** Read line window. The Read descriptor (agent.read_file) exposes
    [offset]/[limit] as LINE coordinates — the shape mainstream Read tools
    train models on: [offset] is the 1-based first line, [limit] caps
    returned lines. [max_bytes] stays a byte budget on the returned content.
    The descriptor used to translate [limit] straight into [max_bytes], so a
    model asking for 200 lines received max(512, 200) = 512 bytes with
    [truncated=true] and could never read past the file head — live keepers
    re-issued the byte-identical Read for 200+ calls inside a single turn.
    [next_offset] in the payload is what makes forward progress expressible. *)
(* A window that starts at line 1 can only ever return bytes from the first
   [max_bytes] of the file (the response is byte-budgeted), so its fetch stays
   at [max_bytes]; only a window that starts deeper needs to scan further to
   locate its lines. *)
let read_window_fetch_bytes ~max_bytes = function
  | { start_line = 1; max_lines = _ } -> max_bytes
  | _ -> read_file_max_max_bytes
;;

(* Range violations are rejected loudly instead of being defaulted: a model
   that sent [limit=0] or [offset=-3] gets a payload naming the contract, so
   the next attempt can self-correct. *)
let read_line_window_of_args args =
  Keeper_tool_read_window.of_args args
  |> Result.map_error (fun error ->
    let guidance = match error with
      | Below_one { coordinate = Offset; value = offset } -> Offset_not_1_based { offset }
      | Below_one { coordinate = Limit; value = limit } -> Limit_not_positive { limit }
      | Invalid_integer { coordinate; value } -> Invalid_read_integer { coordinate; value }
      | Not_an_object value -> Invalid_read_arguments { value }
    in
    fs_guidance_text guidance)
;;

let include_source_of_args = function
  | `Assoc fields ->
    (match List.filter_map (fun (key, value) ->
       if String.equal key "include_source" then Some value else None) fields with
     | [] -> Ok false
     | [`Bool enabled] -> Ok enabled
     | _ -> Error "include_source must be a single boolean")
  | _ -> Error "Read requires an object"
;;

let keeper_source_required = "include_source requires a file in the Keeper's own workspace"

let string_opt_nonempty name json =
  match Safe_ops.json_string_opt name json with
  | None -> None
  | Some raw ->
    let trimmed = String.trim raw in
    if trimmed = "" then None else Some trimmed
;;

(* The rejection names the cwds that would have worked.
   A keeper that guesses the host layout ("workspace/<org>/<repo>") gets the
   same "directory does not exist" as one that asked for a repo nobody
   materialized, and the two need opposite responses: retry with the right
   path, or stop asking. A live Keeper hit the first and kept retrying
   (#23442). The set is measured, not prescribed: whatever git checkouts sit
   under the keeper's workspace root, wherever the keeper put them. An empty
   set is reported as empty rather than omitted, because "no repository is
   materialized" is the answer to a different question than "you named the
   wrong one" — and by the same argument a scan that failed is a third answer
   and says so. *)
let available_cwd_hint ~config ~meta =
  let root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  match Keeper_playground_checkouts.discover ~root with
  | Ok (Keeper_playground_checkouts.Complete []) ->
    " no repository is materialized for this keeper yet. Omit cwd to use the \
     playground root, or name an existing directory under it."
  | Ok (Keeper_playground_checkouts.Complete checkouts) ->
    Printf.sprintf
      " available cwds: %s"
      (String.concat
         ", "
         (List.map
            (fun (c : Keeper_playground_checkouts.checkout) -> c.relative_path)
            checkouts))
  | Ok (Keeper_playground_checkouts.Partial { found; limit }) ->
    (* Presenting a truncated list as complete is worse than saying it is
       truncated: a keeper that cannot find its repo in a list that looks
       exhaustive concludes it should stop asking. *)
    " "
    ^ fs_guidance_text
        (Available_cwds_partial
           { limit = Keeper_playground_checkouts.limit_to_string limit
           ; cwds =
               String.concat
                 ", "
                 (List.map
                    (fun (c : Keeper_playground_checkouts.checkout) -> c.relative_path)
                    found)
           })
  | Error error ->
    " "
    ^ fs_guidance_text
        (Checkout_scan_failed
           { detail = Keeper_playground_checkouts.scan_error_to_string error })
;;

let resolve_read_file_cwd ~(config : Workspace.config) ~(meta : keeper_meta) ~cwd =
  match cwd with
  | None -> Ok (Keeper_sandbox.host_root_abs_of_meta ~config meta)
  | Some raw_cwd ->
    (* The same resolver names the cwd of Read, Grep and Execute:
       [Keeper_tool_shared_runtime.host_path_of_keeper_visible_path]. *)
    let* host_cwd = resolve_keeper_read_path ~config ~meta ~raw_path:raw_cwd in
    let cwd_refusal reason = Error (Keeper_alerting_path.caller_refusal reason) in
    (* The hint scans the host playground, so it is only offered where the
       host holds the tree. *)
    (match cwd_existence ~meta host_cwd with
     | Endpoint_decides | Host_directory -> Ok host_cwd
     | Host_file ->
       cwd_refusal (Keeper_alerting_path.Cwd_is_file { cwd = raw_cwd })
     | Host_missing ->
       cwd_refusal
         (Keeper_alerting_path.Missing_cwd
            { cwd = raw_cwd; read_hint = Some (available_cwd_hint ~config ~meta) }))
;;

(* What a Read names. A remote keeper's file is either a name in its own
   bookkeeping tree, which the lane translates to the endpoint, or an endpoint
   path under one of the endpoint's declared roots ([allowed_paths], #38593),
   which is already the endpoint's own name. *)
type read_file_target =
  | Keeper_tree_file of Keeper_alerting_path.confined_path
  | Declared_endpoint_file of
      { path : string
      ; tree_refusal : Keeper_alerting_path.path_refusal
      }

let read_file_target_path = function
  | Keeper_tree_file confined -> Keeper_alerting_path.confined_host_path confined
  | Declared_endpoint_file { path; _ } -> path
;;

(* The host containment check guards a name in the keeper's bookkeeping tree.
   A declared endpoint path is no host name at all: the endpoint account is its
   boundary, as it is for the Execute command that may name the same path. *)
let check_read_file_target ~config ~meta = function
  | Keeper_tree_file confined ->
    Keeper_sandbox_containment.check_read_target ~config ~meta
      ~target:(Keeper_alerting_path.confined_host_path confined)
  | Declared_endpoint_file _ -> Ok ()
;;

let resolve_read_file_target
      ~(plan : (Keeper_tool_call_endpoint.read_plan, Keeper_tool_call_endpoint.refusal) result)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(args : Yojson.Safe.t)
      ~(raw_path : string)
      ()
  =
  (* The names as the call gave them are the endpoint's. The keeper's tree is
     looked up by the folder of this host that stands for the endpoint's, and
     [..] climbs out of the two at different depths. *)
  let asked_path = String.trim raw_path in
  let asked_cwd = string_opt_nonempty "cwd" args in
  let args, raw_path = match plan with
    | Error _ | Ok { workspace_root = None; _ } -> args, raw_path
    | Ok { workspace_root = Some remote_workspace_root; _ } ->
      ( Keeper_workspace_namespace.project_file_args ~remote_workspace_root ~config ~meta args
      , Keeper_workspace_namespace.project_input ~remote_workspace_root ~config ~meta raw_path ) in
  let cwd = string_opt_nonempty "cwd" args in
  let raw_path = String.trim raw_path in
  if raw_path = ""
  then
    Error (Keeper_alerting_path.refusal_of_rejection Keeper_alerting_path.Path_required)
  else (
    let keeper_tree =
      let* cwd_abs = resolve_read_file_cwd ~config ~meta ~cwd in
      confine_keeper_read_path_in_cwd ~config ~meta ~host_cwd:cwd_abs ~raw_path
    in
    match keeper_tree with
    | Ok confined -> Ok (Keeper_tree_file confined)
    | Error refusal ->
      (* Only what the keeper's own tree refused may be a path under the
         endpoint's declared roots (#38593). Everything the tree accepts keeps
         the meaning it had, however a declared root is spelled. *)
      let lookup = match plan with
        | Error { detail; _ } -> Error detail
        | Ok plan -> plan.declared_lookup ~path:asked_path ~cwd:asked_cwd in
      match lookup with
      | Ok (Keeper_sandbox_remote_lane.Declared_path path) ->
        Ok (Declared_endpoint_file { path; tree_refusal = refusal })
      | Ok Keeper_sandbox_remote_lane.Not_an_endpoint_spelling -> Error refusal
      | Ok (Keeper_sandbox_remote_lane.Outside_declared_roots { declared_roots }) ->
        Error
          (Keeper_alerting_path.outside_declared_roots ~tree_refusal:refusal ~declared_roots)
      | Error endpoint_error ->
        Error
          (Keeper_alerting_path.endpoint_unresolved ~tree_refusal:refusal ~endpoint_error))
;;

let acquire_target (plan : Keeper_tool_call_endpoint.read_plan) target =
  match plan.acquire (), target with
  | Ok authority, _ -> Ok authority
  | Error error, Keeper_tree_file _ -> Error error
  | Error error, Declared_endpoint_file { tree_refusal; _ } ->
    let refusal = Keeper_alerting_path.endpoint_unresolved
        ~tree_refusal ~endpoint_error:error.detail in
    Error { error with detail = refusal.message }
;;

(* A Read that did not return content says whose it is to fix: a path, limit
   or file the caller named is a [Policy_rejection]; a backend or host I/O
   failure is a [Runtime_failure]. *)
type read_file_attempt =
  | Read_succeeded of
      { payload : Yojson.Safe.t
      ; returned_lines : int
      }
  | Read_refused of
      { failure_class : Tool_result.tool_failure_class
      ; payload : string
      }

let raw_read_error failure_class detail =
  match (failure_class : Tool_result.tool_failure_class) with
  | Policy_rejection | Workflow_rejection -> Keeper_sandbox_read_backend.Read_refused detail
  | Dependency_unavailable | Runtime_failure | Operator_cancelled ->
    Keeper_sandbox_read_backend.Read_failed detail
;;

let raw_path_error (refusal : Keeper_alerting_path.path_refusal) =
  raw_read_error refusal.failure_class refusal.message
;;

let read_sandbox_raw_prefix ?read_authority ?turn_sandbox_factory ~config ~meta ~path ?cwd ~max_bytes () =
  let args = `Assoc (match cwd with None -> [] | Some cwd -> [ "cwd", `String cwd ]) in
  let plan = Keeper_tool_call_endpoint.plan_read ~config ~meta ~args read_authority in
  let* read_target =
    resolve_read_file_target ~plan ~config ~meta ~args ~raw_path:path ()
    |> Result.map_error raw_path_error
  in
  let* () =
    check_read_file_target ~config ~meta read_target |> Result.map_error raw_path_error
  in
  let* read_authority =
    Result.bind plan (fun selected -> acquire_target selected read_target)
    |> Result.map_error (fun (refusal : Keeper_tool_call_endpoint.refusal) ->
         raw_read_error refusal.class_ refusal.detail)
  in
  Keeper_sandbox_read_backend.read_raw_prefix ?read_authority ?turn_sandbox_factory ~config ~meta
    ~host_path:(read_file_target_path read_target) ~max_bytes
    ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ()) ()
;;

let handle_read_file
      ~fits_ceiling
      ~read_authority
      ~(turn_sandbox_factory : Keeper_sandbox_factory.t option)
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(args : Yojson.Safe.t)
  =
  Keeper_sandbox_remote.with_workspace_dispatch @@ fun () ->
  (* The endpoint this read reaches is settled here, once: the call's own
     [endpoint] argument, or the authority its caller captured. *)
  match Keeper_tool_call_endpoint.plan_read ~config ~meta ~args read_authority with
  | Error { Keeper_tool_call_endpoint.class_; detail } ->
    Keeper_tool_execution.failure ~class_ (error_json detail)
  | Ok plan ->
  let path = Safe_ops.json_string ~default:"" "path" args in
  let max_bytes =
    Safe_ops.json_int ~default:read_file_default_max_bytes "max_bytes" args
    |> fun n -> max read_file_min_max_bytes (min read_file_max_max_bytes n)
  in
  let cwd = string_opt_nonempty "cwd" args in
  let read_target =
    let* window = read_line_window_of_args args |> Result.map_error (fun e -> `Arguments e) in
    let* include_source = include_source_of_args args |> Result.map_error (fun e -> `Arguments e) in
    let* target = resolve_read_file_target ~plan:(Ok plan) ~config ~meta ~args ~raw_path:path ()
      |> Result.map_error (fun refusal -> `Path refusal) in
    (* Only this Keeper's own copy can supply memory provenance or a file
       target. Decide both from the same selection before contacting SSH. *)
    let workspace_file =
      match target, plan.named with
      | Keeper_tree_file confined, None -> Some confined
      | Keeper_tree_file _, Some _ | Declared_endpoint_file _, _ -> None
    in
    let* source =
      match include_source, workspace_file with
      | false, _ -> Ok None
      | true, Some _ -> Ok workspace_file
      | true, None -> Error (`Arguments keeper_source_required)
    in
    Ok (window, target, workspace_file, source)
  in
  match read_target with
  | Error (`Arguments detail) ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Policy_rejection
      (error_json detail)
  | Error (`Path refusal) ->
    Keeper_tool_execution.failure
      ~class_:refusal.Keeper_alerting_path.failure_class
      (error_json refusal.message)
  | Ok (window, read_target, workspace_file, source) ->
    match acquire_target plan read_target with
    | Error { Keeper_tool_call_endpoint.class_; detail } ->
      Keeper_tool_execution.failure ~class_ (error_json detail)
    | Ok read_authority ->
    let target = read_file_target_path read_target in
    let visible_target = match meta.sandbox_profile, read_target, read_authority with
      | Docker, Keeper_tree_file confined, _ ->
        Ok (docker_path_of_confined ~keeper_name:meta.name confined)
      | (Remote_ssh | Micro_vm), _, Some authority ->
        Keeper_sandbox_read_backend.container_path_of_host_with_authority
          ~read_authority:authority ~config ~meta ~host_path:target
      | Micro_vm, _, None | Docker, Declared_endpoint_file _, _ ->
        Keeper_sandbox_read_backend.container_path_of_host ~config ~meta ~host_path:target
      | Remote_ssh, _, None -> Ok target in
    (match visible_target with
     | Error detail -> Keeper_tool_execution.failure
         ~class_:Tool_result.Dependency_unavailable (error_json detail)
     | Ok visible_target ->
    let endpoint_fields = Keeper_tool_call_endpoint.named_result_fields plan.named in
    let slice_payload ~source_fields (slice : read_window_slice) =
      let optional_fields =
        List.concat
          [ (match slice.next_offset with
             | Some next -> [ "next_offset", `Int next ]
             | None -> [])
          ; (if slice.last_line_partial
             then [ "last_line_partial", `Bool true ]
             else [])
          ]
      in
      `Assoc
        ([ "ok", `Bool true
         ; "path", `String visible_target
         ; "bytes", `Int (String.length slice.window_content)
         ; "truncated", `Bool slice.window_truncated
         ; "offset", `Int window.start_line
         ; "returned_lines", `Int slice.returned_lines
         ; "content", `String slice.window_content
         ]
         @ source_fields
         @ optional_fields
         @ [ "via", `String (Keeper_sandbox_read_runner.backend_via ~meta) ]
         @ endpoint_fields)
    in
    let payload_of_slice ?(source_fields = []) ~first_line ~scan_complete body =
      (* The page holds the most whole lines whose serialized payload, with
         every field the caller sees, fits the ceiling of the lane running the
         call; when no whole-line page fits, it is the page at the byte
         budget. [scan_complete] stays tied to the bytes fetched, not to the
         page. *)
      let fits slice =
        fits_ceiling (Yojson.Safe.to_string (slice_payload ~source_fields slice))
      in
      match
        slice_read_window_fitting ~fits ~window ~first_line ~max_bytes ~scan_complete body
      with
      (* Window reads start at the requested line. A versioned read supplies
         the complete file, so an offset past EOF gives an empty window. *)
      | Error `Offset_beyond_scan ->
        Read_refused
          { failure_class = Tool_result.Runtime_failure
          ; payload =
              error_json
                ~fields:
                  ([ "path", `String visible_target
                   ; "offset", `Int window.start_line
                   ]
                   @ endpoint_fields)
                (fs_guidance_text
                   (Offset_beyond_window
                      { offset = window.start_line
                      ; window_bytes = String.length body
                      }))
          }
      | Ok slice when Option.is_some source && not (String.is_valid_utf_8 slice.window_content) ->
        Read_refused
          { failure_class = Tool_result.Policy_rejection
          ; payload = error_json ~fields:[ "path", `String visible_target ]
              "The returned line window is not valid UTF-8 text."
          }
      | Ok slice ->
        Read_succeeded
          { returned_lines = slice.returned_lines
          ; payload = slice_payload ~source_fields slice
          }
    in
    let refused failure_class message =
      Read_refused
        { failure_class
        ; payload = error_json ~fields:[ "path", `String visible_target ] message
        }
    in
    (* A failure the endpoint answered names that endpoint, as a result does.
       A refusal before the read ran keeps its old shape. *)
    let read_failed failure_class message =
      Read_refused
        { failure_class
        ; payload =
            error_json ~fields:([ "path", `String visible_target ] @ endpoint_fields) message
        }
    in
    let missing_file error =
      Read_refused
        { failure_class = Tool_result.Policy_rejection
        ; payload =
            missing_file_error_json ~cwd ~raw_path:(Some path) ~target:visible_target
              ~fields:endpoint_fields ~error
        }
    in
    let run_read () =
      (* Docker keepers are always contained to their
         playground bundle on the host before any read-side I/O proceeds.
         The resolver-level sandbox_roots check is augmented by this
         strict containment so host FS cannot leak through Read
         while Execute is container-isolated. *)
      match check_read_file_target ~config ~meta read_target with
      | Error (refusal : Keeper_alerting_path.path_refusal) ->
        refused refusal.failure_class refusal.message
      | Ok () ->
        (* Default-cwd initialization belongs to execution, not to path
           resolution. *)
        if Option.is_none cwd then
          ignore (Keeper_alerting_path.ensure_sandbox_bundle ~config ~meta);
        let timeout_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read () in
        let result =
          match source with
          | Some confined ->
            let* bytes = Keeper_sandbox_read_backend.read_raw_prefix
              ?read_authority ?turn_sandbox_factory ~config ~meta ~host_path:target
              ~max_bytes:(Keeper_memory_file.max_bytes + 1) ~timeout_sec () in
            if String.length bytes > Keeper_memory_file.max_bytes then
              Error (Keeper_sandbox_read_backend.Read_refused
                       (Printf.sprintf "source exceeds the memory file limit of %d bytes"
                          Keeper_memory_file.max_bytes))
            else
              let source_fields =
                [ "source_path", `String (Keeper_alerting_path.confined_relative_path confined)
                ; "source_sha256", `String (Keeper_memory_file.digest bytes |> Keeper_memory_file.digest_to_wire)
                ] in
              Ok (payload_of_slice ~source_fields ~first_line:1 ~scan_complete:true bytes)
          | None ->
            let read_file = match read_authority with
              | None -> Keeper_sandbox_read_runner.read_file
              | Some authority -> Keeper_sandbox_read_backend.read_file ~read_authority:authority in
            let+ body = read_file ?turn_sandbox_factory ~start_line:window.start_line
              ~config ~meta ~host_path:target ~max_bytes ~timeout_sec () in
            payload_of_slice ~first_line:window.start_line ~scan_complete:(String.length body < max_bytes) body
        in
        (match result with
         | Error (Keeper_sandbox_read_backend.Missing_file error) -> missing_file error
         | Error (Keeper_sandbox_read_backend.Not_a_file detail) ->
           read_failed Tool_result.Policy_rejection detail
         | Error (Keeper_sandbox_read_backend.Read_refused detail) ->
           read_failed Tool_result.Policy_rejection detail
         | Error (Keeper_sandbox_read_backend.Read_failed detail) ->
           read_failed Tool_result.Runtime_failure detail
         | Ok attempt -> attempt)
    in
    (match run_read () with
     | Read_succeeded { payload; returned_lines } ->
       let execution = Keeper_tool_execution.success_data payload in
       (match workspace_file with
        | Some confined ->
          Keeper_tool_execution.with_file_target
            (Keeper_file_target.read confined ~window ~returned_lines)
            execution
        | None -> execution)
     | Read_refused { failure_class; payload } ->
       Keeper_tool_execution.failure ~class_:failure_class payload))
;;

let handle_read_file_with_outcome ~fits_ceiling ~turn_sandbox_factory ~config ~meta ~args =
  handle_read_file ~fits_ceiling ~read_authority:None ~turn_sandbox_factory ~config ~meta ~args
;;

let handle_read_file_with_authority
      ~fits_ceiling ~read_authority ~turn_sandbox_factory ~config ~meta ~args =
  handle_read_file
    ~fits_ceiling ~read_authority:(Some read_authority) ~turn_sandbox_factory ~config ~meta
    ~args
;;
