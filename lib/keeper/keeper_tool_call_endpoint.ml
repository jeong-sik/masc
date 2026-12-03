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

let resolve ~(config : Workspace.config) ~(meta : keeper_meta) ~requested =
  match meta.sandbox_profile, requested with
  | Remote_ssh, _ ->
    (match
       Keeper_sandbox_ssh.resolve_call_endpoint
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

type read_route =
  { authority : Keeper_sandbox_remote_lane.read_authority option
  ; named : string option
  }

let read_route ~config ~meta ~args captured =
  let open Result.Syntax in
  let* requested = requested_of_call args in
  match captured, requested with
  | Some _, None -> Ok { authority = captured; named = None }
  | Some _, Some requested ->
    Error
      { class_ = Tool_result.Policy_rejection
      ; detail =
          Printf.sprintf
            "endpoint_fixed_for_this_read: this read runs on the endpoint its caller captured, and the call named %s; omit endpoint"
            requested
      }
  | None, _ ->
    let* declaration = resolve ~config ~meta ~requested in
    (match declaration with
     | None -> Ok { authority = None; named = requested }
     | Some declaration ->
       Keeper_sandbox_remote_lane.ssh_read_authority ~config ~meta declaration
       |> Result.map (fun authority -> { authority = Some authority; named = requested })
       |> Result.map_error (fun detail ->
         { class_ = Tool_result.Dependency_unavailable; detail }))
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
  let* declaration = resolve ~config ~meta ~requested in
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
  Ok { endpoint; named = requested }
;;

let host_tree_write ~(meta : keeper_meta) ~args =
  let open Result.Syntax in
  let* requested = requested_of_call args in
  match requested with
  | None -> Ok ()
  | Some requested -> Error (requires_remote_ssh ~meta requested)
;;
