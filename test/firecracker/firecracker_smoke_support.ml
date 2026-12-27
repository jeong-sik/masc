(* Guest observations shared by the lifecycle and network stages. *)
open Masc
module Turn = Keeper_turn_sandbox_runtime
module Remote = Keeper_sandbox_remote
module Profile = Keeper_types_profile_sandbox

let timeout_sec = 30.
let keeper_name = "firecracker-proof"
let peer_name = "firecracker-peer"
let backend = Keeper_microvm_backend.Firecracker
let require label = function
  | Ok result -> result
  | Error detail -> failwith (label ^ ": " ^ detail)

let expect label holds = if not holds then failwith label
let report label = Printf.printf "Firecracker PASS %s\n%!" label

let stop_guest ~config ~keeper_name () =
  Turn.teardown_keeper_sandbox_by_name ~timeout_sec ~config ~keeper_name
    ~backend:Keeper_sandbox.Micro_vm ~microvm_backend:backend () |> require "stop"
;;

let remove_disk ~base_path ~keeper_name () =
  Turn.remove_keeper_volumes_by_name ~timeout_sec ~base_path ~keeper_name
    ~backend:Keeper_sandbox.Micro_vm ~microvm_backend:backend ()
;;

let host_socket endpoint =
  match Remote.transport endpoint with
  | Remote.Microvm { delivery=Remote.Agent_socket {host_socket; connection=Firecracker_vsock; _}; _ } ->
    host_socket
  | Remote.Microvm { delivery=Remote.Agent_socket {connection=Published_socket; _}; _ }
  | Remote.Microvm { delivery=Remote.Exec_per_request _; _ }
  | Remote.Openssh _ | Remote.Docker_exec _ -> failwith "the Keeper did not use Firecracker vsock"
;;

let command ?stdin_content ?(exit = 0) endpoint argv =
  let receipt = ref None in
  let run = Remote.runner ~on_receipt:(fun r -> receipt := Some r) ~timeout_sec endpoint in
  match run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content
          ~argv ~env:[||] ~cwd:None with
  | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> failwith reason
  | Masc_exec.Sandbox_target.Ran { status; stdout; stderr; _ } ->
    (match !receipt with
     | Some (Remote.Execution_observed (_, trailer)) ->
       expect (Printf.sprintf "guest %s ended with %s (expected %d), or missing trailer"
         (match argv with [] -> "command" | name :: _ -> name)
         (Process_exit_text.short status) exit)
         (status = Unix.WEXITED exit && trailer.exit = Some exit && not trailer.timed_out
          && trailer.shim_error = None)
     | None | Some (Remote.Execution_unavailable _) -> failwith "missing execution receipt");
    stdout, stderr

(* Observe the guest kernel through the same shim used for Keeper commands.
   A working vsock connection alone says nothing about guest IP networking. *)
let check_closed_network endpoint =
  let open Yojson.Safe.Util in
  let ip args =
    let out, _ = command endpoint ("ip" :: "-j" :: args) in
    Yojson.Safe.from_string out |> to_list
  in
  (match ip ["link"; "show"] with
   | [link] ->
     let flags = member "flags" link |> to_list |> List.map to_string in
     expect "the only guest interface must be active loopback"
       (List.mem "LOOPBACK" flags && List.mem "UP" flags)
   | [] | _ :: _ :: _ -> failwith "expected exactly one loopback device");
  expect "a closed guest has a default route" (ip ["route"; "show"; "default"] = [])
;;
