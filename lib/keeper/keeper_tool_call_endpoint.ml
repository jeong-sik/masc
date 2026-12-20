open Keeper_meta_contract
open Keeper_types_profile

type refusal =
  { class_ : Tool_result.tool_failure_class
  ; detail : string
  }

let requested = Keeper_tool_execute_typed_input.requested_endpoint

(* A turn runs on one sandbox profile, and the cwd and the dispatch of a call
   are that profile's. Naming an SSH endpoint from a Docker or microVM Keeper
   is a later layer (RFC
   a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call). *)
let requires_remote_ssh ~(meta : keeper_meta) requested =
  { class_ = Tool_result.Policy_rejection
  ; detail =
      Printf.sprintf
        "endpoint_requires_remote_ssh_sandbox: keeper %s runs sandbox_profile=%s, and only a keeper whose own sandbox is remote_ssh can name endpoint %s"
        meta.name
        (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile)
        requested
  }
;;

let requested_of_call args =
  requested args
  |> Result.map_error (fun detail -> { class_ = Tool_result.Policy_rejection; detail })
;;

let select ~(config : Workspace.config) ~(meta : keeper_meta) ~requested =
  match meta.sandbox_profile, requested with
  | Remote_ssh, _ ->
    (match
       Keeper_sandbox_ssh.select_call_endpoint
         ~base_path:config.base_path
         ~keeper_name:meta.name
         ~requested
     with
     | Ok endpoint -> Ok (Some endpoint)
     | Error (Keeper_sandbox_ssh.Endpoint_unavailable detail) ->
       Error { class_ = Tool_result.Dependency_unavailable; detail }
     | Error (Keeper_sandbox_ssh.Endpoint_refused detail) ->
       Error { class_ = Tool_result.Policy_rejection; detail })
  | (Docker | Micro_vm), None -> Ok None
  | (Docker | Micro_vm), Some requested -> Error (requires_remote_ssh ~meta requested)
;;

let resolve ~config ~meta ~requested =
  select ~config ~meta ~requested
  |> Result.map (Option.map (fun selection -> selection.Keeper_sandbox_ssh.declaration))
;;

(* A call that spells out the Keeper's own endpoint runs where a call that
   names nothing runs, so it names no other endpoint. *)
let another_endpoint ~base_path ~keeper_name = function
  | None -> None
  | Some name ->
    if Keeper_sandbox_ssh.is_own_endpoint ~base_path ~keeper_name name then None else Some name
;;

let result_field = "remote_endpoint"

let named_result_fields = function
  | Some name -> [ result_field, `String name ]
  | None -> []
;;

type read_route =
  { authority : Keeper_sandbox_remote_lane.read_authority option
  ; named : string option
  }

type read_plan =
  { named : string option
  ; workspace_root : string option
  ; declared_lookup :
      path:string -> cwd:string option ->
      (Keeper_sandbox_remote_lane.declared_lookup, string) result
  ; acquire : unit -> (Keeper_sandbox_remote_lane.read_authority option, refusal) result
  }

let plan_read ~config ~(meta : keeper_meta) ~args captured =
  let open Result.Syntax in
  let module Lane = Keeper_sandbox_remote_lane in
  let* requested = requested_of_call args in
  match captured, requested with
  | Some authority, None ->
    Ok
      { named = None
      ; workspace_root = Some (Lane.read_authority_workspace_root authority)
      ; declared_lookup = (fun ~path ~cwd ->
          Lane.with_read_authority_endpoint authority ~config ~meta (fun _ ->
            Ok (Lane.read_authority_declared_lookup_of_args authority ~path ~cwd)))
      ; acquire = (fun () -> Ok captured)
      }
  | Some _, Some requested ->
    Error
      { class_ = Tool_result.Policy_rejection
      ; detail =
          Printf.sprintf
            "endpoint_fixed_for_this_read: this read runs on the endpoint its caller captured, and the call named %s; omit endpoint"
            requested
      }
  | None, _ ->
    let* selection = select ~config ~meta ~requested in
    match selection with
    | None ->
      Ok
        { named = None
        ; workspace_root = None
        ; declared_lookup = (fun ~path:_ ~cwd:_ -> Ok Lane.Not_an_endpoint_spelling)
        ; acquire = (fun () -> Ok None)
        }
    | Some { declaration; named } ->
      let workspace_root =
        Keeper_sandbox_remote.keeper_root ~remote_root:declaration.remote_root ~keeper_name:meta.name in
      Ok
        { named
        ; workspace_root = Some workspace_root
        ; declared_lookup = (fun ~path ~cwd ->
            Ok (Lane.declared_lookup_of_endpoint declaration ~path ~cwd))
        ; acquire = (fun () ->
            Lane.ssh_read_authority ~config ~meta declaration
            |> Result.map Option.some
            |> Result.map_error (fun detail ->
              { class_ = Tool_result.Dependency_unavailable; detail }))
        }
;;

let read_route ~config ~meta ~args captured =
  let open Result.Syntax in
  let* plan = plan_read ~config ~meta ~args captured in
  let+ authority = plan.acquire () in
  { authority; named = plan.named }
;;

type write_route =
  { endpoint : Keeper_sandbox_remote.t
  ; named : string option
  }

let write_route ?turn_sandbox_factory ?approved_endpoint_matches ~(config : Workspace.config)
      ~(meta : keeper_meta) ~args () =
  let open Result.Syntax in
  let unavailable result =
    Result.map_error
      (fun detail -> { class_ = Tool_result.Dependency_unavailable; detail })
      result
  in
  let* requested = requested_of_call args in
  let* selection = select ~config ~meta ~requested in
  let declaration, named =
    match selection with
    | None -> None, None
    | Some { declaration; named } -> Some declaration, named
  in
  let* () =
    match approved_endpoint_matches, declaration with
    | None, (Some _ | None) -> Ok ()
    | Some matches, Some endpoint when matches endpoint -> Ok ()
    | Some _, (Some _ | None) ->
      Error { class_ = Tool_result.Policy_rejection
            ; detail = "The current endpoint does not match the approved write."
            }
  in
  let* endpoint =
    match declaration with
    | Some declaration ->
      unavailable
        (Keeper_sandbox_remote_lane.ssh_endpoint
           ~access:Keeper_sandbox_remote.Read_write ~config ~meta declaration)
    (* No SSH declaration decides this call: the lane finds the endpoint
       that owns the Keeper's tree, a microVM guest. *)
    | None ->
      let cwd = Keeper_sandbox.host_root_abs_of_meta ~config meta in
      unavailable (Keeper_sandbox_remote_lane.endpoint ?turn_sandbox_factory ~config ~meta ~cwd ())
  in
  Ok { endpoint; named }
;;

let host_tree_write ~(meta : keeper_meta) ~args =
  let open Result.Syntax in
  let* requested = requested_of_call args in
  match requested with
  | None -> Ok ()
  | Some requested -> Error (requires_remote_ssh ~meta requested)
;;

module Descriptor = Keeper_tool_descriptor

(* Every handler is listed, so a new one says here whether its calls can
   name an endpoint. *)
let handler_settles_endpoint = function
  | Descriptor.Tool_execute
  | Descriptor.Tool_search_files
  | Descriptor.Tool_read_file
  | Descriptor.Tool_edit_file
  | Descriptor.Tool_write_file -> true
  | Descriptor.Tool_lane_addon (_ : Lane_addon_tool_export.t)
  | Descriptor.Tool_lane_status
  | Descriptor.Tool_tools_list
  | Descriptor.Tool_capability_search
  | Descriptor.Tool_context_status
  | Descriptor.Tool_peer_artifact
  | Descriptor.Tool_artifact_read
  | Descriptor.Tool_skill_validate
  | Descriptor.Tool_identity_link
  | Descriptor.Tool_identity_resource
  | Descriptor.Tool_artifact_draft
  | Descriptor.Tool_artifact_publish
  | Descriptor.Tool_skill_publish
  | Descriptor.Tool_skill_update
  | Descriptor.Tool_workspace_memory_read
  | Descriptor.Tool_memory_search
  | Descriptor.Tool_memory_select
  | Descriptor.Tool_memory_retract
  | Descriptor.Tool_memory_write
  | Descriptor.Tool_constitution_write
  | Descriptor.Tool_constitution_read
  | Descriptor.Tool_constitution_remove
  | Descriptor.Tool_wiki_search
  | Descriptor.Tool_wiki_read
  | Descriptor.Tool_surface_read
  | Descriptor.Tool_surface_post
  | Descriptor.Tool_surface_react
  | Descriptor.Tool_surface_start_thread
  | Descriptor.Tool_surface_slack_session
  | Descriptor.Tool_ide_annotate
  | Descriptor.Tool_voice_dispatch
  | Descriptor.Tool_task_dispatch
  | Descriptor.Tool_board_dispatch
  | Descriptor.Tool_masc_task_dispatch
  | Descriptor.Tool_masc_plan_dispatch
  | Descriptor.Tool_masc_run_dispatch
  | Descriptor.Tool_masc_agent_dispatch
  | Descriptor.Tool_masc_workspace_dispatch
  | Descriptor.Tool_masc_misc_dispatch
  | Descriptor.Tool_web_search
  | Descriptor.Tool_web_fetch
  | Descriptor.Tool_browser_tabs
  | Descriptor.Tool_browser_read
  | Descriptor.Tool_browser_session
  | Descriptor.Tool_browser_goto
  | Descriptor.Tool_browser_act
  | Descriptor.Tool_browser_interact
  | Descriptor.Tool_masc_agent_timeline_dispatch
  | Descriptor.Tool_masc_schedule_dispatch
  | Descriptor.Tool_keeper_fork_dispatch
  | Descriptor.Tool_keeper_check_dispatch
  | Descriptor.Tool_keeper_job_dispatch
  | Descriptor.Tool_keeper_code_query_dispatch
  | Descriptor.Tool_analyze_image
  | Descriptor.Tool_generate_image
  | Descriptor.Tool_masc_file_dispatch
  | Descriptor.Tool_masc_fusion_decision
  | Descriptor.Tool_masc_fusion_dispatch
  | Descriptor.Tool_masc_fusion_status
  | Descriptor.Tool_masc_keeper_dispatch
  | Descriptor.Tool_masc_local_runtime_dispatch
  | Descriptor.Tool_masc_wiki_dispatch
  | Descriptor.Tool_music_render
  | Descriptor.Tool_read_image
  | Descriptor.Tool_receipt_wait -> false
;;

let named_by_logged_call ~base_path ~keeper_name ~tool_name input =
  match Keeper_tool_descriptor_resolution.descriptor_for_tool_name tool_name with
  | Some descriptor when handler_settles_endpoint descriptor.Descriptor.runtime_handler ->
    (match requested input with
     | Ok named -> another_endpoint ~base_path ~keeper_name named
     (* The handler refuses a malformed [endpoint] before it reaches
        anything, so that call named none. *)
     | Error (_ : string) -> None)
  | Some (_ : Descriptor.t) | None -> None
;;
