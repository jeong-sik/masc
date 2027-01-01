(** Framed exec-shim transport for OpenSSH, microVM agents, container exec and
    Docker Observe. Transport identity remains explicit in reports and errors.
    Docker uses already mapped guest paths and preserves its output paths;
    its shared host mounts permit only the filesystem-and-network Observe
    mode through this transport. *)

open Result.Syntax

type openssh =
  { endpoint : Exec_ssh_endpoint.t
  ; workspace_keeper : Keeper_id.Keeper_name.t option
  ; ssh_bin : string
  ; identity_file : string
  ; known_hosts_file : string
  }

type container_exec =
  { prefix : string list
  ; probe_prefix : string list option
  ; container_name : string
  ; shim_path : string
  }

type agent_socket =
  { host_socket : string
  ; expected : Keeper_guest_socket.expected
  ; connection : Keeper_guest_socket.connection
  }

type microvm_delivery =
  | Exec_per_request of
      { prefix : string list
      ; probe_prefix : string list option
      }
  | Agent_socket of agent_socket

type microvm =
  { container_name : string
  ; shim_path : string
  ; delivery : microvm_delivery
  }

type transport =
  | Openssh of openssh
  | Microvm of microvm
  | Docker_exec of container_exec

(* The remote command names the shim and nothing from the request, whose data
   travels only in the framed stdin protocol, never in the transport argv.
   This is the name an endpoint without a tenant installs it under. *)
let shim_command = "masc-exec-shim"
let probe_flag = "--probe"

(* What an OpenSSH machine prints before the shim reads its request. ssh
   takes the request bytes as soon as it starts, before it has connected, so
   having written them says nothing. This line says the connection is open and
   the machine's shell runs. *)
let ready_line = "ready"

let lane_prefix = function
  | Openssh _ -> "remote_ssh"
  | Microvm _ -> "microvm_remote"
  | Docker_exec _ -> "docker_observe"
;;

let microvm_guest_local_unavailable_reason =
  "microvm_guest_local_ownership_unverified: the work volume may be shared across workspaces; guest_local is unavailable"
;;

let terminal_mode_unavailable_reason =
  "terminal_mode_unavailable: only the operator's own terminal opens a machine's devices"
;;

type dispatch_purpose = Keeper_command | File_attribution

(* ── What the lane last did ─────────────────────────────────────────────
   Each arm below is one return branch of [runner]: the class is decided
   where the branch is, never read back out of the message text. The record
   is a projection kept with the endpoint's shared state for the life of
   this process, under the name of the Keeper whose lane sent it. A restart
   empties it. *)
type dispatch_failure =
  | Not_sent
  | Local_timeout
  | Remote_timeout
  | Transport_failed
  | Shim_refused
  | Trailer_disagreement

type dispatch_record =
  | Payload_finished of
      { at : float
      ; status : Unix.process_status
      }
  | Dispatch_failed of
      { at : float
      ; failure : dispatch_failure
      ; detail : string
      }

type boot_change = Boot_unreported | Boot_first | Boot_unchanged | Boot_changed

type boot_observation =
  { boot_id : string option
  ; change : boot_change
  ; last_changed_at : float option
  }

type probe_report =
  | Probe_not_asked
  | Probe_answered of
      { major : Exec_ssh_protocol.major
      ; capabilities : string list
      ; release : string option
      ; source_identity : Source_identity.t option
      ; observed_at : float
      ; boot : boot_observation
      }
  | Probe_failed of
      { at : float
      ; detail : string
      }

type lane_report =
  { lane : string
  ; endpoint : string
  ; probe : probe_report
  ; last_dispatch : dispatch_record option
  }

(* What one answered [--probe] said, kept whole so that no reader sees a
   protocol major from one probe beside a release from another. [observed_at]
   is when this process got the answer: the answer is kept for the life of the
   process, so a reader that shows the release must also be able to show how
   old that reading is. *)
type probe_answer =
  { major : Exec_ssh_protocol.major
  ; capabilities : string list
  ; release : string option
  ; source_identity : Source_identity.t option
  ; observed_at : float
  ; boot_id : string option
  }

type probe_observations =
  { latest : probe_report
  ; previous_boot_id : string option
  ; last_boot_change_at : float option
  }

(* Why an endpoint did not pass its preflight. What the endpoint answered
   stands for a while; a check it did not answer says nothing about the next
   one. *)
type preflight_failure =
  | Preflight_refused of string
  | Preflight_unanswered of string
  | Preflight_other_build of string

let preflight_failure_text = function
  | Preflight_refused text | Preflight_unanswered text | Preflight_other_build text -> text
;;

let map_preflight_failure_text f = function
  | Preflight_refused text -> Preflight_refused (f text)
  | Preflight_unanswered text -> Preflight_unanswered (f text)
  | Preflight_other_build text -> Preflight_other_build (f text)
;;

let preflight_failure_name = function
  | Preflight_refused _ -> "refused"
  | Preflight_unanswered _ -> "unanswered"
  | Preflight_other_build _ -> "other_build"
;;

type probe_completion =
  { requests_before_start : int
  ; result : (Exec_ssh_protocol.major, preflight_failure) result
  }

type shared_state =
  { semaphore : Eio.Semaphore.t
  ; workspace_channels : Eio.Semaphore.t option
  ; workspace_trace : Keeper_workspace_trace.t
  ; probe_lock : Cross_context_mutex.t
    (* A probe must finish before the next probe for this endpoint begins.
       Otherwise a delayed older response can make a boot comparison run
       backwards. The lock is shared with both Eio and non-Eio callers. *)
  ; probe_completion : probe_completion option Atomic.t
    (* Each completed probe publishes a fresh object under [probe_lock]. A
       normal waiter may reuse a completion observed while waiting. A forced
       waiter may reuse only a probe that began after its own request. A
       cancelled probe does not publish a completion. *)
  ; probe_requests : int Atomic.t
    (* Request order is process-local and is not an observation timestamp. *)
  ; first_dispatch_logged : bool Atomic.t
  ; probe_answer : probe_answer option Atomic.t
    (* What the endpoint's shim answered to [--probe], kept for the life of
       this process once asked; [None] until a probe has answered.
       The major frames every request to this endpoint, so a shim one release
       behind or ahead of this server keeps running instead of refusing every
       frame, and the first dispatch asks. [release] is the MASC release the
       shim was built from: [None] from a shim built before
       the field existed. A shim replaced in place, as the microVM guest's is
       through its host mount, reaches this endpoint's next request but not
       this cache: the answer is asked again only when the preflight cache is
       cleared or the process restarts. *)
  ; probe_observations : probe_observations Atomic.t
    (* One atomic latest result, plus the last comparable boot observation.
       Failures do not erase the last boot, and cannot be hidden by the
       separate protocol-negotiation cache. *)
  ; last_dispatches : (string * dispatch_record) list Atomic.t
    (* Each Keeper's most recent dispatch, under the Keeper's name. *)
  ; ssh_connection : Keeper_ssh_connection.t option Atomic.t
    (* The connection for this SSH principal. A conventional shell shares
       one across the endpoint. Each pool Keeper has its own.
       [None] until the first of them, and always on another transport. *)
  ; ssh_probe_session : Eio.Semaphore.t
    (* One [--probe] at a time on that connection. A probe whose caller has
       left keeps the session until its ssh is gone. *)
  }

(* Runner values are rebuilt per typed dispatch, while the active-request
   ceiling is endpoint-scoped across Keepers. Keep admission at that same
   scope; sshd connection admission remains the remote operator's policy. This is a
   module-global registry, so Stdlib.Mutex is the correct guard; no yielding
   work or logging happens while it is held. *)
(* Workspace, full transport declaration, request root, allowed environment,
   connection timeout and session ceiling. All are part of the hash key. *)
type endpoint_identity = string * transport * string * string list * int * int

(* These immutable values bind probes, negotiated major and admission to the
   endpoint and transport that produced them. Names alone survive a host or
   policy edit and cannot identify those observations. Credential references
   are paths: replacing their contents is not a new observation identity. An
   OpenSSH connection reads those contents itself before every command. *)
let shared_states : (endpoint_identity, shared_state) Hashtbl.t = Hashtbl.create 8
let shared_states_mu = Stdlib.Mutex.create ()

let openssh_identity ~base_path (o : openssh) : endpoint_identity =
  (* Neither preference of a pool changes a connection parameter. Keep the
     cached observations and admission budget while an operator toggles them. *)
  let o =
    match o.endpoint.channel with
    | Shell -> o
    | Firecracker_pool _ ->
      { o with endpoint =
          { o.endpoint with
            channel = Firecracker_pool { default_for_new_keepers = false; internet = false } } }
  in
  base_path, Openssh o, Exec_ssh_endpoint.effective_remote_root o.endpoint,
  o.endpoint.env_allowlist,
  o.endpoint.connect_timeout_sec, o.endpoint.max_concurrent_sessions
;;

let shared_state identity =
  let rec find_or_create ((base_path, transport, _, _, _, max_concurrent_sessions) as identity : endpoint_identity) =
    match Hashtbl.find_opt shared_states identity with
    | Some state -> state
    | None ->
      let semaphore, workspace_channels =
        match transport with
        | Openssh ({ workspace_keeper = Some _; _ } as o) ->
          (* Bound channels on this Keeper's own master, including channels
             waiting for a VM. Commands also share the endpoint limit. *)
          let pool = openssh_identity ~base_path { o with workspace_keeper = None } in
          (find_or_create pool).semaphore, Some (Eio.Semaphore.make max_concurrent_sessions)
        | Openssh { workspace_keeper = None; _ } | Microvm _ | Docker_exec _ ->
          Eio.Semaphore.make max_concurrent_sessions, None
      in
      let state =
        { semaphore
        ; workspace_channels
        ; workspace_trace = Keeper_workspace_trace.create ()
        ; probe_lock = Cross_context_mutex.create ()
        ; probe_completion = Atomic.make None
        ; probe_requests = Atomic.make 0
        ; first_dispatch_logged = Atomic.make false
        ; probe_answer = Atomic.make None
        ; probe_observations = Atomic.make
            { latest = Probe_not_asked; previous_boot_id = None; last_boot_change_at = None }
        ; last_dispatches = Atomic.make []
        ; ssh_connection = Atomic.make None
        ; ssh_probe_session = Eio.Semaphore.make 1
        }
      in
      Hashtbl.add shared_states identity state;
      state
  in
  Stdlib.Mutex.protect shared_states_mu (fun () -> find_or_create identity)
;;

(* Whose requests an endpoint value sends. A Keeper's lane carries that
   Keeper's GitHub login and commit names and is jailed below its own root. A
   group check run (RFC "A production template brings qualified desks and
   typed checks", D3) belongs to no Keeper: it carries neither, and each
   request names its own root. The index keeps the Keeper-only accessors
   total: they take [keeper_lane remote] and never see a check run. *)
type keeper_lane = [ `Keeper_lane ]
type check_lane = [ `Check_lane ]

type keeper_identity =
  { keeper_name : string
  ; gh_config_dir : string
  ; injected_env : (string * string) list
    (* Server-authored env beyond the two every lane injects: what the
       endpoint's runtime was given and must be told about (a guest's
       config mount). Never caller-supplied, so never under the allowlist. *)
  }

type _ principal =
  | Keeper_principal : keeper_identity -> keeper_lane principal
  | Check_principal : check_lane principal

type 'lane remote =
  { name : string
  ; transport : transport
  ; remote_root : string
  ; env_allowlist : string list
  ; connect_timeout_sec : int
  ; base_path : string
  ; principal : 'lane principal
  ; identity : endpoint_identity
  ; shared : shared_state
  }

type t = keeper_lane remote
type check_box = check_lane remote

(* A tool prepares its target before it builds the runner. Its SSH probe
   and the check commands each have a shorter switch. Keep the handoff
   with the tool, keyed by the fully bound endpoint so siblings and other
   Keepers cannot release it. A child fiber cannot re-open a closed scope. *)
type probe_hold =
  { target : shared_state
  ; until : unit Eio.Promise.t
  ; end_probe : unit Eio.Promise.u
  }

let dispatch_holds : probe_hold list option Atomic.t Eio.Fiber.key = Eio.Fiber.create_key ()

let release_holds holds = List.iter (fun hold -> Eio.Promise.resolve hold.end_probe ()) holds

let with_workspace_dispatch ?(fresh = false) f =
  match Fs_compat.execution_context () with
  | Non_eio -> f ()
  | Eio_fiber ->
    match Eio.Fiber.get dispatch_holds with
    | Some holds when not fresh && Option.is_some (Atomic.get holds) -> f ()
    | None | Some _ ->
      let holds = Atomic.make (Some []) in
      Fun.protect
        ~finally:(fun () -> Option.iter release_holds (Atomic.exchange holds None))
        (fun () -> Eio.Fiber.with_binding dispatch_holds holds f)
;;

let replace_hold target next =
  match Eio.Fiber.get dispatch_holds with
  | None -> None
  | Some holds ->
    let replaced =
      Lockfree_atomic.update_with_commit holds (function
        | None -> { next_state = None; result = None }
        | Some active ->
          let previous, others = List.partition (fun h -> h.target == target) active in
          let active = match next with None -> others | Some hold -> hold :: others in
          { next_state = Some active; result = Some previous })
    in
    Option.iter release_holds replaced;
    Option.bind replaced (fun _ -> Option.map (fun h -> h.until) next)
;;

let take_over target = ignore (replace_hold target None : unit Eio.Promise.t option)

let start_probe_hold target =
  match target.workspace_channels with
  | None -> None
  | Some _ ->
    let until, end_probe = Eio.Promise.create () in
    replace_hold target (Some { target; until; end_probe })
;;

let keeper (t : t) = match t.principal with Keeper_principal identity -> identity

let log_keeper_name : type lane. lane remote -> string option =
  fun t ->
  match t.principal with
  | Keeper_principal identity -> Some identity.keeper_name
  | Check_principal -> None
;;

let name t = t.name
let same_endpoint (a : t) (b : t) =
  let ka = keeper a and kb = keeper b in
  a.identity = b.identity && String.equal ka.keeper_name kb.keeper_name
  && String.equal ka.gh_config_dir kb.gh_config_dir
let transport t = t.transport

let keeper_root ~remote_root ~keeper_name =
  Filename.concat remote_root (Playground_paths.sanitize_keeper_name keeper_name)
;;

let openssh_keeper_root endpoint ~keeper_name =
  keeper_root ~remote_root:(Exec_ssh_endpoint.keeper_parent endpoint) ~keeper_name
;;

let per_keeper_workspace_root (t : t) =
  let keeper_name = (keeper t).keeper_name in
  match t.transport with
  | Openssh o -> openssh_keeper_root o.endpoint ~keeper_name
  | Docker_exec _ | Microvm _ -> keeper_root ~remote_root:t.remote_root ~keeper_name
;;
let keeper_control_root t = per_keeper_workspace_root t
let gh_config_dir t = (keeper t).gh_config_dir

(* Docker receives one Keeper's mounted workdir. SSH and a microVM guest
   receive the shared endpoint volume and resolve the Keeper below it. *)
let workspace_root (t : t) =
  match t.transport with
  | Docker_exec _ -> t.remote_root
  | Openssh _ | Microvm _ -> per_keeper_workspace_root t
;;

let bind_workspace ~keeper_name (o : openssh) =
  let workspace_keeper =
    match o.endpoint.channel with
    | Shell -> None
    | Firecracker_pool _ -> Keeper_id.Keeper_name.of_string keeper_name |> Result.to_option
  in
  { o with workspace_keeper }
;;

let of_openssh ~base_path ~keeper_name (o : openssh) =
  let o = bind_workspace ~keeper_name o in
  let remote_root = Exec_ssh_endpoint.effective_remote_root o.endpoint in
  let identity = openssh_identity ~base_path o in
  { name = o.endpoint.name
  ; transport = Openssh o
  ; remote_root
  ; env_allowlist = o.endpoint.env_allowlist
  ; connect_timeout_sec = o.endpoint.connect_timeout_sec
  ; base_path
  ; principal =
      Keeper_principal
        { keeper_name
        ; gh_config_dir = Filename.concat (openssh_keeper_root o.endpoint ~keeper_name) ".config/gh"
        ; injected_env = []
        }
  ; identity
  ; shared = shared_state identity
  }
;;

let of_microvm
      ~base_path
      ~keeper_name
      ~remote_root
      ~gh_config_dir
      ~injected_env
      ~env_allowlist
      ~connect_timeout_sec
      ~max_concurrent_sessions
      (m : microvm)
  =
  let transport = Microvm m in
  let identity : endpoint_identity =
    base_path, transport, remote_root, env_allowlist,
    connect_timeout_sec, max_concurrent_sessions
  in
  { name = m.container_name
  ; transport
  ; remote_root
  ; env_allowlist
  ; connect_timeout_sec
  ; base_path
  ; principal = Keeper_principal { keeper_name; gh_config_dir; injected_env }
  ; identity
  ; shared = shared_state identity
  }
;;

let of_container_exec
      ~base_path
      ~keeper_name
      ~remote_root
      ~gh_config_dir
      ~injected_env
      ~env_allowlist
      ~connect_timeout_sec
      ~max_concurrent_sessions
      (c : container_exec)
  =
  of_microvm ~base_path ~keeper_name ~remote_root ~gh_config_dir ~injected_env
    ~env_allowlist ~connect_timeout_sec ~max_concurrent_sessions
    { container_name = c.container_name
    ; shim_path = c.shim_path
    ; delivery = Exec_per_request { prefix = c.prefix; probe_prefix = c.probe_prefix }
    }
;;

let of_socket connection
      ~base_path
      ~keeper_name
      ~remote_root
      ~gh_config_dir
      ~injected_env
      ~env_allowlist
      ~connect_timeout_sec
      ~max_concurrent_sessions
      ~container_name
      ~shim_path
      ~host_socket
      ~expected
  =
  of_microvm ~base_path ~keeper_name ~remote_root ~gh_config_dir ~injected_env
    ~env_allowlist ~connect_timeout_sec ~max_concurrent_sessions
    { container_name; shim_path; delivery = Agent_socket { host_socket; expected; connection } }
;;

let of_agent_socket = of_socket Keeper_guest_socket.Published_socket
let of_firecracker_socket = of_socket Keeper_guest_socket.Firecracker_vsock

(* Each Firecracker boot has a different socket path. Once the owner has
   confirmed replacement or absence, no future turn can use the old probe
   and semaphore. Existing calls retain their own references. *)
let forget_firecracker_guest ~base_path ~container_name =
  Stdlib.Mutex.protect shared_states_mu (fun () ->
    Hashtbl.filter_map_inplace (fun (base, transport, _, _, _, _) shared ->
      match transport with
      | Microvm { container_name = name; delivery = Agent_socket agent; _ } ->
        (match agent.connection with
         | Keeper_guest_socket.Published_socket -> Some shared
         | Keeper_guest_socket.Firecracker_vsock ->
           if String.equal base base_path && String.equal name container_name
           then None else Some shared)
      | Openssh _ | Docker_exec _ | Microvm { delivery = Exec_per_request _; _ } ->
        Some shared)
      shared_states)
;;

let of_docker_exec
      ~base_path
      ~keeper_name
      ~remote_root
      ~gh_config_dir
      ~injected_env
      ~env_allowlist
      ~connect_timeout_sec
      ~max_concurrent_sessions
      (c : container_exec)
  =
  let identity : endpoint_identity =
    base_path, Docker_exec c, remote_root, env_allowlist,
    connect_timeout_sec, max_concurrent_sessions
  in
  { name = c.container_name
  ; transport = Docker_exec c
  ; remote_root
  ; env_allowlist
  ; connect_timeout_sec
  ; base_path
  ; principal = Keeper_principal { keeper_name; gh_config_dir; injected_env }
  ; identity
  ; shared = shared_state identity
  }
;;

(* ── Transport argv ──────────────────────────────────────────────────── *)

(* For a command that opens a connection of its own, which checks the key and
   the pinned host key again. *)
let own_connection = [ "-o"; "ControlMaster=no"; "-o"; "ControlPath=none" ]

let openssh_prefix ?(control = own_connection) (o : openssh) =
  let endpoint = o.endpoint in
  (* Only the endpoint's dedicated hosts file supplies host trust. *)
  [ o.ssh_bin
  ; "-T"
  ; "-F"
  ; "none"
  ; "-o"
  ; "BatchMode=yes"
  ; "-o"
  ; "IdentitiesOnly=yes"
  ; "-o"
  ; "IdentityFile=none"
  ; "-o"
  ; "IdentityAgent=none"
  ; "-i"
  ; o.identity_file
  ; "-o"
  ; "ForwardAgent=no"
  ; "-o"
  ; "ClearAllForwardings=yes"
  ; "-o"
  ; "StrictHostKeyChecking=yes"
  ; "-o"
  ; "UserKnownHostsFile=" ^ o.known_hosts_file
  ; "-o"
  ; "GlobalKnownHostsFile=none"
  ; "-o"
  ; Printf.sprintf "ConnectTimeout=%d" endpoint.connect_timeout_sec
  ]
  @ control
  @ [ "-o"
    ; "ServerAliveInterval=15"
    ; "-o"
    ; "ServerAliveCountMax=2"
    ; "-p"
    ; string_of_int endpoint.port
    ; endpoint.user ^ "@" ^ endpoint.host
    ]
;;

(* The shim's command on an OpenSSH endpoint, for its login shell. *)
let openssh_shim (endpoint : Exec_ssh_endpoint.t) =
  match endpoint.tenant with
  | None -> shim_command
  | Some tenant ->
    Printf.sprintf "env %s=%s %s"
      Exec_ssh_protocol.shim_config_env_var
      (Filename.quote tenant.shim_config)
      (Filename.quote tenant.shim_path)
;;

(* [c.prefix] ends at the guest name (and, on a runtime that needs one, its
   command separator), so the shim path is all that is appended here. It
   carries the exec's [-w], which is only the initial directory of the exec'd
   process -- the shim moves to the request cwd itself and jails it under the
   config root -- and the one environment entry the shim reads for itself
   ([Exec_ssh_protocol.shim_config_env_var]). Payload env never travels this
   way on either transport. OpenSSH hands the remote command to a shell, so
   the probe is one word; a guest exec takes an argv, so the flag is its own
   element. *)
type carrier =
  | Local_process of
      { request : string list
      ; probe : string list
      }
  | Ssh_client of
      { openssh : openssh
      ; request : string list
      }
  | Guest_agent of agent_socket

(* What the login shell of an OpenSSH endpoint runs for [command]. *)
let ready_command command = Printf.sprintf "echo %s && exec %s" ready_line command

type ssh_operation = Open_master | Probe_shim | Run_shim

let ssh_command (o : openssh) operation =
  match o.endpoint.channel with
  | Shell ->
    let shim = openssh_shim o.endpoint in
    (match operation with
     | Open_master -> Printf.sprintf "%s %s && exec cat" shim probe_flag
     | Probe_shim -> ready_command (shim ^ " " ^ probe_flag)
     | Run_shim -> ready_command shim)
  | Firecracker_pool _ ->
    (* The server principal, never a path or a command from the request.
       An unbound endpoint (e.g. a group check box) cannot open a channel. *)
    (match o.workspace_keeper with
     | None -> "false"
     | Some name ->
       let verb = match operation with
         | Open_master -> "open" | Probe_shim -> "probe" | Run_shim -> "run"
       in
       Printf.sprintf "masc-workspace %s %s" (Keeper_id.Keeper_name.to_string name) verb)
;;

let carrier t =
  match t.transport with
  | Openssh openssh ->
    Ssh_client
      { openssh
      ; request = openssh_prefix openssh @ [ ssh_command openssh Run_shim ]
      }
  | Docker_exec c ->
    Local_process
      { request = c.prefix @ [ c.shim_path ]
      ; probe = Option.value c.probe_prefix ~default:c.prefix @ [ c.shim_path; probe_flag ]
      }
  | Microvm { shim_path; delivery = Exec_per_request { prefix; probe_prefix }; _ } ->
    Local_process
      { request = prefix @ [ shim_path ]
      ; probe = Option.value probe_prefix ~default:prefix @ [ shim_path; probe_flag ]
      }
  | Microvm { delivery = Agent_socket socket; _ } -> Guest_agent socket
;;

let host_label t =
  match t.transport with
  | Openssh o -> o.endpoint.host
  | Microvm m -> m.container_name
  | Docker_exec c -> c.container_name
;;

(* ── Error codes ─────────────────────────────────────────────────────── *)

let code t suffix = lane_prefix t.transport ^ "_" ^ suffix

let transport_error t detail =
  Printf.sprintf "%s: endpoint %s: %s" (code t "transport_error") t.name detail
;;

let local_timeout_error t budget =
  Printf.sprintf
    "%s: endpoint %s exceeded local wall-clock budget %.2fs"
    (code t "local_timeout") t.name budget
;;

let remote_timeout_error t timeout_sec =
  Printf.sprintf
    "%s: endpoint %s payload exceeded remote timeout %.2fs"
    (code t "remote_timeout") t.name timeout_sec
;;

(* ── Wire environment ────────────────────────────────────────────────── *)

let env_name entry =
  match String.index_opt entry '=' with
  | None -> Error "environment entry has no '=' separator"
  | Some 0 -> Error "environment entry has an empty name"
  | Some i ->
    Ok (String.sub entry 0 i, String.sub entry (i + 1) (String.length entry - i - 1))
;;

(* The shim applies [Exec_ssh_protocol.denylisted_env_name] again and remains
   the authority. Dropping the same names here prevents values which can
   influence dynamic linking or command lookup from crossing the wire in the
   first place. *)
let wire_env t env =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | entry :: rest ->
      let* name, value =
        env_name entry
        |> Result.map_error (fun detail ->
          Printf.sprintf "%s: %s" (code t "env_invalid") detail)
      in
      if Exec_ssh_protocol.denylisted_env_name name
      then loop acc rest
      else if List.mem name t.env_allowlist
      then loop ((name, value) :: acc) rest
      else
        Error
          (Printf.sprintf
             "%s: endpoint %s does not allow %s"
             (code t "env_not_allowlisted") t.name name)
  in
  loop [] (Array.to_list env)
;;

(* Server-authored env for every exec frame, deliberately outside the
   endpoint env_allowlist (which governs caller-supplied values).
   GH_CONFIG_DIR selects the Keeper's login on the endpoint when a command
   uses GitHub. A frame has no tty, so a git that wants to
   prompt for credentials must fail instead of hanging the call. The commit
   author and committer names are the Keeper's, so a commit made in any frame
   says which Keeper made it. *)
let injected_env : type lane. lane remote -> (string * string) list =
  fun t ->
  match t.principal with
  | Keeper_principal keeper ->
    let lane =
      [ "GH_CONFIG_DIR", keeper.gh_config_dir; "GIT_TERMINAL_PROMPT", "0" ]
      @ Exec_ssh_protocol.keeper_git_author_env ~keeper_name:keeper.keeper_name
    in
    lane
    @ List.filter (fun (name, _) -> not (List.mem_assoc name lane)) keeper.injected_env
  (* A check run is no Keeper's: it gets no GitHub login and no commit
     names, only the rule that a prompt must fail instead of hang. *)
  | Check_principal -> [ "GIT_TERMINAL_PROMPT", "0" ]
;;

(* ── Result trailer ──────────────────────────────────────────────────── *)

let append_error stderr error =
  if String.equal stderr ""
  then error
  else if String.ends_with ~suffix:"\n" stderr
  then stderr ^ error
  else stderr ^ "\n" ^ error
;;

module Stderr = Keeper_sandbox_remote_stderr
let split_final_trailer = Stderr.split_final_trailer
let stream_stderr_chunk = Stderr.stream_chunk
let settle_stderr_head = Stderr.settle_head
let flush_stderr_payload = Stderr.flush_payload

(* ── Runner ──────────────────────────────────────────────────────────── *)

(* Two seconds for the shim's TERM→KILL grace and one second for its final
   pipe drain, plus one second for the channel to deliver the trailer. *)
let finish_allowance_sec = 4.0

let local_wall_budget t timeout_sec =
  float_of_int t.connect_timeout_sec +. finish_allowance_sec +. timeout_sec
;;

(* Without a deadline, an endpoint that is up has this long for a login, for
   the start of a command and for its end. One that is gone fails at ssh's own
   limits, and a pool whose guest ended says so, so only one that hangs takes
   all of it. The shim's probe and the commands of a preflight are answers too:
   each only looks at something, and has this long to do it. *)
let answer_sec = Env_config_sandbox.Runtime.answer_timeout_sec

(* How long an endpoint's first answer may take: ssh's own limit for
   connecting, then that. *)
let first_answer_sec (endpoint : Exec_ssh_endpoint.t) =
  float_of_int endpoint.connect_timeout_sec +. answer_sec ()
;;

let create_ssh_connections ~sw ~clock ~cwd ~on_change ({ endpoint; _ } as o : openssh) =
  Keeper_ssh_connection.create ~sw ~clock ~cwd ~on_change
    ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
    ~limits:
      (Keeper_ssh_connection.limits
         ~opens_within_sec:(first_answer_sec endpoint)
         ~answers_within_sec:(answer_sec ()))
    { Keeper_ssh_connection.ssh = (fun ~control -> openssh_prefix ~control o)
    ; open_command = ssh_command o Open_master
    ; identity_file = o.identity_file
    ; known_hosts_file = o.known_hosts_file
    }
;;

let sessions_on_one_connection (endpoint : Exec_ssh_endpoint.t) =
  let connection = 1 and probe = 1 in
  endpoint.max_concurrent_sessions + probe + connection
;;

let dispatch_overhead_sec t =
  match t.transport with
  (* The login, a VM's boot and the start of the command take what they take,
     and the payload then gets what is left. Nothing is set aside for them. *)
  | Openssh _ -> finish_allowance_sec
  | Microvm _ | Docker_exec _ -> local_wall_budget t 0.
;;

(* Whether [path] is [root] or below it, both already normalized. *)
let remote_path_within ~root path =
  String.equal path root
  || String.starts_with ~prefix:(if String.ends_with ~suffix:"/" root then root else root ^ "/") path
;;

let remote_cwd : type lane. lane remote -> request_root:string -> string -> (string, string) result =
  fun t ~request_root cwd ->
  (* Both strings name paths on the endpoint, so cleanup is lexical only:
     resolving them against the host filesystem substitutes host symlinks and
     macOS firmlinks into a cwd the shim then cannot enter (see
     Keeper_remote_path.normalize_remote). *)
  let normalized = Keeper_remote_path.normalize_remote cwd in
  match t.principal with
  | Check_principal ->
    (* The check run names remote paths itself, so nothing maps a host path:
       the cwd is the request's root or below it. *)
    if Filename.is_relative cwd
    then Error "check_run_cwd_requires_remote_absolute_path"
    else if remote_path_within ~root:(Keeper_remote_path.normalize_remote request_root) normalized
    then Ok normalized
    else Error (Printf.sprintf "check_run_cwd_outside_request_root: %s" normalized)
  | Keeper_principal keeper ->
    let endpoint_root = Keeper_remote_path.normalize_remote t.remote_root in
    let keeper_cwd lane =
      if String.equal normalized endpoint_root
      then Ok endpoint_root
      else
        Keeper_remote_path.host_to_remote ~lane ~base_path:t.base_path
          ~remote_workspace_root:(workspace_root t) ~keeper:keeper.keeper_name cwd
        |> Result.map_error Keeper_remote_path.jail_refusal_to_string
    in
    (match t.transport with
     | Docker_exec _ ->
       if Filename.is_relative cwd
       then Error "docker_observe_cwd_requires_guest_absolute_path"
       else Ok normalized
     | Openssh _ -> keeper_cwd Keeper_remote_path.Ssh_endpoint
     | Microvm _ -> keeper_cwd Keeper_remote_path.Microvm_guest)
;;

(* A transport that failed on its own, before or instead of the shim. OpenSSH
   reserves exit 255 for the client. [container exec] exits 1 for its own
   faults, the same code a shim-level failure uses, so the guest lane tells
   the two apart by the trailer alone: a shim failure always writes one, a
   CLI fault never does. *)
let transport_failure t status =
  match t.transport, status with
  | Openssh _, Unix.WEXITED 255 -> Some "ssh client exited 255"
  | ((Openssh _ | Microvm _ | Docker_exec _), Unix.WEXITED _)
  | ((Openssh _ | Microvm _ | Docker_exec _), Unix.WSIGNALED _)
  | ((Openssh _ | Microvm _ | Docker_exec _), Unix.WSTOPPED _) -> None
;;

let log_first_dispatch t =
  match t.transport with
  | Openssh o ->
    Log.Keeper.info
      "remote SSH dispatch enabled endpoint=%s host=%s port=%d"
      t.name o.endpoint.host o.endpoint.port
  | Microvm { container_name; shim_path; delivery = Exec_per_request _ } ->
    Log.Keeper.info
      "remote microvm dispatch enabled container=%s shim=%s"
      container_name shim_path
  | Microvm { container_name; delivery = Agent_socket agent; _ } ->
    (match agent.connection with
     | Keeper_guest_socket.Published_socket ->
       Log.Keeper.info
         "remote microvm dispatch enabled container=%s agent_socket=%s"
         container_name agent.host_socket
     | Keeper_guest_socket.Firecracker_vsock ->
       Log.Keeper.info "remote microvm dispatch enabled container=%s transport=%s"
         container_name (Keeper_guest_socket.connection_name agent.connection))
  | Docker_exec c ->
    Log.Keeper.info
      "Docker Observe dispatch enabled container=%s shim=%s"
      c.container_name c.shim_path
;;

(* How long a request with a connection of its own waits for {!ready_line},
   connecting included. ssh gives up a connect at the endpoint's own timeout
   and an open connection after 45 silent seconds ([ServerAliveInterval] and
   its count), so the whole of this is only reached by a machine that keeps
   the connection and never starts the shell. *)
let ready_wait_sec (openssh : openssh) = first_answer_sec openssh.endpoint

let connection_ended ended =
  "the connection ended: " ^ Keeper_ssh_connection.ended_to_string ended
;;

let pool_wait_hint detail =
  detail ^ ". Check the Firecracker worker's capacity queue and guest startup log"
;;

let opening_detail transport no_lease =
  let detail = Keeper_ssh_connection.no_lease_to_string no_lease in
  match transport, no_lease with
  | Openssh { workspace_keeper = Some _; _ }, No_connection { cause = No_answer; _ } ->
    pool_wait_hint detail
  | (Microvm _ | Docker_exec _ | Openssh { workspace_keeper = None; _ }), _
  | Openssh _, (Files_unreadable _ | No_connection
        { cause = (Host_failure _ | Not_a_shim _ | Ssh_exited _ | Let_go _ | Cut_off); _ }) ->
    detail
;;

let request_not_ready ?connection ~waited_sec (cause : Keeper_ssh_connection.unready) =
  let why =
    match cause with
    | Ready_line_late ->
      Printf.sprintf "the machine did not say it was ready within %.0fs" waited_sec
    | Other_first_line line ->
      Printf.sprintf "the machine answered \"%s\" instead of \"%s\"" line ready_line
    | Ended_before_ready (Some status) ->
      Printf.sprintf "ssh %s before the machine was ready" (Process_exit_text.of_status status)
    | Ended_before_ready None -> "the connection closed before the machine was ready"
    | Failed_before_ready reason -> "ssh failed before the machine was ready: " ^ reason
    | Ended_before_input None -> "the SSH channel ended while waiting for a command slot"
    | Ended_before_input (Some status) ->
      Printf.sprintf "ssh %s while waiting for a command slot" (Process_exit_text.of_status status)
    | Withdrawn reason -> reason
  in
  String.concat "; "
    (("the request was not sent: " ^ why)
     :: Option.to_list (Option.map connection_ended connection))
;;

(* The transport determines where the operator replaces the shim and
   whether the running guest can see the replacement. Only a shim built from
   this server's source is its own: a server built from a checkout has the
   release number of the last release and no release's shim. *)
let outdated_shim_repair t =
  let own_shim = "a masc-exec-shim built from this server's source" in
  let host_shim =
    Filename.concat
      (Config_dir_resolver.microvm_shim_dir ~base_path:t.base_path)
      shim_command
  in
  match t.transport with
  | Openssh _ ->
    Printf.sprintf
      "install %s: masc-exec-ssh-bootstrap --endpoint %s --shim FILE. The \
       server's installer puts such a file for this host's CPU at %s. A machine \
       with a folder under %s gets it there when the server starts \
       (docs/operations/ssh-endpoints-runbook.md, section 5)"
      own_shim t.name host_shim
      (Filename.concat t.base_path Exec_ssh_endpoint.credentials_dir)
  | Microvm m ->
    let activate =
      match m.delivery with
      | Agent_socket { connection = Keeper_guest_socket.Firecracker_vsock; _ } ->
        "Restart the Firecracker guest to load the new read-only shim disk"
      | Agent_socket { connection = Keeper_guest_socket.Published_socket; _ }
      | Exec_per_request _ ->
        "The next request runs the updated shim through the guest mount"
    in
    Printf.sprintf
      "on this host, replace %s with %s and the .sha256 beside it with the new \
       file's hash (docs/MICROVM-REMOTE-RUNBOOK.md). %s"
      host_shim own_shim activate
  | Docker_exec c ->
    Printf.sprintf
      "replace the shim container %s runs at %s with %s; whatever started that \
       container put it there"
      c.container_name c.shim_path own_shim
;;

let source_text = function
  | Some identity -> Source_identity.to_string identity
  | None -> "a source it does not name"
;;

let release_text release = Option.value release ~default:"not named"

(* The shim names the source it was built from and the server compares it with
   its own. The release number cannot answer this: every build between two
   releases has the number of the last one, so a server built from a checkout
   and that release's shim agree on the number and differ in what they do.

   This is a WARN and not a refusal. The two sides negotiate the protocol
   major (#33425), and a machine the server cannot write to is upgraded after
   the server, so a difference is a thing to repair, not a reason to stop the
   lane. The line names the repair, because a log line that only says
   something is wrong is an alarm and not a fix.

   Keepers share the endpoint's last successful answer. Warn on the first
   mismatch, another shim that is not this server's either, or a confirmed
   reboot. A failed probe reports its own error without losing this baseline. *)
let warn_on_other_source t (answer : probe_answer) =
  match answer.source_identity, Source_identity.current with
  | Some shim, Some server when Source_identity.equal shim server -> ()
  | Some _, (Some _ | None) | None, (Some _ | None) ->
    Log.Keeper.warn
      ?keeper_name:(log_keeper_name t)
      "remote_shim_outdated: endpoint %s runs a shim built from %s (release %s) and \
       this server was built from %s (release %s); %s"
      t.name
      (source_text answer.source_identity) (release_text answer.release)
      (source_text Source_identity.current) Build_version.current
      (outdated_shim_repair t)
;;

let same_build (one : probe_answer) (other : probe_answer) =
  Option.equal Source_identity.equal one.source_identity other.source_identity
  && Option.equal String.equal one.release other.release
;;

let record_probe_answer t (answer : probe_answer) =
  (* [probe_lock] orders answers. Refresh the full report on every success,
     including when only the capabilities or observation time changed. *)
  let prior = Atomic.exchange t.shared.probe_answer (Some answer) in
  let change = Lockfree_atomic.update_with_commit t.shared.probe_observations (fun previous ->
    let change, previous_boot_id, last_boot_change_at =
      match answer.boot_id, previous.previous_boot_id with
      | None, last -> Boot_unreported, last, previous.last_boot_change_at
      | Some current, None -> Boot_first, Some current, previous.last_boot_change_at
      | Some current, Some old when String.equal current old ->
        Boot_unchanged, Some current, previous.last_boot_change_at
      | Some current, Some _ -> Boot_changed, Some current, Some answer.observed_at
    in
    let boot = { boot_id = answer.boot_id; change; last_changed_at = last_boot_change_at } in
    let latest = Probe_answered
      { major = answer.major; capabilities = answer.capabilities;
        release = answer.release; source_identity = answer.source_identity;
        observed_at = answer.observed_at; boot } in
    { next_state = { latest; previous_boot_id; last_boot_change_at }; result = change })
  in
  match prior, change with
  | None, _ | Some _, Boot_changed -> warn_on_other_source t answer
  | Some previous, (Boot_unreported | Boot_first | Boot_unchanged) ->
    if not (same_build previous answer) then warn_on_other_source t answer
;;

let record_probe_failure shared ~at ~detail =
  Lockfree_atomic.update shared.probe_observations (fun previous ->
    { previous with latest = Probe_failed { at; detail } })

(* A guest agent is reached from an Eio fiber with this process's network
   and clock; a caller outside Eio has neither to give. *)
let agent_socket_context () =
  match Fs_compat.execution_context (), Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
  | Fs_compat.Eio_fiber, Some net, Some clock -> Ok (net, clock)
  | Fs_compat.Non_eio, (Some _ | None), (Some _ | None) ->
    Error "a guest agent is reached only from an Eio fiber"
  | Fs_compat.Eio_fiber, None, (Some _ | None) | Fs_compat.Eio_fiber, Some _, None ->
    Error "this process has no Eio network or clock to reach the guest agent with"
;;

let agent_not_sent_to_string = function
  | Keeper_guest_socket.Unreachable { attempts; last } ->
    Printf.sprintf "the guest agent gave no hello over %d connections: %s" attempts last
  | Keeper_guest_socket.Refused refusal ->
    "the guest agent was refused: " ^ Keeper_guest_socket.refusal_to_string refusal
  | Keeper_guest_socket.Incompatible detail ->
    "the guest agent answered in a way this host cannot use: " ^ detail
  | Keeper_guest_socket.Bad_budget { connect_budget_sec; budget_sec } ->
    Printf.sprintf
      "the request's budget is not finite and positive (connect %g, whole %g)"
      connect_budget_sec budget_sec
;;

(* A guest that outlived the server that booted it still runs that server's
   build, and the start a Keeper's command takes replaces it. A server that
   names no source refuses the replacement too, so there the lane fails. *)
let agent_not_sent_failure not_sent =
  let detail = agent_not_sent_to_string not_sent in
  match not_sent with
  | Keeper_guest_socket.Refused (Keeper_guest_socket.Other_source { server = Some _; _ }) ->
    Preflight_other_build detail
  | Keeper_guest_socket.Refused
      ( Keeper_guest_socket.Other_source { server = None; _ }
      | Keeper_guest_socket.Root_writable
      | Keeper_guest_socket.Other_owner _
      | Keeper_guest_socket.New_privileges_allowed )
  | Keeper_guest_socket.Unreachable _
  | Keeper_guest_socket.Incompatible _
  | Keeper_guest_socket.Bad_budget _ -> Preflight_unanswered detail
;;

(* One request to an [Agent_socket] guest. [connect_timeout_sec] bounds the
   wait for the agent's hello and [budget_sec] the whole call. *)
let run_agent_socket t ?on_request_write ?on_stdout_chunk ?on_stderr_chunk ~budget_sec
      { host_socket; expected; connection } request =
  match agent_socket_context () with
  | Error detail -> Error detail
  | Ok (net, clock) ->
    Ok
      (Keeper_guest_socket.run ~net ~clock ~connection ?on_request_write
         ?on_stdout_chunk ?on_stderr_chunk
         ~accept:(Keeper_guest_socket.refusal ~expected) ~socket:host_socket
         ~connect_budget_sec:(float_of_int t.connect_timeout_sec) ~budget_sec request)
;;

let log_ssh_connection ~endpoint (change : Keeper_ssh_connection.change) =
  let why ended = Exec_policy.truncate_for_log (Keeper_ssh_connection.ended_to_string ended) in
  match change with
  | Opened probe ->
    Log.Keeper.info "ssh connection opened endpoint=%s shim_release=%s shim_source=%s"
      endpoint (release_text probe.release)
      (Option.fold ~none:"not named" ~some:Source_identity.to_string probe.source_identity)
  | Not_opened ended ->
    Log.Keeper.warn "ssh connection did not open endpoint=%s: %s" endpoint (why ended)
  | Ended { ended; open_sec; commands } ->
    Log.Keeper.info "ssh connection ended endpoint=%s open_sec=%.0f commands=%d: %s" endpoint
      open_sec commands (why ended)
;;

(* A connection belongs to the server's root switch and is used only on the
   domain that made it. *)
let ssh_connection t openssh =
  match Fs_compat.execution_context (), Eio_context.get_owner_root_switch_opt () with
  | Fs_compat.Eio_fiber, None | Fs_compat.Non_eio, (Some _ | None) ->
    Error "an SSH endpoint is reached only on the server's own domain and while the server runs"
  | Fs_compat.Eio_fiber, Some sw ->
    (match Atomic.get t.shared.ssh_connection with
     | Some connection -> Ok connection
     | None ->
       let* clock = Process_eio.get_clock () in
       let* cwd = Process_eio.get_cwd () in
       let connection =
         create_ssh_connections ~sw ~clock ~cwd
           ~on_change:(log_ssh_connection ~endpoint:t.name)
           openssh
       in
       Atomic.set t.shared.ssh_connection (Some connection);
       Ok connection)
;;

(* Forgotten before they are cut, so that the same declaration registered
   again gets a connection of its own. *)
let end_ssh_connections picked =
  let openssh_states =
    Stdlib.Mutex.protect shared_states_mu (fun () ->
      Hashtbl.fold
        (fun ((_, transport, _, _, _, _) as identity : endpoint_identity) shared found ->
          match transport with
          | Openssh openssh -> (identity, openssh, shared) :: found
          | Microvm _ | Docker_exec _ -> found)
        shared_states [])
  in
  (* [picked] may read files, so the registry is not held for it. *)
  let ended = List.filter (fun (_, openssh, _) -> picked openssh) openssh_states in
  Stdlib.Mutex.protect shared_states_mu (fun () ->
    List.iter (fun (identity, _, _) -> Hashtbl.remove shared_states identity) ended);
  List.iter
    (fun (_, _, shared) ->
      Option.iter Keeper_ssh_connection.cut (Atomic.get shared.ssh_connection))
    ended
;;

(* One of the sessions a semaphore counts, given back when [sw] ends. *)
type session =
  { counted_by : Eio.Semaphore.t
  ; mutable held : bool
  }

let take_session ~sw counted_by =
  Eio.Semaphore.acquire counted_by;
  let session = { counted_by; held = true } in
  Eio.Switch.on_release sw (fun () -> if session.held then Eio.Semaphore.release counted_by);
  session
;;

(* For a command on a shared connection, whose ssh can outlast its caller: the
   machine counts the session until that ssh is gone. The result gives the
   session back. *)
let hand_over session =
  session.held <- false;
  fun () -> Eio.Semaphore.release session.counted_by
;;

(* Never keep the pool's command slot while opening the Keeper's master or
   waiting for a guest. If all command slots are already in use, wait here
   before waking another VM. Once ready, admission must be taken for real. *)
let take_channel ~sw shared =
  match shared.workspace_channels with
  | None -> take_session ~sw shared.semaphore, None
  | Some channels ->
    let channel = take_session ~sw channels in
    Eio.Semaphore.acquire shared.semaphore;
    Eio.Semaphore.release shared.semaphore;
    channel, Some shared.semaphore
;;

let unreachable_text t detail =
  Printf.sprintf "%s: endpoint %s: %s" (code t "endpoint_unreachable") t.name detail
;;

let unreachable t detail = Preflight_unanswered (unreachable_text t detail)

(* Whether the machine itself ended a command that writes no result trailer. *)
let ended_by_machine t status =
  match status with
  | Unix.WEXITED _ -> Option.is_none (transport_failure t status)
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false
;;

let probe_of_exit t (completion : Process_eio.completion) ~stdout ~stderr =
  let answered =
    match completion with
    | Deadline_expired _ | Runner_failed -> false
    | Child_status status -> ended_by_machine t status
  in
  let failed text =
    Error (if answered then Preflight_refused text else Preflight_unanswered text)
  in
  match Process_eio.status_of_completion completion with
  | Unix.WEXITED 0 ->
    Exec_ssh_protocol.parse_probe (String.trim stdout)
    |> Result.map_error (fun error ->
      Preflight_refused
        (Printf.sprintf "%s: endpoint %s: %s" (code t "probe_invalid") t.name error))
  | Unix.WEXITED exit_code ->
    failed
      (Printf.sprintf
         "%s: endpoint %s host %s exited %d: %s"
         (code t "endpoint_unreachable") t.name (host_label t) exit_code
         (Exec_policy.truncate_for_log stderr))
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
    failed
      (Printf.sprintf
         "%s: endpoint %s host %s signal %d"
         (code t "endpoint_unreachable") t.name (host_label t) signal)
;;

(* The opening of a connection runs the shim's [--probe], so what ended it is
   read as the end of one. *)
let probe_failure_of_opening t (no_lease : Keeper_ssh_connection.no_lease) =
  let text suffix =
    Printf.sprintf "%s: endpoint %s: %s" (code t suffix) t.name
      (opening_detail t.transport no_lease)
  in
  match no_lease with
  | No_connection { cause = Not_a_shim _; said = _ } -> Preflight_refused (text "probe_invalid")
  | No_connection { cause = Ssh_exited status; said = _ } when ended_by_machine t status ->
    Preflight_refused (text "endpoint_unreachable")
  | No_connection
      { cause = Ssh_exited _ | Host_failure _ | No_answer | Let_go _ | Cut_off; said = _ }
  | Files_unreadable _ -> Preflight_unanswered (text "endpoint_unreachable")
;;

let ask_shim_over_ssh t (openssh : openssh) =
  match ssh_connection t openssh with
  | Error detail -> Error (unreachable t detail)
  | Ok connection ->
    Eio.Switch.run @@ fun sw ->
    let until = start_probe_hold t.shared in
    let pool_open = Option.map (fun until -> Keeper_ssh_connection.Preflight until) until in
    let session = take_session ~sw t.shared.ssh_probe_session in
    (match Keeper_ssh_connection.borrow ?pool_open ~sw connection with
     | Error no_lease -> Error (probe_failure_of_opening t no_lease)
     | Ok lease ->
       (match Keeper_ssh_connection.first_answer lease, until with
        | Some probe, _ -> Ok probe
        | None, Some until ->
          Keeper_ssh_connection.probe_for_dispatch lease ~until ~on_ended:(hand_over session)
          |> Result.map_error (probe_failure_of_opening t)
        | None, None ->
          let waited_sec = answer_sec () in
          (match
             Keeper_ssh_connection.run lease
               ~command:(ssh_command openssh Probe_shim)
               ~ready_line ~ready_within_sec:waited_sec
               ~request:(fun () -> Ok { Keeper_ssh_connection.text = ""; timeout_sec = waited_sec })
               ~on_request_write:ignore ~on_stdout_chunk:ignore ~on_stderr_chunk:ignore
               ~on_ended:(hand_over session)
           with
           | Exited { status; stdout; stderr; connection = None } ->
             probe_of_exit t (Child_status status) ~stdout ~stderr
           | Exited { connection = Some ended; _ } ->
             Error (unreachable t (connection_ended ended))
           | Not_ready { cause; stderr; connection } ->
             let said =
               match String.trim stderr with
               | "" -> []
               | said -> [ Exec_policy.truncate_for_log said ]
             in
             Error
               (unreachable t
                  (String.concat ": "
                     (request_not_ready ?connection ~waited_sec cause :: said)))
           | Timed_out _ ->
             Error
               (unreachable t
                  (Printf.sprintf "the shim did not answer its probe within %.0fs" waited_sec))
           | Broken { reason; _ } -> Error (unreachable t reason))))
;;

(* What the endpoint's shim says to [--probe], or why nobody knows. *)
let ask_shim t =
  match carrier t with
  | Local_process { probe; _ } ->
    (match
       Process_eio.run_argv_with_completion
         ~timeout_sec:(answer_sec ())
         ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
         ~stdin_content:""
         probe
     with
     | completion, stdout, stderr -> probe_of_exit t completion ~stdout ~stderr
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn -> Error (unreachable t (Printexc.to_string exn)))
  | Ssh_client { openssh; _ } -> ask_shim_over_ssh t openssh
  | Guest_agent agent ->
    (match
       run_agent_socket t ~budget_sec:(answer_sec ()) agent Keeper_guest_socket.Probe
     with
     | Error detail -> Error (unreachable t detail)
     | Ok (Keeper_guest_socket.Exited { code; stdout; stderr }) ->
       probe_of_exit t (Child_status (Unix.WEXITED code)) ~stdout ~stderr
     | Ok (Keeper_guest_socket.Not_sent not_sent) ->
       Error (map_preflight_failure_text (unreachable_text t) (agent_not_sent_failure not_sent))
     | Ok (Keeper_guest_socket.Timed_out _) -> Error (unreachable t "the probe ran out of time")
     | Ok (Keeper_guest_socket.Broken { reason; _ }) -> Error (unreachable t reason))
;;

let probe_answer_of t (probe : Exec_ssh_protocol.probe) =
  match Exec_ssh_protocol.major_of_probe probe with
  | Ok major ->
    Ok
      { major
      ; capabilities = probe.capabilities
      ; release = probe.release
      ; source_identity = probe.source_identity
      ; boot_id = probe.boot_id
      (* NDT-OK: timestamp the received observation, never a retry deadline. *)
      ; observed_at = Unix.gettimeofday ()
      }
  | Error detail ->
    Error
      (Preflight_refused
         (Printf.sprintf
            "remote_shim_version_skew: endpoint %s: %s (remote reports %s)"
            t.name detail probe.version))
;;

(* The caller holds [probe_lock]. *)
let record_probe t = function
  | Ok answer -> record_probe_answer t answer
  | Error failure ->
    record_probe_failure t.shared ~at:(Unix.gettimeofday ())
      ~detail:(preflight_failure_text failure)
;;

let run_probe_locked t =
  let answer = Result.bind (ask_shim t) (probe_answer_of t) in
  record_probe t answer;
  Result.map (fun (answer : probe_answer) -> answer.major) answer
;;

(* A request that waited for its connection to open has the shim's answer, so
   it does not ask again. A probe that runs now records an answer at least as
   new as this one. *)
let answer_of_opening t probe =
  let answer = probe_answer_of t probe in
  let (_ : unit option) =
    Cross_context_mutex.try_with_lock t.shared.probe_lock (fun () -> record_probe t answer)
  in
  answer
;;

let request_probe t = Atomic.fetch_and_add t.shared.probe_requests 1

let run_probe_coalescing ~force ~request_number t =
  let before = Atomic.get t.shared.probe_completion in
  Cross_context_mutex.with_lock t.shared.probe_lock (fun () ->
    let after = Atomic.get t.shared.probe_completion in
    let completed_while_waiting =
      match before, after with
      | None, Some _ -> true
      | Some previous, Some completion -> previous != completion
      | None, None | Some _, None -> false in
    match after with
    | Some completion
      when request_number < completion.requests_before_start
           || (not force && completed_while_waiting) -> completion
    | None | Some _ ->
      let requests_before_start = Atomic.get t.shared.probe_requests in
      let result = run_probe_locked t in
      let completion = { requests_before_start; result } in
      Atomic.set t.shared.probe_completion (Some completion);
      completion)
;;

type lane_standing =
  | Lane_answering of { at : float }
  | Lane_failed of
      { at : float
      ; endpoint : string
      ; detail : string
      }
  | Lane_other_build of
      { at : float
      ; endpoint : string
      }

(* The newest thing this process learned about each Keeper's lane, keyed by
   the workspace and the Keeper. [report] answers the same question per
   endpoint and needs the endpoint's declaration to find it; a reader that
   holds only a Keeper's name (the roster of every Keeper, on every poll)
   cannot afford to parse runtime.toml for each one. A probe the endpoint
   fails before any dispatch leaves no per-Keeper dispatch record, so the
   standing is also written where each Keeper's own probe result comes back,
   on every path that asks: the first dispatch, and the preflight an Execute
   runs before it ever reaches the runner. *)
let lane_standings : ((string * string) * lane_standing) list Atomic.t = Atomic.make []

let is_lane_key ~base_path ~keeper_name (bound_base_path, bound_keeper_name) =
  String.equal bound_base_path base_path && String.equal bound_keeper_name keeper_name
;;

let rec set_lane_standing ~base_path ~keeper_name standing =
  let previous = Atomic.get lane_standings in
  let remaining =
    List.filter (fun (key, _) -> not (is_lane_key ~base_path ~keeper_name key)) previous
  in
  if not
       (Atomic.compare_and_set
          lane_standings
          previous
          (((base_path, keeper_name), standing) :: remaining))
  then set_lane_standing ~base_path ~keeper_name standing
;;

let lane_standing ~base_path ~keeper_name =
  List.find_map
    (fun (key, standing) ->
       if is_lane_key ~base_path ~keeper_name key then Some standing else None)
    (Atomic.get lane_standings)
;;

(* A probe that gives no usable answer leaves this Keeper's Execute refused
   (the preflight stops at it), so it counts as the lane not delivering
   whether the endpoint was unreachable or its shim speaks a protocol this
   server does not. A guest of another build does not: Execute replaces it. *)
let lane_standing_of_unsent ~at ~endpoint = function
  | Preflight_other_build _ -> Lane_other_build { at; endpoint }
  | Preflight_refused detail | Preflight_unanswered detail ->
    Lane_failed { at; endpoint; detail }
;;

(* A lane's standing is a Keeper's: a check run leaves every Keeper's
   standing as it was. *)
let set_lane_standing_for : type lane. lane remote -> lane_standing -> unit =
  fun t standing ->
  match t.principal with
  | Keeper_principal keeper ->
    set_lane_standing ~base_path:t.base_path ~keeper_name:keeper.keeper_name standing
  | Check_principal -> ()
;;

let run_probe_recording ~force ~request_number t =
  let completion = run_probe_coalescing ~force ~request_number t in
  let at = Unix.gettimeofday () in
  set_lane_standing_for t
    (match completion.result with
     | Ok _major -> Lane_answering { at }
     | Error failure -> lane_standing_of_unsent ~at ~endpoint:t.name failure);
  completion
;;

let ask_probe t =
  (run_probe_recording ~force:false ~request_number:(request_probe t) t).result
;;

let run_probe t = Result.map_error preflight_failure_text (ask_probe t)

let rec record_dispatch (shared : shared_state) ~keeper_name record =
  let previous = Atomic.get shared.last_dispatches in
  let remaining = List.remove_assoc keeper_name previous in
  if not (Atomic.compare_and_set shared.last_dispatches previous ((keeper_name, record) :: remaining))
  then record_dispatch shared ~keeper_name record
;;

(* A request that was not sent and a transport failure are the endpoint not
   delivering it, and so is a local timeout: the host budget (connect +
   payload time + slack) ran out before the shim answered, and the shim's own
   timer fires at the payload's time, so the lane stalled. The other failures
   are the shim or the payload answering: the lane works, the command did
   not. *)
let lane_standing_of_dispatch ~endpoint = function
  | Payload_finished { at; status = _ } -> Lane_answering { at }
  | Dispatch_failed { at; failure; detail } ->
    (match failure with
     | Not_sent | Transport_failed | Local_timeout -> Lane_failed { at; endpoint; detail }
     | Shim_refused | Remote_timeout | Trailer_disagreement -> Lane_answering { at })
;;

(* Attribution can run after another command has already finished. Never
   restore a saved record: a different turn may have used the lane since. *)
let record_dispatch_standing : type lane.
    purpose:dispatch_purpose -> lane remote -> dispatch_record -> lane_standing -> unit =
  fun ~purpose t record standing ->
  (match t.principal with
   | Keeper_principal keeper ->
     (match purpose with
      | Keeper_command -> record_dispatch t.shared ~keeper_name:keeper.keeper_name record
      | File_attribution -> ())
   | Check_principal -> ());
  set_lane_standing_for t standing
;;

let record_dispatch_for ?(purpose = Keeper_command) (t : _ remote) record =
  record_dispatch_standing ~purpose t record
    (lane_standing_of_dispatch ~endpoint:t.name record)
;;

(* A request that was not sent, with why it was not. The record says only that
   nothing was sent; the reason decides how the lane stands. *)
let record_unsent_for ~purpose (t : _ remote) failure =
  let at = Unix.gettimeofday () in
  record_dispatch_standing ~purpose t
    (Dispatch_failed { at; failure = Not_sent; detail = preflight_failure_text failure })
    (lane_standing_of_unsent ~at ~endpoint:t.name failure)
;;

let latest_probe (shared : shared_state) =
  (Atomic.get shared.probe_observations).latest
;;

let report_shared ~keeper_name ~lane ~endpoint (shared : shared_state) =
  { lane
  ; endpoint
  ; probe = latest_probe shared
  ; last_dispatch = List.assoc_opt keeper_name (Atomic.get shared.last_dispatches)
  }
;;

let report (t : t) =
  report_shared ~keeper_name:(keeper t).keeper_name
    ~lane:(lane_prefix t.transport) ~endpoint:t.name t.shared
;;

let observed_openssh ~base_path (o : openssh) =
  let identity = openssh_identity ~base_path o in
  Stdlib.Mutex.protect shared_states_mu (fun () -> Hashtbl.find_opt shared_states identity)
;;

let workspace_dispatch ~keeper_name ~base_path (o : openssh) ~ticket =
  let o = bind_workspace ~keeper_name o in
  match o.workspace_keeper with
  | None -> None
  | Some _ ->
    Option.bind (observed_openssh ~base_path o) (fun shared ->
      Keeper_workspace_trace.find shared.workspace_trace ~ticket)
;;

let report_openssh ~keeper_name ~base_path (o : openssh) =
  let o = bind_workspace ~keeper_name o in
  match observed_openssh ~base_path o with
  | Some shared ->
    report_shared ~keeper_name ~lane:"remote_ssh" ~endpoint:o.endpoint.name shared
  | None ->
    { lane = "remote_ssh"; endpoint = o.endpoint.name
    ; probe = Probe_not_asked; last_dispatch = None }
;;

let openssh_probe ~base_path ~assigned_keepers (o : openssh) =
  let observed ssh =
    match observed_openssh ~base_path ssh with
    | Some shared -> latest_probe shared
    | None -> Probe_not_asked
  in
  match o.endpoint.channel with
  | Shell -> observed o
  | Firecracker_pool _ ->
    let time = function
      | Probe_not_asked -> None
      | Probe_answered { observed_at; _ } -> Some observed_at
      | Probe_failed { at; _ } -> Some at
    in
    List.fold_left (fun newest keeper_name ->
      let candidate = observed (bind_workspace ~keeper_name o) in
      if Option.compare Float.compare (time candidate) (time newest) > 0
      then candidate else newest) Probe_not_asked assigned_keepers
;;

(* Whether to ask this endpoint's shim for the acceptance frame: only a shim
   that said so in its probe writes one. An endpoint not yet probed, or whose
   probe failed, is not asked, so the absence of a frame is never read as
   evidence about a shim that cannot send it. *)
let acceptance_requested_of_probe ~(v : Exec_ssh_protocol.major) : probe_answer option -> bool =
  function
  | Some { capabilities; _ } ->
    (match v with
     | Exec_ssh_protocol.V3 ->
       List.mem Exec_ssh_protocol.request_acceptance_capability capabilities
     | Exec_ssh_protocol.V2 -> false)
  | None -> false
;;

(* The protocol major this endpoint's shim speaks, asked once per endpoint
   per process and remembered beside its capabilities. A shim that answers
   no probe -- a guest not up yet, a stub in a test -- gets this build's
   newest version, which is what the dispatch that follows would have sent
   anyway; the failure it is about to meet is the transport's, and it will
   say so in its own words. *)
let wire_major t =
  match Atomic.get t.shared.probe_answer with
  | Some { major; _ } -> major
  | None ->
    (match run_probe t with
     | Ok major -> major
     | Error detail ->
       Log.Keeper.info
         ?keeper_name:(log_keeper_name t)
         "%s probe before the first dispatch failed; framing v%d: %s"
         (lane_prefix t.transport)
         Exec_ssh_protocol.protocol_version
         detail;
       Exec_ssh_protocol.newest)
;;

let boxed (answer : probe_answer) =
  List.mem Exec_ssh_protocol.effect_box_capability answer.capabilities
;;

(* The major to frame a request in, by the shim's answer, or why it is not
   sent. A shim that cannot build the Effect box refuses the request itself,
   but a shim from v0.83.17 or before does not know the box and runs the
   command without one, inside reach of every other Keeper on the host. So the
   shim has to say it has the box before this server sends the command
   (RFC-effect-mode-stays-inside-the-keeper-root, D5). *)
let major_of_answer t ~(mode : Exec_ssh_protocol.mode) (answer : probe_answer) =
  match mode with
  | (Effect | Terminal) when not (boxed answer) ->
    Error
      (Preflight_refused
         (Printf.sprintf
            "%s: endpoint %s: the command was not sent, because the shim (release %s) \
             does not offer %s and could run it outside the Keeper's own folder; %s. If \
             the shim is already current, the host's kernel lacks Landlock ABI 3"
            (code t "effect_box_missing") t.name
            (release_text answer.release)
            Exec_ssh_protocol.effect_box_capability (outdated_shim_repair t)))
  | Effect | Observe | Guest_local | Terminal -> Ok answer.major
;;

let unsent_without_probe t failure =
  map_preflight_failure_text
    (fun detail ->
       transport_error t
         ("the command was not sent, because the shim's probe failed: " ^ detail))
    failure
;;

(* {!major_of_answer} for an [Effect] request, by the cached answer. An answer
   without the box is asked again, because the shim may have been replaced
   since. A probe that gave no answer sends nothing either, but it is the
   connection that failed, so it is reported as one; the next request probes
   again. *)
let effect_major t =
  match Atomic.get t.shared.probe_answer with
  | Some answer when boxed answer -> Ok answer.major
  | Some _ | None ->
    let* (_ : Exec_ssh_protocol.major) =
      Result.map_error (unsent_without_probe t) (ask_probe t)
    in
    (match Atomic.get t.shared.probe_answer with
     | None ->
       Error
         (unsent_without_probe t (Preflight_unanswered "the probe left no answer"))
     | Some answer -> major_of_answer t ~mode:Effect answer)
;;

(* Whether the shim confirmed it accepted this request, read off the front of
   its stderr. Evidence for the operator, not a verdict: no classification
   reads it. [Acceptance_not_asked] is a shim that does not advertise the
   frame, so its absence says nothing. *)
type acceptance_evidence =
  | Acceptance_not_asked
  | Acceptance_not_read
  | Acceptance_read

type receipt_unavailable =
  | Request_not_sent
  | Request_withheld_at_deadline
  | Connection_not_ready
  | Transport_unavailable of acceptance_evidence
  | Peer_receipt_missing
  | Invalid_receipt of string
  | Shim_refused_without_receipt

type execution_observation =
  | Execution_observed of Exec_ssh_protocol.execution_receipt * Exec_ssh_protocol.trailer
  | Execution_unavailable of receipt_unavailable

let acceptance_name = function
  | Acceptance_not_asked -> "not_asked"
  | Acceptance_not_read -> "not_read"
  | Acceptance_read -> "read"
;;

let receipt_unavailable_name = function
  | Request_not_sent -> "request_not_sent"
  | Request_withheld_at_deadline -> "request_withheld_at_deadline"
  | Connection_not_ready -> "connection_not_ready"
  | Transport_unavailable _ -> "transport_unavailable"
  | Peer_receipt_missing -> "peer_receipt_missing"
  | Invalid_receipt _ -> "invalid_receipt"
  | Shim_refused_without_receipt -> "shim_refused_without_receipt"
;;

let execution_observation_to_yojson = function
  | Execution_unavailable reason ->
    let detail = match reason with
      | Transport_unavailable evidence -> ["acceptance_frame", `String (acceptance_name evidence)]
      | Invalid_receipt detail -> ["detail", `String detail]
      | Request_not_sent | Request_withheld_at_deadline | Connection_not_ready
      | Peer_receipt_missing | Shim_refused_without_receipt -> []
    in
    `Assoc
      ([ "status", `String "unavailable"; "reason", `String (receipt_unavailable_name reason) ] @ detail)
  | Execution_observed (receipt, outcome) ->
    let optional_int = function None -> `Null | Some value -> `Int value in
    (* An empty list is left out, not shown as zero: a shim that cannot record
       refused calls sends the same list as a run that made none. *)
    let refused_socket_calls =
      match outcome.observed_syscalls with
      | [] -> []
      | _ :: _ as calls -> ["refused_socket_calls", `Int (List.length calls)]
    in
    `Assoc
      ["status", `String "observed";
       "receipt", Exec_ssh_protocol.execution_receipt_to_yojson receipt;
       "outcome", `Assoc
         (["exit", optional_int outcome.exit; "signal", optional_int outcome.signal;
           "timed_out", `Bool outcome.timed_out;
           "shim_error", `Bool (Option.is_some outcome.shim_error)]
          @ refused_socket_calls)]
;;

(* A shim refusal and a child exit both may lack the optional receipt, but
   only the latter supplies a child status. Preserve that distinction. *)
let completed_execution_observation record raw_stderr =
  match record with
  | Payload_finished _
  | Dispatch_failed { failure = (Shim_refused | Remote_timeout); _ } ->
    Some
      (match Exec_ssh_protocol.parse_trailer raw_stderr,
             Exec_ssh_protocol.parse_execution_receipt raw_stderr with
       | Ok outcome, Ok (Some receipt) -> Execution_observed (receipt, outcome)
       | _ when
           (match record with
            | Dispatch_failed { failure = Shim_refused; _ } -> true
            | Payload_finished _
            | Dispatch_failed
                { failure =
                    ( Not_sent | Local_timeout | Remote_timeout | Transport_failed
                    | Trailer_disagreement )
                ; _
                } -> false) ->
         Execution_unavailable Shim_refused_without_receipt
       | Ok _, Ok None -> Execution_unavailable Peer_receipt_missing
       | Error detail, _ | _, Error detail -> Execution_unavailable (Invalid_receipt detail))
  | Dispatch_failed
      { failure = Not_sent | Local_timeout | Transport_failed | Trailer_disagreement; _ } -> None
;;

module Stdio_request = struct
  type endpoint = t

  type carrier =
    | Process of
        { argv : string list
        ; env : string array
        ; ready_within_sec : float option
        }
    | Guest of { agent : agent_socket; connect_budget_sec : float }

  type carrier_binding =
    | Process_binding of { argv : string list; env_sha256 : string }
    | Guest_binding of
        { socket : string; uid : int; gid : int; connect_budget_sec : float }

  type binding =
    { bound_base_path : string
    ; bound_keeper_name : string
    ; frame_sha256 : string
    ; frame_bytes : int
    ; payload_argv : string list
    ; bound_carrier : carrier_binding
    ; endpoint_sha256 : string
    ; bound_budget_sec : float
    }

  type binding_error = Owner_mismatch | Payload_argv_mismatch

  type t =
    { endpoint : endpoint
    ; request : Exec_ssh_protocol.request
    ; carrier : carrier
    ; budget_sec : float
    ; captured_binding : binding
    }

  let strings_json values = `List (List.map (fun value -> `String value) values)
  let optional_strings_json = function None -> `Null | Some values -> strings_json values
  let sha256 bytes = Agent_core_sha256.hex bytes
  let json_sha256 json = sha256 (Yojson.Safe.to_string json)

  (* These are endpoint declarations, not a second request-header schema.
     Secret environment values only enter the digest; no such JSON is retained. *)
  let transport_binding_json = function
    | Openssh (ssh : openssh) ->
      `Assoc
        [ "kind", `String "openssh"
        ; "endpoint", `String (Exec_ssh_endpoint.to_toml ssh.endpoint)
        ; "ssh_bin", `String ssh.ssh_bin
        ; "identity_file", `String ssh.identity_file
        ; "known_hosts_file", `String ssh.known_hosts_file
        ]
    | Microvm { container_name; shim_path; delivery } ->
      let delivery = match delivery with
        | Exec_per_request { prefix; probe_prefix } ->
          `Assoc
            [ "kind", `String "exec_per_request"
            ; "prefix", strings_json prefix
            ; "probe_prefix", optional_strings_json probe_prefix
            ]
        | Agent_socket { host_socket; expected; connection } ->
          `Assoc
            [ "kind", `String (Keeper_guest_socket.connection_name connection)
            ; "socket", `String host_socket
            ; "uid", `Int expected.uid
            ; "gid", `Int expected.gid
            ]
      in
      `Assoc
        [ "kind", `String "microvm"
        ; "container_name", `String container_name
        ; "shim_path", `String shim_path
        ; "delivery", delivery
        ]
    | Docker_exec { prefix; probe_prefix; container_name; shim_path } ->
      `Assoc
        [ "kind", `String "docker"
        ; "prefix", strings_json prefix
        ; "probe_prefix", optional_strings_json probe_prefix
        ; "container_name", `String container_name
        ; "shim_path", `String shim_path
        ]

  let endpoint_binding_sha256 (endpoint : endpoint) =
    let _, _, _, _, _, max_concurrent_sessions = endpoint.identity in
    let injected =
      `List (List.map (fun (key, value) -> `List [ `String key; `String value ])
        (injected_env endpoint))
    in
    json_sha256
      (`Assoc
        [ "name", `String endpoint.name
        ; "transport", transport_binding_json endpoint.transport
        ; "remote_root", `String endpoint.remote_root
        ; "env_allowlist", strings_json endpoint.env_allowlist
        ; "connect_timeout_sec", `Int endpoint.connect_timeout_sec
        ; "max_concurrent_sessions", `Int max_concurrent_sessions
        ; "gh_config_dir", `String (keeper endpoint).gh_config_dir
        ; "injected_env_sha256", `String (json_sha256 injected)
        ])

  let capture_binding ~(endpoint : endpoint) ~(request : Exec_ssh_protocol.request)
      ~(carrier : carrier) ~budget_sec ~frame : binding =
    let bound_carrier = match carrier with
      | Process { argv; env; ready_within_sec = _ } ->
        Process_binding { argv; env_sha256 = json_sha256 (strings_json (Array.to_list env)) }
      | Guest { agent = { host_socket; expected; _ }; connect_budget_sec } ->
        Guest_binding { socket = host_socket; uid = expected.uid; gid = expected.gid; connect_budget_sec }
    in
    { bound_base_path = endpoint.base_path
    ; bound_keeper_name = (keeper endpoint).keeper_name
    ; frame_sha256 = sha256 frame
    ; frame_bytes = String.length frame
    ; payload_argv = request.argv
    ; bound_carrier
    ; endpoint_sha256 = endpoint_binding_sha256 endpoint
    ; bound_budget_sec = budget_sec
    }

  let validate_binding (value : binding) ~base_path ~keeper_name ~expected_argv =
    if String.trim base_path = "" || String.trim keeper_name = ""
       || not (String.equal value.bound_base_path base_path)
       || not (String.equal value.bound_keeper_name keeper_name)
    then Error Owner_mismatch
    else if value.payload_argv <> expected_argv then Error Payload_argv_mismatch
    else Ok ()

  let binding (prepared : t) ~base_path ~keeper_name ~expected_argv =
    let* () = validate_binding prepared.captured_binding ~base_path ~keeper_name ~expected_argv in
    Ok prepared.captured_binding

  let matches_binding (prepared : t) (value : binding) = prepared.captured_binding = value

  let binding_schema = "keeper-stdio-binding.v1"

  let binding_to_json (value : binding) =
    let carrier = match value.bound_carrier with
      | Process_binding { argv; env_sha256 } ->
        `Assoc
          [ "kind", `String "process"; "argv", strings_json argv
          ; "env_sha256", `String env_sha256 ]
      | Guest_binding { socket; uid; gid; connect_budget_sec } ->
        `Assoc
          [ "kind", `String "guest"; "socket", `String socket
          ; "uid", `Int uid; "gid", `Int gid
          ; "connect_budget_sec", `Float connect_budget_sec ]
    in
    `Assoc
      [ "schema", `String binding_schema
      ; "base_path", `String value.bound_base_path
      ; "keeper_name", `String value.bound_keeper_name
      ; "frame_sha256", `String value.frame_sha256
      ; "frame_bytes", `Int value.frame_bytes
      ; "payload_argv", strings_json value.payload_argv
      ; "carrier", carrier
      ; "endpoint_sha256", `String value.endpoint_sha256
      ; "budget_sec", `Float value.bound_budget_sec
      ]

  let typed_binding_field ~path getter json =
    try Ok (getter json) with
    | Yojson.Safe.Util.Type_error _ -> Error (path ^ " has the wrong JSON type")

  let binding_text ~path = typed_binding_field ~path Yojson.Safe.Util.to_string
  let binding_int ~path = typed_binding_field ~path Yojson.Safe.Util.to_int
  let binding_strings ~path =
    typed_binding_field ~path
      (fun json -> List.map Yojson.Safe.Util.to_string (Yojson.Safe.Util.to_list json))

  let binding_nonblank ~path json =
    let* value = binding_text ~path json in
    if String.trim value = "" then Error (path ^ " must not be blank") else Ok value

  let binding_digest ~path json =
    let* value = binding_text ~path json in
    if String_util.is_lowercase_sha256_hex value then Ok value
    else Error (path ^ " must be a lowercase SHA-256 digest")

  let positive_finite value = Float.is_finite value && Float.compare value 0.0 > 0

  let binding_integer_budget ~path encoded =
    match Float.of_string_opt encoded with
    | Some value when positive_finite value
                      && String.equal (Printf.sprintf "%.0f" value) encoded -> Ok value
    | Some _ | None -> Error (path ^ " must be an exact positive finite integer budget")

  let binding_budget ~path json =
    (* The original store normalizes integral floats to Int/Intlit. Requiring
       the exact decimal roundtrip rejects an integer a float would round. *)
    match (json : Yojson.Safe.t) with
    | `Float value when positive_finite value -> Ok value
    | `Int value -> binding_integer_budget ~path (string_of_int value)
    | `Intlit value -> binding_integer_budget ~path value
    | `Float _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ ->
      Error (path ^ " must be a positive finite budget")

  let carrier_binding_of_json json =
    let path = "binding.carrier" in
    let* fields = typed_binding_field ~path Yojson.Safe.Util.to_assoc json in
    let* kind = match List.assoc_opt "kind" fields with
      | None -> Error (path ^ ".kind is missing")
      | Some value -> binding_text ~path:(path ^ ".kind") value
    in
    match kind with
    | "process" ->
      let* fields = Json_decode_fields.object_fields ~context:path
          ~required:[ "kind"; "argv"; "env_sha256" ] json in
      let* argv = binding_strings ~path:(path ^ ".argv") (List.assoc "argv" fields) in
      let* env_sha256 = binding_digest ~path:(path ^ ".env_sha256")
          (List.assoc "env_sha256" fields) in
      Ok (Process_binding { argv; env_sha256 })
    | "guest" ->
      let* fields = Json_decode_fields.object_fields ~context:path
          ~required:[ "kind"; "socket"; "uid"; "gid"; "connect_budget_sec" ] json in
      let* socket = binding_text ~path:(path ^ ".socket") (List.assoc "socket" fields) in
      let* uid = binding_int ~path:(path ^ ".uid") (List.assoc "uid" fields) in
      let* gid = binding_int ~path:(path ^ ".gid") (List.assoc "gid" fields) in
      let* connect_budget_sec = binding_budget ~path:(path ^ ".connect_budget_sec")
          (List.assoc "connect_budget_sec" fields) in
      Ok (Guest_binding { socket; uid; gid; connect_budget_sec })
    | _ -> Error (path ^ ".kind is unknown")

  let binding_of_json json : (binding, string) result =
    let* fields = Json_decode_fields.object_fields ~context:"binding"
        ~required:[ "schema"; "base_path"; "keeper_name"; "frame_sha256"; "frame_bytes"
          ; "payload_argv"; "carrier"; "endpoint_sha256"; "budget_sec" ] json in
    let field name = List.assoc name fields in
    let* schema = binding_text ~path:"binding.schema" (field "schema") in
    let* () = if String.equal schema binding_schema then Ok ()
      else Error "binding.schema is unknown" in
    let* bound_base_path = binding_nonblank ~path:"binding.base_path" (field "base_path") in
    let* bound_keeper_name = binding_nonblank ~path:"binding.keeper_name" (field "keeper_name") in
    let* frame_sha256 = binding_digest ~path:"binding.frame_sha256" (field "frame_sha256") in
    let* frame_bytes = binding_int ~path:"binding.frame_bytes" (field "frame_bytes") in
    let* () = if frame_bytes > 0 then Ok () else Error "binding.frame_bytes must be positive" in
    let* payload_argv = binding_strings ~path:"binding.payload_argv" (field "payload_argv") in
    let* bound_carrier = carrier_binding_of_json (field "carrier") in
    let* endpoint_sha256 = binding_digest ~path:"binding.endpoint_sha256" (field "endpoint_sha256") in
    let* bound_budget_sec = binding_budget ~path:"binding.budget_sec" (field "budget_sec") in
    Ok { bound_base_path; bound_keeper_name; frame_sha256; frame_bytes; payload_argv
       ; bound_carrier; endpoint_sha256; bound_budget_sec }

  type refusal =
    | Docker_unavailable
    | Mode_unavailable of string
    | Invalid_request of string
    | Probe_unavailable of string
    | Interactive_unavailable of
        { major : Exec_ssh_protocol.major; capabilities : string list }
    | Effect_box_unavailable of string

  let prepare ?(mode = Exec_ssh_protocol.Effect) ~timeout_sec endpoint
      ~argv ~env ~cwd =
    if not (Float.is_finite timeout_sec) || Float.compare timeout_sec 0.0 <= 0 then
      Error (Invalid_request "interactive request timeout must be finite and greater than zero")
    else
    let prepared_carrier =
      match endpoint.transport with
      | Docker_exec _ -> Error Docker_unavailable
      | Microvm _ | Openssh _ ->
        let process argv ~ready_within_sec =
          Process { argv; ready_within_sec;
            env = Env_keeper_scrub.filter_environment (Unix.environment ()) }
        in
        (match carrier endpoint with
         | Local_process { request; _ } -> Ok (process request ~ready_within_sec:None)
         | Ssh_client { openssh; request } ->
           Ok (process request ~ready_within_sec:(Some (ready_wait_sec openssh)))
         | Guest_agent agent ->
           Ok (Guest { agent; connect_budget_sec = float_of_int endpoint.connect_timeout_sec }))
    in
    match prepared_carrier with
    | Error refusal -> Error refusal
    | Ok prepared_carrier ->
      let mode_check =
        match endpoint.transport, mode with
        | Microvm _, Exec_ssh_protocol.Guest_local ->
          Error (Mode_unavailable microvm_guest_local_unavailable_reason)
        | (Microvm _ | Docker_exec _ | Openssh _), Exec_ssh_protocol.Terminal ->
          Error (Mode_unavailable terminal_mode_unavailable_reason)
        | (Microvm _ | Docker_exec _),
            (Exec_ssh_protocol.Effect | Exec_ssh_protocol.Observe)
        | Docker_exec _, Exec_ssh_protocol.Guest_local
        | Openssh _,
            (Exec_ssh_protocol.Effect | Exec_ssh_protocol.Observe | Exec_ssh_protocol.Guest_local) ->
          Ok ()
      in
      match mode_check with
      | Error refusal -> Error refusal
      | Ok () ->
        let budget_sec = local_wall_budget endpoint timeout_sec in
        let budgets_valid = positive_finite budget_sec &&
          match prepared_carrier with
          | Process _ -> true
          | Guest { connect_budget_sec; _ } -> positive_finite connect_budget_sec
        in
        if not budgets_valid then
          Error (Invalid_request "interactive host and Guest connect budgets must be finite and greater than zero")
        else
        match wire_env endpoint env with
        | Error detail -> Error (Invalid_request detail)
        | Ok env ->
          let injected = injected_env endpoint in
          let env = injected @ List.filter (fun (name, _) -> not (List.mem_assoc name injected)) env in
          let remote_root = workspace_root endpoint in
          match remote_cwd endpoint ~request_root:remote_root (Option.value cwd ~default:remote_root) with
          | Error detail -> Error (Invalid_request detail)
          | Ok cwd ->
            let request : Exec_ssh_protocol.request =
              { v = Exec_ssh_protocol.V3; argv; env; cwd; remote_root;
                timeout_sec; stdin = Exec_ssh_protocol.Interactive; mode;
                acceptance_frame = false; live_paths = false }
            in
            match Exec_ssh_protocol.encode_request request ~stdin:"" with
            | Error detail -> Error (Invalid_request detail)
            | Ok frame ->
              let captured_binding =
                capture_binding ~endpoint ~request ~carrier:prepared_carrier ~budget_sec ~frame
              in
              Ok { endpoint; request; carrier = prepared_carrier;
                   budget_sec; captured_binding }

  type launch =
    { carrier : carrier
    ; frame : string
    ; budget_sec : float
    ; acceptance_frame : bool
    ; admit_ready : (unit -> unit) option
    }

  type runtime = Process_runtime | Guest_runtime

  let runtime (prepared : t) =
    match prepared.carrier with
    | Process _ -> Process_runtime
    | Guest _ -> Guest_runtime

  let probe_answer endpoint =
    match Atomic.get endpoint.shared.probe_answer with
    | Some answer -> Ok answer
    | None ->
      match run_probe endpoint with
      | Error detail -> Error (Probe_unavailable detail)
      | Ok _ ->
        match Atomic.get endpoint.shared.probe_answer with
        | Some answer -> Ok answer
        | None -> Error (Probe_unavailable "probe completed without a decoded answer")

  let with_lease prepared use =
    with_workspace_dispatch @@ fun () ->
    Eio.Switch.run (fun sw ->
      let _channel, pool = take_channel ~sw prepared.endpoint.shared in
      let admit_ready = Option.map (fun slots () ->
        take_over prepared.endpoint.shared;
        ignore (take_session ~sw slots : session)) pool in
      match probe_answer prepared.endpoint with
      | Error refusal -> Error refusal
      | Ok answer ->
        let supported =
          match answer.major with
          | Exec_ssh_protocol.V2 -> false
          | Exec_ssh_protocol.V3 ->
            List.mem Exec_ssh_protocol.interactive_stdin_capability answer.capabilities
        in
        if not supported then
          Error (Interactive_unavailable { major = answer.major; capabilities = answer.capabilities })
        else
          let box =
            match prepared.request.mode with
            | Exec_ssh_protocol.Effect | Exec_ssh_protocol.Terminal ->
              Result.map ignore (effect_major prepared.endpoint)
            | Exec_ssh_protocol.Observe | Exec_ssh_protocol.Guest_local -> Ok ()
          in
          match box with
          | Error failure -> Error (Effect_box_unavailable (preflight_failure_text failure))
          | Ok () ->
          let acceptance_frame = acceptance_requested_of_probe ~v:answer.major (Some answer) in
          let request = { prepared.request with acceptance_frame } in
          match Exec_ssh_protocol.encode_request request ~stdin:"" with
          | Error detail -> Error (Invalid_request detail)
          | Ok frame ->
            let carrier = match prepared.carrier with
              | Process process -> Process { process with env = Array.copy process.env }
              | Guest guest -> Guest guest
            in
            Ok (use { carrier; frame; budget_sec = prepared.budget_sec; acceptance_frame; admit_ready }))

  type completion =
    { dispatch : dispatch_record
    ; execution : execution_observation
    }

  type terminal =
    | Local_status of Unix.process_status
    | Guest_exit of Exec_ssh_protocol.Relay.exit_status

  let record_incomplete prepared ~failure ~detail =
    record_dispatch_for prepared.endpoint
      (Dispatch_failed { at = Unix.gettimeofday (); failure; detail })

  type response_failure =
    | Malformed_response of string
    | Response_mismatch of string

  let bound_response prepared raw_stderr =
    match split_final_trailer raw_stderr with
    | Error detail -> Error (Malformed_response detail)
    | Ok (_, trailer_bytes) ->
      match Exec_ssh_protocol.parse_trailer trailer_bytes with
      | Error detail -> Error (Malformed_response detail)
      | Ok trailer when trailer.v <> prepared.request.v ->
        Error (Response_mismatch "result trailer major differs from the prepared request")
      | Ok trailer ->
        match Exec_ssh_protocol.parse_execution_receipt trailer_bytes with
        | Error detail -> Error (Malformed_response detail)
        | Ok (Some receipt) when receipt.mode <> prepared.request.mode ->
          Error (Response_mismatch "execution receipt mode differs from the prepared request")
        | Ok (Some _) | Ok None -> Ok trailer

  let complete (prepared : t) ~terminal ~raw_stderr ~prior =
    let failed failure detail =
      Dispatch_failed { at = Unix.gettimeofday (); failure; detail }
    in
    let finished status = Payload_finished { at = Unix.gettimeofday (); status } in
    let carrier_result =
      match prepared.carrier, terminal with
      | Process _, Local_status status ->
        (match transport_failure prepared.endpoint status with
         | Some detail -> Error (Malformed_response detail)
         | None ->
           match status with
           | Unix.WEXITED code -> Ok code
           | Unix.WSIGNALED signal ->
             Error (Malformed_response (Printf.sprintf "carrier ended on signal %d" signal))
           | Unix.WSTOPPED signal ->
             Error (Malformed_response (Printf.sprintf "carrier stopped on signal %d" signal)))
      | Guest _, Guest_exit (Exec_ssh_protocol.Relay.Exited code) -> Ok code
      | Guest _, Guest_exit (Exec_ssh_protocol.Relay.Signaled signal) ->
        Error (Malformed_response (Printf.sprintf "guest shim ended on signal %d" signal))
      | Process _, Guest_exit _ | Guest _, Local_status _ ->
        Error (Response_mismatch "terminal carrier differs from the prepared request")
    in
    let response = match carrier_result with
      | Error detail -> Error detail
      | Ok _ -> bound_response prepared raw_stderr
    in
    let dispatch =
          match carrier_result, response with
          | _, Error (Malformed_response detail) -> failed Transport_failed detail
          | _, Error (Response_mismatch detail) -> failed Trailer_disagreement detail
          | Ok 0, Ok trailer when trailer.timed_out ->
            failed Remote_timeout (remote_timeout_error prepared.endpoint prepared.request.timeout_sec)
          | Ok 1, Ok { shim_error = Some detail; _ } ->
            failed Shim_refused detail
          | Ok 0, Ok { exit = Some code; signal = None; shim_error = None; _ } ->
            finished (Unix.WEXITED code)
          | Ok 0, Ok { signal = Some signal; exit = None; shim_error = None; _ } ->
            finished (Unix.WSIGNALED signal)
          | (Ok _ | Error (Malformed_response _ | Response_mismatch _)), Ok _ ->
            failed Trailer_disagreement "transport status and result trailer disagree"
    in
    let execution =
      match response with
      | Error (Response_mismatch detail) ->
        Execution_unavailable (Invalid_receipt detail)
      | Error (Malformed_response _) -> prior
      | Ok _ ->
        Option.value (completed_execution_observation dispatch raw_stderr) ~default:prior
    in
    record_dispatch_for prepared.endpoint dispatch;
    { dispatch; execution }
end

type stdout_mode = Text_capture | Binary_bytes

(* How one request came back. [Wire_status] is the transport process's own
   status; the spent budget of a [Local_process] reads as
   [Process_eio.timed_out_status]. [Wire_exit_chunk] is the shim's exit code
   from a guest agent's exit chunk, and is never read as a spent budget. The
   other two are the budget running out, or a connection that ended or broke
   before the request's own end was read, to a guest agent or over ssh. *)
type wire_end =
  | Wire_status of Unix.process_status
  | Wire_exit_chunk of int
  | Wire_timed_out
  | Wire_broken of string

type wire =
  | Wire_not_sent of preflight_failure  (* the guest agent took no request *)
  | Wire_not_ready of  (* the ready line never came, so nothing was written *)
      { detail : string
      ; raw_stderr : string
      }
  | Wire_withheld of  (* the caller's deadline came first, so nothing was written *)
      { detail : string
      ; raw_stderr : string
      }
  | Wire_answered of
      { ended : wire_end
      ; stdout : string
      ; raw_stderr : string
      }

(* A request on its way out. [frame] gives the payload the time that was planned
   for it, and [budget] is what the whole exchange may take then. Over ssh with
   a deadline, what is left for the payload is known only once the machine is
   ready, which can be a VM's boot later. [within] then makes the request again
   for no more than those seconds. *)
type outgoing =
  { frame : string
  ; budget : float
  ; within : float -> (Keeper_ssh_connection.request, string) result
  }

let send_to_process request ~outgoing:{ frame; budget; within = _ } ~on_request_write
      ~on_stdout_chunk ~on_stderr_chunk =
  on_request_write ();
  let status, stdout, raw_stderr =
    Process_eio.run_argv_with_stdin_held_open_and_status_split
      ~timeout_sec:budget
      ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
      ~on_stdout_chunk
      ~on_stderr_chunk
      ~stdin_content:frame
      request
  in
  Wire_answered { ended = Wire_status status; stdout; raw_stderr }
;;

let send_to_agent t agent ~outgoing:{ frame; budget; within = _ } ~on_request_write
      ~on_stdout_chunk ~on_stderr_chunk =
  match
    run_agent_socket t ~on_request_write ~on_stdout_chunk ~on_stderr_chunk ~budget_sec:budget agent
      (Keeper_guest_socket.Run { frame })
  with
  | Error detail -> Wire_not_sent (Preflight_unanswered detail)
  | Ok (Keeper_guest_socket.Not_sent not_sent) ->
    Wire_not_sent (agent_not_sent_failure not_sent)
  | Ok (Keeper_guest_socket.Exited { code; stdout; stderr }) ->
    Wire_answered { ended = Wire_exit_chunk code; stdout; raw_stderr = stderr }
  | Ok (Keeper_guest_socket.Timed_out { stdout; stderr }) ->
    Wire_answered { ended = Wire_timed_out; stdout; raw_stderr = stderr }
  | Ok (Keeper_guest_socket.Broken { reason; stdout; stderr }) ->
    Wire_answered { ended = Wire_broken reason; stdout; raw_stderr = stderr }
;;

(* [session] holds the channel. Only a ready pool channel needs a second
   slot, shared by the commands of all Keepers. *)
let send_over_ssh (openssh : openssh) lease ~base_path ~trace ~(answer : probe_answer option)
      ~session ~admit_ready ~deadline ~(outgoing : outgoing) ~on_request_write
      ~on_stdout_chunk ~on_stderr_chunk =
  let left deadline = Monotonic_deadline.remaining_seconds deadline -. finish_allowance_sec in
  let patience_sec = answer_sec () in
  let ready_within_sec =
    match deadline with
    | None -> patience_sec
    | Some deadline -> left deadline |> Float.min patience_sec |> Float.max 0.
  in
  let send command on_request_write =
    (* The server can end the channel while its caller waits for the pool.
       Keep every slot on the caller's switch until ownership passes to
       this ssh. Both callbacks run on its owning domain. *)
    let held = ref (Some [hand_over session]) in
    let on_ended () =
      let releases = !held in
      held := None;
      Option.iter (List.iter (fun release -> release ())) releases
    in
    let admit = Option.map (fun take () ->
      let* slot = take () in
      match !held with
      | None -> Error "the SSH channel ended before command admission"
      | Some releases ->
        held := Some (hand_over slot :: releases);
        Ok ()) admit_ready
    in
    let request () =
      match deadline with
      | None -> Ok { Keeper_ssh_connection.text = outgoing.frame; timeout_sec = outgoing.budget }
      | Some deadline -> outgoing.within (left deadline)
    in
    Keeper_ssh_connection.run ?admit lease ~command
      ~ready_line ~ready_within_sec ~request ~on_request_write
      ~on_stdout_chunk ~on_stderr_chunk ~on_ended
  in
  let command = ssh_command openssh Run_shim in
  let result =
    match openssh.workspace_keeper, answer with
    | Some keeper, Some probe when List.mem "masc-workspace-ticket-v1" probe.capabilities ->
      (* No task, tool, command or file data in the SSH command line. *)
      Keeper_workspace_trace.with_channel trace ~base_path
        ~keeper_name:(Keeper_id.Keeper_name.to_string keeper)
        (fun ~ticket ~writing ->
          send (command ^ " " ^ ticket) (fun () -> on_request_write (); writing ()))
    | Some _, (Some _ | None) | None, _ -> send command on_request_write
  in
  match result with
  | Not_ready { cause; stderr = raw_stderr; connection } ->
    let detail = request_not_ready ?connection ~waited_sec:ready_within_sec cause in
    (match cause with
     | Withdrawn _ -> Wire_withheld { detail; raw_stderr }
     (* The machine did not get the time it has to answer. *)
     | Ready_line_late ->
       let detail = match openssh.workspace_keeper with
         | None -> detail
         | Some _ -> pool_wait_hint detail
       in
       if ready_within_sec < patience_sec then Wire_withheld { detail; raw_stderr }
       else Wire_not_ready { detail; raw_stderr }
     | Other_first_line _ | Ended_before_ready _ | Ended_before_input _ | Failed_before_ready _ ->
       Wire_not_ready { detail; raw_stderr })
  | Exited { status; stdout; stderr; connection } ->
    let ended =
      match connection with
      | None -> Wire_status status
      | Some ended -> Wire_broken (connection_ended ended)
    in
    Wire_answered { ended; stdout; raw_stderr = stderr }
  | Timed_out { stdout; stderr } ->
    Wire_answered { ended = Wire_timed_out; stdout; raw_stderr = stderr }
  | Broken { reason; stdout; stderr } ->
    Wire_answered { ended = Wire_broken reason; stdout; raw_stderr = stderr }
;;

type 'taken dispatch_start =
  | Start of 'taken * float
  | Withheld of string

(* With a request deadline, the payload gets only what the deadline leaves
   after the host's [overhead], so the waits before a dispatch end once that
   share is gone: a slot taken later could not start the request. Without a
   deadline, a call waits as long as they take, and the payload gets
   [timeout_sec]. *)
let start_within deadline ~overhead ~timeout_sec take =
  match deadline with
  | None -> Start (take (), timeout_sec)
  | Some deadline ->
    let payload_time () = Monotonic_deadline.remaining_seconds deadline -. overhead in
    let no_time_left () =
      Withheld
        (Printf.sprintf
           "the request deadline left no time after this endpoint's %.0fs start and drain allowance"
           overhead)
    in
    let wait_limit = payload_time () in
    if wait_limit <= 0.
    then no_time_left ()
    else
      let waited =
        match Eio_context.get_clock_opt () with
        | Some clock -> Eio.Time.with_timeout clock wait_limit (fun () -> Ok (take ()))
        | None ->
          (* Without a clock the waits cannot be cut short; the deadline still
             decides below whether the request starts. *)
          Ok (take ())
      in
      (match waited with
       | Error `Timeout ->
         Withheld
           (Printf.sprintf
              "a free session slot, the endpoint's connection or its version probe did not \
               come while the request deadline still left time beyond this endpoint's %.0fs \
               start and drain allowance"
              overhead)
       | Ok taken ->
         let left = payload_time () in
         if left <= 0. then no_time_left () else Start (taken, Float.min timeout_sec left))
;;

(* With a [capture_dir], both streams also go to files, whole where the
   previews keep a head and a tail, as on the Docker lane. A result and a time
   limit are read from the trailer, which the shim writes when it has stopped
   relaying, so the files then hold every byte it sent. It stops
   [Shim_stream.drain_grace_sec] after the command ended even when output is
   still on its way, and its trailer does not say so. A lane that failed has no
   result to go with its files, and nobody would publish them. *)
let with_output_files capture_dir run =
  let module Capture = Process_output_capture in
  let module Target = Masc_exec.Sandbox_target in
  match capture_dir with
  | None -> run (fun _stream _bytes -> ())
  | Some capture_dir ->
    let outcome, files =
      Capture.with_capture ~capture_dir (fun capture ->
        let outcome = run (fun stream bytes -> Capture.append capture ~stream bytes) in
        (match outcome with
         | Target.Ran _ | Target.Transport_failed { failure = Payload_timed_out; _ } ->
           Eio.Cancel.protect (fun () ->
             Capture.end_of_stream capture ~stream:Stdout;
             Capture.end_of_stream capture ~stream:Stderr)
         | Target.Transport_failed { failure = Lane_unavailable | Runner_deadline _; _ } -> ());
        outcome)
    in
    (match outcome with
     | Target.Ran result -> Target.Ran { result with output_files = Some files }
     | Target.Transport_failed result ->
       (match result.failure with
        | Payload_timed_out ->
          Target.Transport_failed { result with output_files = Some files }
        | Lane_unavailable | Runner_deadline _ ->
          Capture.remove files;
          outcome))
;;

let runner_for_root ?(purpose = Keeper_command) ?(stdout_mode = Text_capture) ?(checking = false)
      ?(mode = Exec_ssh_protocol.Effect) ?(live_paths = false)
      ?capture_dir ?on_receipt ?deadline ~request_root ~timeout_sec t =
  (* A real remote exit/signal is [Ran]; a transport that failed before or
     instead of producing one is [Transport_failed]. Every arm below that
     used to return [Unix.WEXITED 1, _, <error>] was a transport failure the
     old 3-tuple could not tell apart from grep's real exit 1 -- the silent
     failure the read backend then read as "no match". *)
  let ran status stdout stderr =
    Masc_exec.Sandbox_target.Ran { output_files = None; status; stdout; stderr }
  in
  (* The same failure [settle] records, carried in the outcome as the one
     distinction a caller acts on: a payload stopped by its time budget, or a
     lane that delivered nothing. *)
  let transport_failed ?(stdout = "") ?(prefix_stderr = "") ~failure reason =
    let failure : Masc_exec.Sandbox_target.transport_failure =
      match failure with
      | Remote_timeout -> Masc_exec.Sandbox_target.Payload_timed_out
      (* Local_timeout is the host budget (connect + T + slack) running out
         before the shim answered: the shim's own timer fires at T, so this
         is a stalled lane, and a timeout status would invite a longer
         [timeout_sec] against it. *)
      | Not_sent | Local_timeout | Transport_failed | Shim_refused | Trailer_disagreement ->
        Masc_exec.Sandbox_target.Lane_unavailable
    in
    Masc_exec.Sandbox_target.Transport_failed
      { failure; output_files = None; reason; stdout; stderr = append_error prefix_stderr reason }
  in
  fun ~on_stdout_chunk ~on_stderr_chunk ~stdin_content ~argv ~env ~cwd ->
    let observation = ref (Execution_unavailable Request_not_sent) in
    let unavailable reason = observation := Execution_unavailable reason in
    (* The dispatch layer may catch a transport exception and turn it into a
       synthetic status. Publish our last boundary even on that path, so an
       interrupted wire can never masquerade as a remote process exit. *)
    Fun.protect
      ~finally:(fun () ->
        Option.iter (fun notify ->
          match Fs_compat.execution_context () with
          | Fs_compat.Eio_fiber -> Eio.Cancel.protect (fun () -> notify !observation)
          | Fs_compat.Non_eio -> notify !observation) on_receipt)
      (fun () ->
    match (match t.transport, mode with
      | (Docker_exec _ | Microvm _ | Openssh _), Exec_ssh_protocol.Terminal ->
        Error terminal_mode_unavailable_reason
      | Docker_exec _, (Exec_ssh_protocol.Effect | Exec_ssh_protocol.Guest_local) ->
        Error "docker_observe_mode_required: Docker host mounts require the filesystem and network Observe box"
      | Microvm _, Exec_ssh_protocol.Guest_local ->
        Error microvm_guest_local_unavailable_reason
      | Docker_exec _, Exec_ssh_protocol.Observe
      | Microvm _, (Exec_ssh_protocol.Effect | Exec_ssh_protocol.Observe)
      | Openssh _, (Exec_ssh_protocol.Effect | Exec_ssh_protocol.Observe | Exec_ssh_protocol.Guest_local) ->
        wire_env t env) with
    | Error error -> transport_failed ~failure:Not_sent error
    | Ok env ->
      let injected = injected_env t in
      let env =
        (* Injected values are the only writers of their names: an
           allowlisted caller copy would otherwise depend on libc getenv
           duplicate order. *)
        injected
        @ List.filter (fun (name, _) -> not (List.mem_assoc name injected)) env
      in
      let stdin = Option.value stdin_content ~default:"" in
      let cwd = match cwd with Some cwd -> cwd | None -> request_root in
      (match remote_cwd t ~request_root cwd with
       | Error error -> transport_failed ~failure:Not_sent error
       | Ok cwd ->
      Eio.Switch.run (fun sw ->
      let carrier = carrier t in
      (* Both probe a first-time endpoint, so the capability is read after
         them, not beside them. *)
      let major () =
        match mode with
        | Exec_ssh_protocol.Effect | Exec_ssh_protocol.Terminal -> effect_major t
        | Exec_ssh_protocol.Observe | Exec_ssh_protocol.Guest_local -> Ok (wire_major t)
      in
      let refused failure = Request_not_sent, failure in
      (* What the request goes out on, with the shim's answer it is framed by.
         [sw] gives the slot back from the moment it is taken, so a deadline
         that wins the race against the taking cannot keep it. *)
      let take () =
        match carrier with
        | Local_process { request; _ } ->
          let* v = Result.map_error refused (major ()) in
          let (_ : session) = take_session ~sw t.shared.semaphore in
          Ok (v, Atomic.get t.shared.probe_answer, send_to_process request)
        | Guest_agent agent ->
          let* v = Result.map_error refused (major ()) in
          let (_ : session) = take_session ~sw t.shared.semaphore in
          Ok (v, Atomic.get t.shared.probe_answer, send_to_agent t agent)
        | Ssh_client { openssh; _ } ->
          (* The slot comes first: a connection borrowed before it could be
             due for replacement by the time the slot is free. *)
          let session, pool = take_channel ~sw t.shared in
          let admit_ready = Option.map (fun slots () ->
            if not checking then take_over t.shared;
            match start_within deadline ~overhead:finish_allowance_sec ~timeout_sec
                    (fun () -> take_session ~sw slots) with
            | Start (slot, _) -> Ok slot
            | Withheld detail -> Error detail) pool
          in
          unavailable Connection_not_ready;
          let pool_open =
            if checking then None else Option.map (fun _ -> Keeper_ssh_connection.Command) pool
          in
          let* lease =
            Result.bind (ssh_connection t openssh) (fun connection ->
              Keeper_ssh_connection.borrow ?pool_open ~sw connection
              |> Result.map_error (opening_detail t.transport))
            |> Result.map_error (fun detail ->
              ( Connection_not_ready
              , Preflight_unanswered
                  (transport_error t ("the request was not sent: " ^ detail)) ))
          in
          unavailable Request_not_sent;
          let* v, answer =
            Result.map_error refused
              (match Keeper_ssh_connection.first_answer lease with
               | None ->
                 let* v = major () in
                 Ok (v, Atomic.get t.shared.probe_answer)
               | Some probe ->
                 let* answer =
                   Result.map_error (unsent_without_probe t) (answer_of_opening t probe)
                 in
                 let* v = major_of_answer t ~mode answer in
                 (* A probe that runs beside this request records its own
                    answer, and may not have done so yet. *)
                 Ok (v, Some answer))
          in
          Ok (v, answer, send_over_ssh openssh lease ~base_path:t.base_path
                           ~trace:t.shared.workspace_trace ~answer ~session ~admit_ready ~deadline)
      in
      match start_within deadline ~overhead:(dispatch_overhead_sec t) ~timeout_sec take with
      | Withheld detail ->
        (* Nothing was written and the endpoint did nothing wrong, so no lane
           failure is recorded. *)
        unavailable Request_withheld_at_deadline;
        transport_failed ~failure:Not_sent (transport_error t detail)
      | Start (Error (reason, failure), _) ->
        unavailable reason;
        record_unsent_for ~purpose t failure;
        transport_failed ~failure:Not_sent (preflight_failure_text failure)
      | Start (Ok (v, answer, send), planned_sec) ->
      (* What the payload gets in the end. *)
      let payload_sec = ref planned_sec in
      let acceptance_frame =
        (* A v2 frame cannot carry the request, so a probe that changed
           between the two reads never yields a frame that cannot be encoded. *)
        acceptance_requested_of_probe ~v answer
      in
      let request timeout_sec : Exec_ssh_protocol.request =
        { v
        ; argv
        ; env
        ; cwd
        ; remote_root = request_root
        ; timeout_sec
        ; stdin = Exec_ssh_protocol.Framed (Int64.of_int (String.length stdin))
        ; mode
        ; acceptance_frame
        ; live_paths
        }
      in
      let encode timeout_sec = Exec_ssh_protocol.encode_request (request timeout_sec) ~stdin in
      let budget_for timeout_sec =
        match carrier, deadline with
        | Ssh_client _, Some _ -> finish_allowance_sec +. timeout_sec
        (* A machine that is only slow has as long to say that the
           payload ended as it has for any other answer. *)
        | Ssh_client _, None -> answer_sec () +. timeout_sec
        | (Local_process _ | Guest_agent _), (Some _ | None) -> local_wall_budget t timeout_sec
      in
      let within left =
        if left <= 0.
        then Error "the machine was ready too late for the request's deadline"
        else (
          payload_sec := Float.min planned_sec left;
          encode !payload_sec
          |> Result.map (fun text ->
            { Keeper_ssh_connection.text; timeout_sec = budget_for !payload_sec }))
      in
      (match encode planned_sec with
       | Error error -> transport_failed ~failure:Not_sent error
       | Ok frame ->
         if Atomic.compare_and_set t.shared.first_dispatch_logged false true
         then log_first_dispatch t;
         with_output_files capture_dir @@ fun keep ->
           (* Every transport hands back the bytes the endpoint wrote: a
              Keeper reads its own namespace in its output, as it does in its
              cwd. *)
           let binary_capture_failure = ref None in
           let binary_output = match stdout_mode with Binary_bytes -> Some (Buffer.create 4096) | Text_capture -> None in
           let deliver_stdout chunk =
             keep Process_output_capture.Stdout chunk;
             Option.iter (fun emit -> emit chunk) on_stdout_chunk in
           let receive_stdout = match binary_output with
             | None -> deliver_stdout
             | Some buffer -> (fun chunk ->
                 (match !binary_capture_failure with
                  | Some _ -> ()
                  | None -> (try Buffer.add_string buffer chunk with (Out_of_memory | Invalid_argument _) as exn -> binary_capture_failure := Some exn));
                 deliver_stdout chunk) in
           let payload_stderr_capture = Exec_buffer.create
               ~head_cap:Common.max_process_capture_head_bytes
               ~tail_cap:Common.max_process_capture_tail_bytes in
           let pending_stderr_payload = ref [] in
           let stderr_stream =
             Stderr.create ~callback:(fun bytes ->
               Exec_buffer.add_string payload_stderr_capture bytes;
               pending_stderr_payload := bytes :: !pending_stderr_payload)
               ~acceptance_frame
               ~on_accepted:(fun () -> unavailable (Transport_unavailable Acceptance_read)) ()
           in
           let deliver_stderr_payload update =
             update ();
             let payload = List.rev !pending_stderr_payload in
             pending_stderr_payload := [];
             List.iter (keep Process_output_capture.Stderr) payload;
             (* Preserve the finite collector's callback-error policy, but
                only after receipt retention and the payload preview advance
                through every byte already received in this chunk. *)
             Option.iter (fun emit -> List.iter emit payload) on_stderr_chunk
           in
           let receive_stderr bytes =
             deliver_stderr_payload (fun () -> stream_stderr_chunk stderr_stream bytes)
           in
           let on_request_write () =
             unavailable
               (Transport_unavailable
                  (if acceptance_frame then Acceptance_not_read else Acceptance_not_asked))
           in
           (match carrier with
            | Ssh_client _ -> unavailable Connection_not_ready
            | Local_process _ | Guest_agent _ -> ());
           let wire =
             send ~outgoing:{ frame; budget = budget_for planned_sec; within } ~on_request_write
               ~on_stdout_chunk:receive_stdout ~on_stderr_chunk:receive_stderr
           in
           let budget = budget_for !payload_sec in
           let settle_stderr () =
             deliver_stderr_payload (fun () ->
               settle_stderr_head stderr_stream;
               flush_stderr_payload stderr_stream (Stderr.tail stderr_stream))
           in
           (* No byte of the request was written, so it cannot have run. *)
           let not_sent ?prefix_stderr failure =
             let failure = map_preflight_failure_text (transport_error t) failure in
             record_unsent_for ~purpose t failure;
             transport_failed ?prefix_stderr ~failure:Not_sent
               (preflight_failure_text failure)
           in
           match wire with
           | Wire_not_sent failure ->
             unavailable Request_not_sent;
             not_sent failure
           | Wire_not_ready { detail; raw_stderr } ->
             unavailable Connection_not_ready;
             settle_stderr ();
             not_sent ~prefix_stderr:raw_stderr (Preflight_unanswered detail)
           | Wire_withheld { detail; raw_stderr } ->
             (* As above, the endpoint did nothing wrong. *)
             unavailable Request_withheld_at_deadline;
             settle_stderr ();
             transport_failed ~prefix_stderr:raw_stderr ~failure:Not_sent
               (transport_error t detail)
           | Wire_answered { ended; stdout; raw_stderr = wire_preview } ->
           deliver_stderr_payload (fun () -> settle_stderr_head stderr_stream);
           (* Process/guest captures are previews, not a control-frame owner.
              Keep the complete unresolved suffix for receipt settlement and
              capture only emitted payload bytes in the bounded preview. *)
           let control_tail = Stderr.tail stderr_stream in
           (* A process helper can return a spawn/transport diagnostic that
              never traversed a stream callback. Retain this preview only for
              failure reporting; it is never authoritative receipt input. *)
           let diagnostic_stderr =
             if not acceptance_frame then wire_preview
             else match Exec_ssh_protocol.split_acceptance_head wire_preview with
               | Exec_ssh_protocol.Head_frame {preamble;rest;_} -> preamble ^ rest
               | Exec_ssh_protocol.Head_pending -> Exec_ssh_protocol.settle_acceptance_head wire_preview
               | Exec_ssh_protocol.Head_payload -> wire_preview
           in
           let local_timed_out =
             match ended with
             | Wire_status status ->
               Process_eio.exit_reason_of_status status = Process_eio.Timed_out
             | Wire_timed_out -> true
             | Wire_exit_chunk _ | Wire_broken _ -> false
           in
           let settle record triple =
             Option.iter (fun value -> observation := value)
               (completed_execution_observation record control_tail);
             record_dispatch_for ~purpose t record;
             triple
           in
           let failed failure detail =
             Dispatch_failed { at = Unix.gettimeofday (); failure; detail }
           in
           let finished status = Payload_finished { at = Unix.gettimeofday (); status } in
           match !binary_capture_failure with
           | Some error ->
             let detail = "binary_stdout_capture_failed: " ^ Printexc.to_string error in
             settle (failed Transport_failed detail) (transport_failed ~failure:Transport_failed detail)
           | None ->
           match split_final_trailer control_tail with
           | Error detail ->
             deliver_stderr_payload (fun () -> flush_stderr_payload stderr_stream control_tail);
             let failure, error =
               if local_timed_out
               then Local_timeout, local_timeout_error t budget
               else
                 Transport_failed,
                 transport_error t
                   (match ended with
                    | Wire_broken reason -> reason
                    | Wire_status _ | Wire_exit_chunk _ | Wire_timed_out -> detail)
             in
             settle (failed failure error)
               (transport_failed ~failure ~stdout
                  ~prefix_stderr:diagnostic_stderr error)
           | Ok (streamed_payload, trailer_bytes) ->
             deliver_stderr_payload (fun () -> flush_stderr_payload stderr_stream streamed_payload);
             let stdout = match binary_output with Some buffer -> Buffer.contents buffer | None -> stdout in
             let payload_stderr = Exec_buffer.render payload_stderr_capture in
             let broken detail =
               let error = transport_error t detail in
               settle (failed Transport_failed error)
                 (transport_failed ~failure:Transport_failed ~stdout ~prefix_stderr:payload_stderr error)
             in
             (* The shim's own exit status, read against its trailer. *)
             let by_trailer status =
               match Exec_ssh_protocol.parse_trailer trailer_bytes with
               | Error error ->
                 let error = transport_error t error in
                 settle (failed Transport_failed error)
                   (transport_failed ~failure:Transport_failed ~stdout ~prefix_stderr:payload_stderr error)
               | Ok trailer
                 when trailer.timed_out && status = Unix.WEXITED 0 ->
                 let error = remote_timeout_error t !payload_sec in
                 settle (failed Remote_timeout error)
                   (transport_failed ~failure:Remote_timeout ~stdout ~prefix_stderr:payload_stderr error)
               | Ok { shim_error = Some error; _ }
                 when status = Unix.WEXITED 1 ->
                 settle (failed Shim_refused error)
                   (transport_failed ~failure:Shim_refused ~stdout ~prefix_stderr:payload_stderr error)
               | Ok { exit = Some code; signal = None; shim_error = None; _ }
                 when status = Unix.WEXITED 0 ->
                 settle (finished (Unix.WEXITED code))
                   (ran (Unix.WEXITED code) stdout payload_stderr)
               | Ok { signal = Some signal; exit = None; shim_error = None; _ }
                 when status = Unix.WEXITED 0 ->
                 settle (finished (Unix.WSIGNALED signal))
                   (ran (Unix.WSIGNALED signal) stdout payload_stderr)
               | Ok _ ->
                 let error =
                   transport_error t "transport status and result trailer disagree"
                 in
                 settle (failed Trailer_disagreement error)
                   (transport_failed ~failure:Trailer_disagreement ~stdout ~prefix_stderr:payload_stderr error)
             in
             (match local_timed_out, ended with
              | true, (Wire_status _ | Wire_exit_chunk _ | Wire_timed_out | Wire_broken _)
              | false, Wire_timed_out ->
                let error = local_timeout_error t budget in
                settle (failed Local_timeout error)
                  (transport_failed ~failure:Local_timeout ~stdout ~prefix_stderr:payload_stderr error)
              | false, Wire_broken detail -> broken detail
              | false, Wire_status status ->
                (match transport_failure t status with
                 | Some detail -> broken detail
                 | None -> by_trailer status)
              | false, Wire_exit_chunk code -> by_trailer (Unix.WEXITED code))))))
;;

let runner ?purpose ?stdout_mode ?mode ?live_paths ?capture_dir ?on_receipt ?deadline
      ~timeout_sec t =
  runner_for_root ?purpose ?stdout_mode ?mode ?live_paths ?capture_dir ?on_receipt ?deadline
    ~request_root:(workspace_root t) ~timeout_sec t
;;

let of_check_box ~base_path (o : openssh) : check_box =
  let identity = openssh_identity ~base_path o in
  { name = o.endpoint.name
  ; transport = Openssh o
  ; remote_root = Exec_ssh_endpoint.effective_remote_root o.endpoint
  ; env_allowlist = o.endpoint.env_allowlist
  ; connect_timeout_sec = o.endpoint.connect_timeout_sec
  ; base_path
  ; principal = Check_principal
  ; identity
  ; shared = shared_state identity
  }
;;

let check_box_remote_root (t : check_box) = t.remote_root

(* A check run's requests are jailed below the endpoint root it was declared
   with, never above it. Each request names its own root: making and
   removing a run's folder happens at the endpoint root, the run itself in
   its folder. *)
let check_box_runner ?stdout_mode ?on_receipt ?deadline ~request_root ~timeout_sec
      (t : check_box) =
  let root = Keeper_remote_path.normalize_remote t.remote_root in
  let requested = Keeper_remote_path.normalize_remote request_root in
  if Filename.is_relative request_root || not (remote_path_within ~root requested)
  then
    Error
      (Printf.sprintf "check_run_root_outside_endpoint: %s is not %s or below it"
         requested root)
  else
    Ok
      (runner_for_root ?stdout_mode ~mode:Exec_ssh_protocol.Effect ?on_receipt ?deadline
         ~request_root:requested ~timeout_sec t)
;;

let bootstrap_keeper_control_root ~timeout_sec t =
  match t.transport with
  | Openssh _ ->
    let run = runner_for_root ~request_root:t.remote_root ~timeout_sec t in
    run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
      ~argv:[ "mkdir"; "-p"; keeper_control_root t ] ~env:[||]
      ~cwd:(Some t.remote_root)
  | Microvm _ | Docker_exec _ ->
    let reason =
      Printf.sprintf
        "%s_keeper_control_root_bootstrap_unsupported: endpoint %s is not remote SSH"
        (lane_prefix t.transport) t.name
    in
    Masc_exec.Sandbox_target.Transport_failed
      { failure = Masc_exec.Sandbox_target.Lane_unavailable
      ; output_files = None
      ; reason
      ; stdout = ""
      ; stderr = reason
      }
;;

(* ── Preflight ───────────────────────────────────────────────────────── *)

type access =
  | Read_only
  | Read_write

(* What one preflight pass found. The free-disk floor guards data a call
   leaves on the host, so it is the one step a reader does not need:
   [writable] is [readable] with that step added, in the order the steps run. *)
type preflight_verdict =
  { readable : (unit, preflight_failure) result
  ; writable : (unit, preflight_failure) result
  }

type preflight_cache_entry =
  { checked_at : float
  ; requests_before_probe : int
  ; verdict : preflight_verdict
  }

type preflight_identity = endpoint_identity * string * string * (string * string) list

type preflight_slot =
  { refresh : Cross_context_mutex.t
  ; entry : preflight_cache_entry option Atomic.t
  }

let preflight_cache : (preflight_identity, preflight_slot) Hashtbl.t = Hashtbl.create 8
let preflight_cache_mu = Stdlib.Mutex.create ()

let preflight_cache_key (t : t) =
  let keeper = keeper t in
  t.identity, keeper.keeper_name, keeper.gh_config_dir, keeper.injected_env
;;

(* Only the registry is shared across identities. Invalidation detaches the
   entire slot so a check still running cannot repopulate the new cache. *)
let preflight_slot t =
  let key = preflight_cache_key t in
  Stdlib.Mutex.protect preflight_cache_mu (fun () ->
    match Hashtbl.find_opt preflight_cache key with
    | Some slot -> slot
    | None ->
      let slot = { refresh = Cross_context_mutex.create (); entry = Atomic.make None } in
      Hashtbl.add preflight_cache key slot;
      slot)
;;

let verdict_for access verdict =
  match access with
  | Read_only -> verdict.readable
  | Read_write -> verdict.writable
;;

(* How long an earlier pass answers this caller. A reader that the pass let
   through reuses it for [ssh_read_ttl_sec]: a reader leaves nothing on the
   disk, and its own command reports a host that went away since. A refusal and
   every answer a writer relies on keep [ssh_ttl_sec], so a freed disk or a
   repaired workspace is noticed within that time. Each step costs a request
   to the endpoint. A check the endpoint did not answer is asked again: the
   endpoint may be back, and nothing it said refuses the caller. *)
let cached_preflight ~now ~access ~ttl = function
  | None -> None
  | Some entry ->
    let reusable_for =
      match access, verdict_for access entry.verdict with
      | Read_only, Ok () ->
        Some (Float.max ttl (float_of_int (Env_config_sandbox.Preflight.ssh_read_ttl_sec ())))
      | Read_write, Ok () | (Read_only | Read_write), Error (Preflight_refused _) -> Some ttl
      | (Read_only | Read_write), Error (Preflight_unanswered _ | Preflight_other_build _) ->
        None
    in
    (match reusable_for with
     | Some seconds when now -. entry.checked_at < seconds -> Some entry.verdict
     | Some _ | None -> None)
;;

let invalidate_preflight t =
  Stdlib.Mutex.protect preflight_cache_mu (fun () ->
    Hashtbl.remove preflight_cache (preflight_cache_key t))
;;

(* Whether this endpoint's shim can build the box. The shim says
   so itself through the probe's [capabilities], so the answer is the
   binary's rather than a guess from the profile; a guest whose shim
   predates the box, or a host without Landlock, answers no and the request
   keeps the judge. Asked once per endpoint per process: a guest is never
   probed by the lane otherwise (see [Keeper_sandbox_remote_lane]), and an
   OpenSSH endpoint's preflight has usually answered already. A probe that
   fails is a deployment already failing loudly elsewhere; here it is a no. *)
let observe_supported t =
  let advertised capabilities =
    List.mem Exec_ssh_protocol.observe_capability capabilities
  in
  match Atomic.get t.shared.probe_answer with
  | Some { capabilities; _ } -> advertised capabilities
  | None ->
    (match run_probe t with
     | Ok _major ->
       (match Atomic.get t.shared.probe_answer with
        | Some { capabilities; _ } -> advertised capabilities
        | None -> false)
     | Error error ->
       Log.Keeper.warn
         ?keeper_name:(log_keeper_name t)
         "%s probe before an observe run failed; the request keeps the judge: %s"
         (lane_prefix t.transport)
         error;
       false)
;;

(* [test -d] writes nothing to stderr: it answers by exit code alone. A
   failure reported as "exit=1 stderr=" therefore says a check failed without
   saying what it looked at, and the operator cannot act on it. The argv is
   what was actually run, so it carries the path the check was about.

   Every preflight argv is a fixed shape built in [perform_preflight] --
   git --version, rg --version, two test -d, df -Pk, gh auth status -- and
   carries paths rather than credentials. A future preflight that needs a
   secret has to keep it out of argv, the same rule the runner already
   follows. *)
let preflight_argv_for_log argv =
  Exec_policy.truncate_for_log (String.concat " " argv)
;;

(* Whether a check that did not run its command was refused by the shim, as
   its receipt says. Every other end gave no answer: the connection failed or
   was cut, or the shim's or this server's time ran out. *)
let refused_by_shim (failure : Masc_exec.Sandbox_target.transport_failure) receipt =
  match failure, receipt with
  | (Payload_timed_out | Runner_deadline _), _ -> false
  | ( Lane_unavailable
    , Some
        (Execution_observed _ | Execution_unavailable Shim_refused_without_receipt) ) -> true
  | ( Lane_unavailable
    , ( None
      | Some
          (Execution_unavailable
            ( Request_not_sent | Request_withheld_at_deadline | Connection_not_ready
            | Transport_unavailable _ | Peer_receipt_missing | Invalid_receipt _ )) ) ) -> false
;;

let run_preflight_command_at ~purpose t ~request_root ~cwd ~error_code argv =
  let receipt = ref None in
  let run =
    runner_for_root ~purpose ~checking:true ~request_root
      ~on_receipt:(fun observation -> receipt := Some observation)
      ~timeout_sec:(answer_sec ()) t
  in
  match
    run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
      ~argv ~env:[||] ~cwd:(Some cwd)
  with
  | Masc_exec.Sandbox_target.Transport_failed { failure; reason; stderr; _ } ->
    let text =
      Printf.sprintf "%s: endpoint %s reason=%s stderr=%s"
        (code t "preflight_unavailable") t.name reason
        (Exec_policy.truncate_for_log stderr)
    in
    Error
      (if refused_by_shim failure !receipt
       then Preflight_refused text
       else Preflight_unanswered text)
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 0; stdout; _ } ->
    Ok stdout
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED exit_code; stderr; _ } ->
    Error
      (Preflight_refused
         (Printf.sprintf "%s: endpoint %s ran [%s] exit=%d stderr=%s"
            error_code t.name (preflight_argv_for_log argv) exit_code
            (Exec_policy.truncate_for_log stderr)))
  | Masc_exec.Sandbox_target.Ran
      { status = (Unix.WSIGNALED signal | Unix.WSTOPPED signal); stderr; _ } ->
    Error
      (Preflight_refused
         (Printf.sprintf "%s: endpoint %s ran [%s] signal=%d stderr=%s"
            error_code t.name (preflight_argv_for_log argv) signal
            (Exec_policy.truncate_for_log stderr)))
;;

let run_preflight_command ~purpose t ~error_code argv =
  let resolved_root = workspace_root t in
  run_preflight_command_at ~purpose t ~request_root:resolved_root ~cwd:resolved_root
    ~error_code argv
;;

let run_endpoint_preflight_command ~purpose t ~error_code argv =
  run_preflight_command_at ~purpose t ~request_root:t.remote_root ~cwd:t.remote_root
    ~error_code argv
;;

(* A failed [gh auth status] is not an identity verdict by itself. With the
   endpoint off the network -- microvm [network_mode = "none"], measured
   2026-09-02 on one Keeper -- gh cannot reach api.github.com and folds that
   transport failure into "The token ... is invalid.", so the preflight
   reported remote_github_identity_missing for a token that was valid on the
   host and byte-identical in the guest, and the keeper idled on a blocker
   that did not exist. Ask the endpoint whether the API answers at all
   before repeating gh's verdict: an unreachable API withholds it. curl
   absent (127) keeps the old classification rather than inventing a verdict
   this probe cannot make. No [-f]: any HTTP answer, including an error
   status, proves the transport. *)
type github_transport =
  | Api_reachable
  | Api_unreachable of string
  | Probe_absent

let github_api_probe_argv =
  [ "curl"; "-sS"; "-o"; "/dev/null"; "--max-time"; "8"; "https://api.github.com" ]

let github_transport t =
  let run = runner ~timeout_sec:(answer_sec ()) t in
  let status, _stdout, _stderr =
    Masc_exec.Sandbox_target.status_tuple
      (run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
         ~argv:github_api_probe_argv ~env:[||] ~cwd:(Some (workspace_root t)))
  in
  match status with
  | Unix.WEXITED 0 -> Api_reachable
  | Unix.WEXITED 127 -> Probe_absent
  | Unix.WEXITED code -> Api_unreachable (Printf.sprintf "exit=%d" code)
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
    Api_unreachable (Printf.sprintf "signal=%d" signal)
;;

(* Admission verifies any login the operator provisioned for this Keeper.
   The check looks for gh's [hosts.yml] under the endpoint's GH_CONFIG_DIR.
   An endpoint that confirms it has no login can be admitted for local work. *)
type github_identity_intent =
  | Login_provisioned
  | No_login_configured

let github_hosts_path t = Filename.concat (gh_config_dir t) "hosts.yml"

let github_identity_intent t =
  let run = runner ~timeout_sec:(answer_sec ()) t in
  (* Matched rather than collapsed with [status_tuple]: that helper gives an
     unavailable lane [WEXITED 1], which is this probe's "no login" answer, so
     an endpoint that never ran [test] would skip the identity preflight
     (#38890). Only a probe that ran and found no file says so. *)
  match
    run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
      ~argv:[ "test"; "-s"; github_hosts_path t ]
      ~env:[||] ~cwd:(Some (workspace_root t))
  with
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 1; _ } -> No_login_configured
  | Masc_exec.Sandbox_target.Ran
      { status = Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _; _ }
  | Masc_exec.Sandbox_target.Transport_failed _ -> Login_provisioned
;;

let whitespace_tokens line =
  line
  |> String.split_on_char ' '
  |> List.concat_map (String.split_on_char '\t')
  |> List.filter (fun token -> token <> "")
;;

let available_kib output =
  output
  |> String.split_on_char '\n'
  |> List.filter (fun line -> String.trim line <> "")
  |> List.rev
  |> List.find_map (fun line ->
    match whitespace_tokens line with
    | _filesystem :: _blocks :: _used :: available :: _ ->
      int_of_string_opt available
    | _ -> None)
;;

(* The box is asked for here, not left to the first command: a shim without
   it is the endpoint's answer, and the command's own refusal does not say
   that. The refusal is recorded as that command's would be. The probe alone
   leaves the lane answering, and this lane takes no Effect command. *)
let perform_endpoint_preflight ~purpose ~probe t =
  let* (_ : Exec_ssh_protocol.major) = probe in
  let* (_ : Exec_ssh_protocol.major) =
    Result.map_error
      (fun failure ->
         record_unsent_for ~purpose t failure;
         failure)
      (effect_major t)
  in
  let* _ =
    run_endpoint_preflight_command ~purpose t ~error_code:(code t "root_missing")
      [ "test"; "-d"; t.remote_root ]
  in
  Ok ()
;;

let perform_workspace_preflight ~purpose t =
  let* _ =
    run_endpoint_preflight_command ~purpose t ~error_code:(code t "keeper_root_missing")
      [ "test"; "-d"; workspace_root t ]
  in
  Ok ()
;;

let perform_payload_tool_preflight ~purpose t =
  let* _ =
    run_preflight_command ~purpose t ~error_code:"remote_git_unavailable"
      [ "git"; "--version" ]
  in
  let* _ =
    run_preflight_command ~purpose t ~error_code:"remote_ripgrep_unavailable"
      [ "rg"; "--version" ]
  in
  Ok ()
;;

(* A host under the floor still answers a read, and the commands that free
   space run on the same host. Only a [Read_write] caller is refused for this
   step; see [perform_preflight]. *)
let perform_disk_preflight ~purpose t =
  let* disk =
    run_preflight_command ~purpose t ~error_code:(code t "disk_probe_failed")
      [ "df"; "-Pk"; workspace_root t ]
  in
  let minimum = Env_config_sandbox.Preflight.ssh_disk_free_min_kib () in
  match available_kib disk with
  | Some available when available >= minimum -> Ok ()
  | Some available ->
    Error
      (Preflight_refused
         (Printf.sprintf
            "%s: endpoint %s available_kib=%d minimum_kib=%d"
            (code t "disk_low") t.name available minimum))
  | None ->
    Error
      (Preflight_refused
         (Printf.sprintf
            "%s: endpoint %s returned unparseable df output"
            (code t "disk_probe_failed") t.name))
;;

(* After the last logout gh can leave an empty YAML mapping in a nonempty
   file. Compare the complete file on the endpoint. It may contain secrets
   and must never be read back here. Only an exact match counts. A missing
   cmp, unreadable file or transport error preserves the original refusal. *)
let empty_logout_mapping t =
  let run = runner ~timeout_sec:(answer_sec ()) t in
  match
    run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:(Some "{}\n")
      ~argv:[ "cmp"; "-s"; github_hosts_path t; "-" ]
      ~env:[||] ~cwd:(Some (workspace_root t))
  with
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 0; _ } -> true
  | Masc_exec.Sandbox_target.Ran
      { status = Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _; _ }
  | Masc_exec.Sandbox_target.Transport_failed _ -> false
;;

let perform_identity_preflight t =
  let* () =
    match github_identity_intent t with
    | No_login_configured ->
      Log.Keeper.info
        "remote endpoint %s has no GitHub login at %s; identity preflight \
         skipped"
        t.name (github_hosts_path t);
      Ok ()
    | Login_provisioned ->
    match
      run_preflight_command ~purpose:Keeper_command t
        ~error_code:"remote_github_identity_missing"
        [ "env"; "GH_CONFIG_DIR=" ^ gh_config_dir t; "gh"; "auth"; "status" ]
    with
    | Ok _ -> Ok ()
    | Error _ when empty_logout_mapping t -> Ok ()
    | Error failure ->
      let identity_error = preflight_failure_text failure in
      (match github_transport t with
       | Api_reachable | Probe_absent -> Error identity_error
       | Api_unreachable cause ->
         Error
           (Printf.sprintf
              "remote_github_unreachable: endpoint %s cannot reach \
               https://api.github.com (curl %s), identity verdict withheld -- %s"
              t.name cause identity_error))
  in
  Ok ()
;;

let perform_preflight ~purpose ~probe t =
  let readable =
    let* () = perform_endpoint_preflight ~purpose ~probe t in
    let* () = perform_workspace_preflight ~purpose t in
    perform_payload_tool_preflight ~purpose t
  in
  let writable = Result.bind readable (fun () -> perform_disk_preflight ~purpose t) in
  { readable; writable }
;;

let check_endpoint_preflight t =
  Result.map_error preflight_failure_text
    (perform_endpoint_preflight ~purpose:Keeper_command ~probe:(ask_probe t) t)
;;

let check_workspace_preflight t =
  Result.map_error preflight_failure_text (perform_workspace_preflight ~purpose:Keeper_command t)
;;

let refresh_preflight ~purpose ~force ~request_number t =
  (* NDT-OK: age the cache from the start of the check. *)
  let checked_at = Unix.gettimeofday () in
  let probe = run_probe_recording ~force ~request_number t in
  let verdict = perform_preflight ~purpose ~probe:probe.result t in
  (* A check command the shim stopped at its own time limit is a shim that
     answered, and that dispatch leaves the lane answering. The check has no
     answer all the same, and no call gets past it. *)
  (match verdict.readable with
   | Error ((Preflight_unanswered _ | Preflight_other_build _) as failure) ->
     set_lane_standing_for t
       (lane_standing_of_unsent ~at:(Unix.gettimeofday ()) ~endpoint:t.name failure)
   | Ok () | Error (Preflight_refused _) -> ());
  { checked_at; requests_before_probe = probe.requests_before_start; verdict }
;;

let shared_preflight ~purpose ~force ~access ~ttl t =
  let slot = preflight_slot t in
  let before = Atomic.get slot.entry in
  (* NDT-OK: wall time controls only readiness-cache freshness. *)
  let now = Unix.gettimeofday () in
  match if force then None else cached_preflight ~now ~access ~ttl before with
  | Some verdict -> verdict
  | None ->
    (* Ordinary callers share the pass that finished while they waited,
       even when that pass took longer than the TTL. A new arrival still
       checks the TTL. A forced caller needs a probe begun after its request. *)
    let request_number = request_probe t in
    Cross_context_mutex.with_lock slot.refresh (fun () ->
      let after = Atomic.get slot.entry in
      match after with
      | Some entry when request_number < entry.requests_before_probe
                        || (not force && before != after) -> entry.verdict
      | Some _ | None ->
        let entry = refresh_preflight ~purpose ~force ~request_number t in
        Atomic.set slot.entry (Some entry);
        entry.verdict)
;;

let check_preflight ?(purpose = Keeper_command) ?(force = false) ?(access = Read_write) t =
  let ttl = float_of_int (Env_config_sandbox.Preflight.ssh_ttl_sec ()) in
  let verdict =
    if ttl > 0.0 then shared_preflight ~purpose ~force ~access ~ttl t
    else (
      invalidate_preflight t;
      (refresh_preflight ~purpose ~force ~request_number:(request_probe t) t).verdict)
  in
  verdict_for access verdict
;;

let check_admission_preflight t =
  let* () = Result.map_error preflight_failure_text (check_preflight ~force:true t) in
  perform_identity_preflight t
;;

module For_testing = struct
  let run_probe = run_probe
  let clear_preflight_cache () =
    Stdlib.Mutex.protect preflight_cache_mu (fun () -> Hashtbl.clear preflight_cache)
end
