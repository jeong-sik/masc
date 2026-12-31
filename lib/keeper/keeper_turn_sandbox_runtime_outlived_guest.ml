open Keeper_meta_contract
open Keeper_turn_sandbox_runtime_record
open Keeper_turn_sandbox_runtime_container
open Keeper_turn_sandbox_runtime_start_failure
open Keeper_turn_sandbox_runtime_apple

(* The owner is held from the question to the end of the replacement, so
   several reads of one Keeper's files replace its guest once: the later ones
   find an agent of this build. *)
let replace_apple_guest ~timeout_sec ~start_timeout_sec (t : t) =
  let open Result.Syntax in
  let container_name = keeper_vm_name t in
  with_apple_lifecycle_scope ~keeper_name:t.meta.name ~unavailable:Runtime_context_unavailable
    (fun ~fs ~scope ->
      let* observed = read_apple_guest ~timeout_sec ~container_name in
      match observed with
      | Apple_absent | Apple_stopped _ -> Ok ()
      | Apple_running _ ->
        let asked =
          Keeper_microvm_agent_socket.check_agent
            ~host_socket:
              (Keeper_microvm_agent_socket.host_path ~base_path:t.config.base_path
                 ~guest_name:container_name)
            ~expected:{ Keeper_guest_socket.uid = t.uid; gid = t.gid }
            ~connect_budget_sec:
              (Float.min timeout_sec
                 (float_of_int Keeper_sandbox_microvm.remote_connect_timeout_sec))
            ~budget_sec:timeout_sec
        in
        (match asked with
         | Keeper_microvm_agent_socket.Agent_answered -> Ok ()
         | Keeper_microvm_agent_socket.Agent_refused (Keeper_guest_socket.Other_source _) ->
           (* The start a Keeper's command takes. It checks whose guest this is
              and that the shim on disk is this server's before it stops one. *)
           let started =
             start_apple_microvm_container ~fs ~scope ~timeout_sec:start_timeout_sec t
           in
           Keeper_guest_start_failure.record ~base_path:t.config.base_path
             ~keeper_name:t.meta.name ~endpoint:container_name
             (Result.map_error microvm_start_failure_message started);
           Result.map (fun (_ : string) -> ()) started
         | Keeper_microvm_agent_socket.Agent_refused
             ( Keeper_guest_socket.Root_writable | Keeper_guest_socket.Other_owner _
             | Keeper_guest_socket.New_privileges_allowed )
         | Keeper_microvm_agent_socket.Agent_unusable _
         | Keeper_microvm_agent_socket.Check_unavailable _ ->
           Error (Agent_unchecked (Keeper_microvm_agent_socket.agent_check_message asked))))
;;

let replace_guest_of_another_build ~timeout_sec (t : t) =
  match t.meta.sandbox_profile, t.meta.microvm_backend with
  | Keeper_types_profile_sandbox.Micro_vm, Some Keeper_microvm_backend.Apple_container ->
    replace_apple_guest ~timeout_sec
      ~start_timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ())
      t
    |> Result.map_error microvm_start_failure_message
  (* A Firecracker guest belongs to the server process that booted it, and the
     others run the shim on disk for each request. *)
  | ( Keeper_types_profile_sandbox.Micro_vm
    , ( Some
          ( Keeper_microvm_backend.Firecracker | Keeper_microvm_backend.Nerdctl_kata
          | Keeper_microvm_backend.Microsandbox )
      | None ) )
  | (Keeper_types_profile_sandbox.Docker | Keeper_types_profile_sandbox.Remote_ssh), _ -> Ok ()
;;
