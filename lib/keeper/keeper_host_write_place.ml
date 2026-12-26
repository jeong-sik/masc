open Result.Syntax
open Keeper_tool_shared_runtime
open Keeper_tool_filesystem_runtime_shared

type caller =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; turn_sandbox_factory : Keeper_sandbox_factory.t option
  ; publication_recovery : Keeper_publication_recovery_availability.turn_context
  ; continuation_channel : Keeper_continuation_channel.t option
  ; gate_context : (unit -> Keeper_gate.causal_context) option
  ; gate_grant : Keeper_gate.cycle_grant option
  }

type t =
  { caller : caller
  ; confined : Keeper_alerting_path.confined_path
  ; target : string
  ; shown : string
  }

let keeper_name place = place.caller.meta.name

let error_payload place message =
  error_json ~fields:[ "path", `String place.shown ] message
;;

let via_fields place =
  match place.caller.turn_sandbox_factory with
  | Some _ -> [ "via", `String Keeper_sandbox_runner.sandbox_backend_via ]
  | None -> []
;;

let projected effect_ =
  Result.map_error Keeper_alerting_path.path_effect_projection_error_to_string effect_
;;

let parent_scope ~parent_dir ~parent_components ~missing_parents =
  Keeper_alerting_path.path_effect_parent_scope
    ~parent_components
    ~resource:(Eio.Path.stat ~follow:true parent_dir)
    ~create_missing_parents:missing_parents
    ~created_directory_permissions:
      Keeper_tool_filesystem_runtime_write_target.created_directory_permissions
  |> projected
;;

let at caller ~endpoint ~raw_path write =
  match
    resolve_keeper_confined_write_path
      ~config:caller.config
      ~meta:caller.meta
      ~endpoint
      ~raw_path
  with
  | Error (refusal : Keeper_alerting_path.path_refusal) ->
    Keeper_tool_execution.failure ~class_:refusal.failure_class (error_json refusal.message)
  | Ok confined ->
    let place =
      { caller
      ; confined
      ; target = Keeper_alerting_path.confined_host_path confined
      ; shown = docker_path_of_confined ~keeper_name:caller.meta.name confined
      }
    in
    let write_in_the_sandbox () =
      let* () =
        Keeper_tool_filesystem_runtime_write_gate.check_invariant_sandbox_isolation
          ~turn_sandbox_factory:caller.turn_sandbox_factory
          ~confined
      in
      write place
    in
    (match
       Keeper_external_resource_lease.with_lease
         (Keeper_external_resource_lease.File_path place.target)
         write_in_the_sandbox
     with
     | None -> Keeper_tool_filesystem_remote_write.withdrawn ~path:place.shown
     | Some (Ok attempt) ->
       Keeper_tool_filesystem_runtime_publication.file_write_attempt_to_execution
         ~config:caller.config
         attempt
     (* An untyped string from the write: the sandbox isolation invariant,
        the parent chain, file permissions, the effect projection. It also
        carries refusals the caller could correct (a directory at the
        target, a non-regular append or patch target, a file in the parent
        path), which have no type to tell them apart yet; none reached the
        September 2026 ledger. Runtime_failure until they are typed. *)
     | Some (Error message) ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Runtime_failure
         (error_payload place message))
;;
