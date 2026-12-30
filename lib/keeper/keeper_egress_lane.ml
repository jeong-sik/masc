open Result.Syntax

(* Asked once, when the lane starts: a policy lane does not start without the
   workspace's runtime.toml. After that only the contents are read, and a file
   that vanishes mid-lane is a read failure, which the caller already knows how
   to hold. *)
let resolve_config_path ~base_path ~keeper_name =
  Keeper_sandbox_runtime_toml.path ~base_path
  |> Option.to_result
       ~none:
         (Printf.sprintf
            "egress_runtime_config_missing: keeper %s is in the policy lane and \
             runtime.toml is unavailable, so what it may reach is unknown"
            keeper_name)
;;

let read_allowlist ~config_path ~keeper_name =
  let* runtime_config =
    Keeper_sandbox_runtime_toml.read config_path
    |> Result.map_error
         (Printf.sprintf "egress_runtime_config_invalid: keeper %s: %s" keeper_name)
  in
  (* No table is an empty allowlist rather than a failure. Omitting it is a
     coherent way to say "reaches nothing", and it is what a listener with no
     rules does anyway; refusing here would make the two spellings disagree. *)
  match
    Egress_allowlist.for_keeper runtime_config.Runtime_schema.egress_allowlists ~keeper_name
  with
  | None -> Ok []
  | Some entry -> Ok entry.Egress_allowlist.allow
;;

(* Pin the source once, then read it for each CONNECT. Serializing the reads
   prevents an older parse finishing after an edit and becoming the last
   good rule set. A first read failure cannot start a listener. *)
let open_rules ~base_path ~keeper_name ~on_unreadable =
  let* config_path = resolve_config_path ~base_path ~keeper_name in
  let* initial = read_allowlist ~config_path ~keeper_name in
  let last_good = ref initial and reading = Eio.Mutex.create () in
  let rules () =
    Eio.Mutex.use_ro reading @@ fun () ->
    match read_allowlist ~config_path ~keeper_name with
    | Ok rules ->
      last_good := rules;
      { Egress_proxy_net.rules; freshness = Fresh }
    | Error detail ->
      on_unreadable detail;
      { Egress_proxy_net.rules = !last_good; freshness = Serving_last_good }
  in
  Ok (List.length initial, rules)
;;

type socket = { path : string; device : int; inode : int }

type endpoint =
  { transport : Keeper_microvm_backend.policy_transport
  ; socket : socket
  ; auth : string
  }

(* Both guests are given the same address: their agent listens there and
   relays to the listener. *)
let guest_environment ~auth =
  Egress_proxy_decision.client_env
    ~proxy_url:
      (Egress_proxy_decision.proxy_url
         ~proxy_auth:(Some auth)
         ~host:"127.0.0.1"
         ~port:Exec_ssh_protocol.Relay.policy_port)
;;

let client_stream : Keeper_microvm_backend.policy_transport -> Egress_proxy_net.client_stream =
  function
  | Mounted_socket -> Blocks
  | Guest_vsock -> Raw
;;

let listen_backlog = 16
let request_line_read_timeout_s = 10.0

(* macOS takes 103 bytes for the whole path, and the private folder uses most
   of them. *)
let socket_name_bytes = 8

(* The runtime shows the socket to the guest with this mode, and the guest's
   agent connects after it has dropped root. The folder keeps other users of
   the host out. *)
let mounted_socket_permissions = 0o666
let auth_bytes = 24

type listener_change = Keep_listener | Restart_lane | Unsupported_policy

let listener_change ~(backend : Keeper_microvm_backend.t option)
    ~(mode : Keeper_types_profile_sandbox.network_mode) endpoint =
  match mode, endpoint with
  | (Network_none | Network_inherit), None -> Keep_listener
  | (Network_none | Network_inherit), Some _ -> Restart_lane
  | Network_policy, current ->
    match Option.bind backend Keeper_microvm_backend.policy_transport, current with
    | None, _ -> Unsupported_policy
    | Some wanted, Some { transport; _ } when transport = wanted -> Keep_listener
    | Some _, (Some _ | None) -> Restart_lane
;;

let with_listener ~net ~(transport : Keeper_microvm_backend.policy_transport) ~slot serve =
  Eio.Switch.run @@ fun sw ->
  (* A private path no earlier guest was given: Firecracker connects to it
     through its own v_PORT link, an Apple guest has it mounted. Eio unlinks
     it when this switch closes. *)
  let path =
    Filename.concat
      (Runtime_process_folder.temp_dir ())
      (Random_id.prefixed ~prefix:"eg-" ~bytes:socket_name_bytes)
  in
  let socket = Eio.Net.listen ~sw ~backlog:listen_backlog net (`Unix path) in
  (match transport with
   | Guest_vsock -> ()
   | Mounted_socket -> Unix.chmod path mounted_socket_permissions);
  let info = Unix.lstat path in
  if info.st_kind <> Unix.S_SOCK || info.st_uid <> Unix.geteuid ()
  then failwith "egress listener is not a socket owned by the server";
  let endpoint =
    { transport
    ; socket = { path; device = info.st_dev; inode = info.st_ino }
    ; auth = Random_id.hex ~bytes:auth_bytes
    }
  in
  let published = Some endpoint in
  Atomic.set slot published;
  Fun.protect
    ~finally:(fun () ->
      (* A replacement listener owns its own registration. *)
      ignore (Atomic.compare_and_set slot published None : bool))
    (fun () -> serve endpoint socket)
;;
