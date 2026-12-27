(* Resolve the route before the launcher can replace a running guest.
   Only the launch request carries the credential. We remember the path
   of a policy listener because its lifetime can be shorter than the VM's. *)
open Keeper_turn_sandbox_runtime_start_failure

type t =
  | Closed
  | Tap of Ipaddr.t
  | Policy of { socket : Keeper_egress_lane.vsock; auth : string }

let listener ~base_path ~keeper_name =
  Keeper_turn_sandbox_runtime_container.bound_egress_proxy ~base_path ~keeper_name
;;

let resolve ~base_path ~keeper_name (mode : Keeper_types_profile_sandbox.network_mode) =
  match mode with
  | Network_none -> Ok Closed
  | Network_inherit ->
    (match Keeper_turn_sandbox_runtime_boot.microvm_boot_nameserver
             ~backend:Keeper_microvm_backend.Firecracker ~network_mode:mode with
     | Ok (Some ip) -> Ok (Tap ip)
     | Ok None -> Error (Network_unexpressible "Firecracker TAP needs a nameserver")
     | Error detail -> Error (Network_unexpressible detail))
  | Network_policy ->
    (match listener ~base_path ~keeper_name with
     | Some { address = Vsock socket; auth } -> Ok (Policy { socket; auth })
     | None | Some { address = Tcp _; _ } ->
       Error (Policy_network_unavailable
         "Firecracker policy needs this Keeper's live vsock proxy. Start its policy lane."))
;;

let fields = function
  | Closed -> [ "dns", `Null ]
  | Tap ip -> [ "dns", `String (Ipaddr.to_string ip) ]
  | Policy { socket; auth } ->
    let port = Exec_ssh_protocol.Relay.policy_port in
    let proxy_url = Egress_proxy_decision.proxy_url
        ~proxy_auth:(Some auth) ~host:"127.0.0.1" ~port in
    let env = Egress_proxy_decision.client_env ~proxy_url
      |> List.map (fun (key, value) -> key, `String value) in
    [ "dns", `Null
    ; "policy", `Assoc [ "socket", `String socket.path; "port", `Int port; "env", `Assoc env ]
    ]
;;

let policy_socket = function
  | Closed | Tap _ -> None
  | Policy { socket; _ } -> Some socket
;;

(* Recheck the actual route on warm turns and diagnostic reads, which do
   not go through launcher ensure. Inventory and stop must remain available
   when this link is missing. Never probe with an empty CONNECT request. *)
let check ?host_socket ~base_path ~keeper_name = function
  | None -> Ok ()
  | Some expected ->
    match listener ~base_path ~keeper_name with
    | Some { address = Vsock socket; _ } when socket == expected ->
      (try
         let info = Unix.lstat socket.path in
         if info.st_kind <> Unix.S_SOCK || info.st_dev <> socket.device
            || info.st_ino <> socket.inode || info.st_uid <> Unix.geteuid ()
         then Error "Firecracker policy socket changed"
         else match host_socket with
           | None -> Ok ()
           | Some uds ->
             let link = Printf.sprintf "%s_%d" uds Exec_ssh_protocol.Relay.policy_port in
             if Unix.readlink link = socket.path then Ok ()
             else Error "Firecracker policy socket link changed"
       with Unix.Unix_error (error, call, _) ->
         Error (Printf.sprintf "Firecracker policy route unavailable: %s: %s"
           call (Unix.error_message error)))
    | Some { address = (Tcp _ | Vsock _); _ } | None ->
      Error "Firecracker policy listener is gone or changed"
;;
