(* The masc-exec-shim guest agent; see shim_agent.mli. agent_stub.c holds the
   syscalls OCaml's Unix library does not have. *)

module Relay = Exec_ssh_protocol.Relay
module Policy = Shim_policy_relay

external remount_root_read_only : unit -> unit
  = "ocaml_shim_agent_remount_root_read_only"

external drop_privileges : int -> int -> unit = "ocaml_shim_agent_drop_privileges"
external root_read_only : unit -> bool = "ocaml_shim_agent_root_read_only"
external no_new_privs : unit -> bool = "ocaml_shim_agent_no_new_privs"

external mark_inherited_descriptors_close_on_exec : unit -> unit
  = "ocaml_shim_agent_cloexec_inherited"

external listen_vsock : int -> int -> Unix.file_descr = "ocaml_shim_agent_listen_vsock"
external accept_vsock : Unix.file_descr -> Unix.file_descr option
  = "ocaml_shim_agent_accept_vsock"
external sync_filesystem : Unix.file_descr -> unit = "ocaml_shim_agent_sync_filesystem"

type owner =
  { uid : int
  ; gid : int
  }

(* (uid_t)-1 tells setresuid to leave an id as it is, so the largest id a
   process can hold is one less. *)
let largest_id = 0xFFFF_FFFE

let parse_id text =
  if text <> "" && String.for_all (fun c -> c >= '0' && c <= '9') text
  then (
    match int_of_string_opt text with
    | Some id when id <= largest_id -> Some id
    | Some _ | None -> None)
  else None
;;

let parse_owner text =
  let not_owner () = Error (Printf.sprintf "owner %S is not UID:GID in decimal" text) in
  match String.split_on_char ':' text with
  | [ uid_text; gid_text ] ->
    (match parse_id uid_text, parse_id gid_text with
     | Some uid, Some gid ->
       if uid = 0 || gid = 0
       then
         Error
           (Printf.sprintf
              "owner %S names root; the agent serves only as a Keeper's uid and gid"
              text)
       else Ok { uid; gid }
     | None, (Some _ | None) | Some _, None -> not_owner ())
  | [] | [ _ ] | _ :: _ :: _ :: _ -> not_owner ()
;;

type start_error =
  | Not_root of { euid : int }
  | Socket_path_relative of string
  | Socket_directory_failed of
      { directory : string
      ; detail : string
      }
  | Socket_directory_off_root of { directory : string }
  | Listen_failed of
      { socket : string
      ; detail : string
      }
  | Remount_failed of string
  | Root_writable
  | Root_check_failed of string
  | Policy_unavailable of string
  | Drop_failed of string

let start_error_to_string = function
  | Not_root { euid } ->
    Printf.sprintf
      "the agent starts as root to bind its socket and then drops to the Keeper's \
       uid; its effective uid is %d"
      euid
  | Socket_path_relative socket -> Printf.sprintf "socket path %S is relative" socket
  | Socket_directory_failed { directory; detail } ->
    Printf.sprintf "socket directory %s: %s" directory detail
  | Socket_directory_off_root { directory } ->
    Printf.sprintf
      "socket directory %s is on another filesystem than /; the --publish-socket relay \
       reaches only sockets on the container's root filesystem"
      directory
  | Listen_failed { socket; detail } -> Printf.sprintf "listen on %s: %s" socket detail
  | Remount_failed detail -> "re-mount / read-only: " ^ detail
  | Root_writable -> "the Firecracker guest root must already be read-only"
  | Root_check_failed detail -> "check read-only root: " ^ detail
  | Policy_unavailable detail -> "policy relay: " ^ detail
  | Drop_failed detail -> "drop to the Keeper's uid and gid: " ^ detail
;;

let unix_detail error call argument =
  if argument = ""
  then Printf.sprintf "%s: %s" call (Unix.error_message error)
  else Printf.sprintf "%s %s: %s" call argument (Unix.error_message error)
;;

(* Root's, and nobody else's: a payload runs as the Keeper's uid and cannot
   enter it, so it can neither remove the socket nor bind its own there. *)
let socket_directory_perm = 0o700

(* Connections the kernel holds while the agent forks a relay. A Keeper's
   concurrent requests stay far below it; the measured stand-in used the
   same value (RFC section 4.3). *)
let listen_backlog = 64

let make_socket_directory directory =
  let failed detail = Error (Socket_directory_failed { directory; detail }) in
  match Unix.mkdir directory socket_directory_perm with
  | exception Unix.Unix_error (error, call, argument) ->
    failed (unix_detail error call argument)
  | () ->
    (* mkdir's mode passes through the umask; set it exactly. *)
    (match Unix.chmod directory socket_directory_perm with
     | () -> Ok ()
     | exception Unix.Unix_error (error, call, argument) ->
       failed (unix_detail error call argument))
;;

let on_root_filesystem directory =
  match Unix.stat directory, Unix.stat "/" with
  | here, root ->
    if here.Unix.st_dev = root.Unix.st_dev
    then Ok ()
    else Error (Socket_directory_off_root { directory })
  | exception Unix.Unix_error (error, call, argument) ->
    Error (Socket_directory_failed { directory; detail = unix_detail error call argument })
;;

let listen socket =
  let failed error call argument =
    Error (Listen_failed { socket; detail = unix_detail error call argument })
  in
  match Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 with
  | exception Unix.Unix_error (error, call, argument) -> failed error call argument
  | listener ->
    (match
       Unix.bind listener (Unix.ADDR_UNIX socket);
       Unix.listen listener listen_backlog
     with
     | () -> Ok listener
     | exception Unix.Unix_error (error, call, argument) ->
       Unix.close listener;
       failed error call argument)
;;

let remount () =
  match remount_root_read_only () with
  | () -> Ok ()
  | exception Unix.Unix_error (error, call, argument) ->
    Error (Remount_failed (unix_detail error call argument))
;;

let drop owner =
  match drop_privileges owner.uid owner.gid with
  | () -> Ok ()
  | exception Unix.Unix_error (error, call, argument) ->
    Error (Drop_failed (unix_detail error call argument))
  | exception Failure detail -> Error (Drop_failed detail)
;;

type address = Published of string | Vsock

let bind = function
  | Published socket ->
    let open Result.Syntax in
    if Filename.is_relative socket
    then Error (Socket_path_relative socket)
    else (
      let directory = Filename.dirname socket in
      let* () = make_socket_directory directory in
      let* () = on_root_filesystem directory in
      listen socket)
  | Vsock ->
    (match listen_vsock Relay.vsock_port listen_backlog with
     | fd -> Ok fd
     | exception Unix.Unix_error (error, call, argument) ->
       Error (Listen_failed
         { socket = Printf.sprintf "vsock port %d" Relay.vsock_port
         ; detail = unix_detail error call argument }))
;;

let prepare_root = function
  | Published _ -> remount ()
  | Vsock ->
    (* The root block device is read-only from boot. Never remount a
       misconfigured guest and make its hello look like a successful boot. *)
    (match root_read_only () with
     | true -> Ok ()
     | false -> Error Root_writable
     | exception Unix.Unix_error (error, call, argument) ->
       Error (Root_check_failed (unix_detail error call argument)))
;;

let policy_route ~uid = function
  | Published _ -> Policy.mounted_socket Relay.policy_socket_path
  | Vsock ->
    (* The launcher writes this file only on the read-only provision drive
       of a policy guest. *)
    if Policy.provisioned ~path:"/run/masc/policy.env" ~uid then Some Policy.Host_vsock
    else None
;;

(* Bind before dropping CAP_NET_BIND_SERVICE, and before any payload runs. *)
let bind_policy ~uid address =
  match
    Option.map
      (fun route ->
         Policy.listen_loopback ~port:Relay.policy_port ~backlog:listen_backlog, route)
      (policy_route ~uid address)
  with
  | policy -> Ok policy
  | exception Unix.Unix_error (error, call, _) ->
    Error (Policy_unavailable (unix_detail error call ""))
;;

let start_agent address ~owner =
  let open Result.Syntax in
  let euid = Unix.geteuid () in
  if euid <> 0
  then Error (Not_root { euid })
  else (
    let* listener = bind address in
    let prepare () =
      let* () = prepare_root address in
      let* policy = bind_policy ~uid:owner.uid address in
      match drop owner with
      | Ok () -> Ok policy
      | Error error ->
        Option.iter (fun (tcp, _) -> Unix.close tcp) policy;
        Error error
    in
    match prepare () with
    | Ok policy -> Ok (listener, policy)
    | Error error ->
      Unix.close listener;
      Error error)
;;

let start ~socket ~owner = Result.map fst (start_agent (Published socket) ~owner)

let hello () : Relay.hello =
  { Relay.relay_version = Relay.version
  ; source_identity = Source_identity.current
  ; root_read_only = root_read_only ()
  ; uid = Unix.geteuid ()
  ; gid = Unix.getegid ()
  ; no_new_privs = no_new_privs ()
  }
;;

(* Bytes waiting for a nonblocking descriptor, oldest first. *)
module Pending = struct
  type t =
    { pieces : string Queue.t
    ; mutable offset : int (* bytes of the oldest piece already written *)
    ; mutable length : int (* bytes still waiting, over every piece *)
    }

  let create () = { pieces = Queue.create (); offset = 0; length = 0 }
  let length t = t.length
  let is_empty t = t.length = 0

  let push t piece =
    if piece <> ""
    then (
      Queue.push piece t.pieces;
      t.length <- t.length + String.length piece)
  ;;

  let clear t =
    Queue.clear t.pieces;
    t.offset <- 0;
    t.length <- 0
  ;;

  (* Writes what [fd] takes now from the oldest piece. Raises what
     [Unix.single_write_substring] raises. *)
  let write_some t fd =
    match Queue.peek_opt t.pieces with
    | None -> ()
    | Some piece ->
      let remaining = String.length piece - t.offset in
      let written = Unix.single_write_substring fd piece t.offset remaining in
      t.length <- t.length - written;
      if written = remaining
      then (
        ignore (Queue.pop t.pieces : string);
        t.offset <- 0)
      else t.offset <- t.offset + written
  ;;
end

(* How many bytes may wait in one direction before the relay stops reading
   the side that fills it. The shim then blocks on a full pipe: the same
   back-pressure a slow reader puts on [container exec] today. *)
let pending_high_water = 4 * Relay.max_payload_bytes

(* How a program's stdin arrives, and what its end means. *)
type stdin_mode =
  | Finite  (** Raw bytes that are all delivered before stdin closes. *)
  | Interactive  (** Raw bytes; the host's half-close cancels what is left. *)
  | Interactive_blocks
      (** Length-prefixed blocks; an empty one cancels what is left. *)

(* Firecracker translates EOF at the host socket into a shutdown of both
   directions. A zero-length input block closes only the shim's stdin. Keep
   the two header bytes separate from the relay's reusable payload buffer,
   since a header can arrive over two polls with output in between. *)
module Input = struct
  type progress = Header of int | Payload of int
  type t = Raw | Blocks of { header : bytes; mutable progress : progress }
  type event = Received of int | Need_more | End_input | Disconnected

  let create = function
    | Finite | Interactive -> Raw
    | Interactive_blocks ->
      Blocks { header = Bytes.create Relay.input_block_header_bytes; progress = Header 0 }
  ;;

  let can_read input ~room =
    match input with
    | Blocks { progress = Header _; _ } -> true
    | Raw | Blocks { progress = Payload _; _ } -> room > 0
  ;;

  let read input conn buffer ~room =
    match input with
    | Raw ->
      (match Unix.read conn buffer 0 room with
       | 0 -> End_input
       | count -> Received count)
    | Blocks block ->
      match block.progress with
      | Header offset ->
        let size = Bytes.length block.header in
        (match Unix.read conn block.header offset (size - offset) with
         | 0 -> Disconnected
         | count when offset + count < size ->
           block.progress <- Header (offset + count);
           Need_more
         | _ ->
           match Bytes.get_uint16_be block.header 0 with
           | 0 -> End_input
           | size -> block.progress <- Payload size; Need_more)
      | Payload left ->
        match Unix.read conn buffer 0 (min room left) with
        | 0 -> Disconnected
        | count ->
          block.progress <- (if count = left then Header 0 else Payload (left - count));
          Received count
  ;;
end

type output =
  { fd : Unix.file_descr
  ; chunk : string -> Relay.chunk
  }

let rec write_all fd text offset =
  if offset < String.length text
  then (
    match Unix.single_write_substring fd text offset (String.length text - offset) with
    | written -> write_all fd text (offset + written)
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> write_all fd text offset)
;;

let rec waitpid_retrying pid =
  match Unix.waitpid [] pid with
  | _, status -> status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_retrying pid
;;

let exit_of_status ~host_signal_number = function
  | Unix.WEXITED code -> Relay.Exited code
  | Unix.WSIGNALED signal -> Relay.Signaled (host_signal_number signal)
  (* waitpid without WUNTRACED never reports a stop; read like a signal, as
     Exec_shim.trailer_of_status reads it. *)
  | Unix.WSTOPPED signal -> Relay.Signaled (host_signal_number signal)
;;

let no_disk () = Ok ()

(* Runs [use] with the step that saves [work_disk], or [unopened] with the
   reason there is none. *)
let with_save work_disk ~unopened use =
  match work_disk with
  | None -> use no_disk
  | Some path ->
    (* Opened before the program starts: the kernel tells a descriptor of the
       writes that failed since it was opened. *)
    (match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
     | exception Unix.Unix_error (error, call, argument) ->
       unopened (unix_detail error call argument)
     | disk ->
       let save () =
         match sync_filesystem disk with
         | () -> Ok ()
         | exception Unix.Unix_error (error, call, argument) ->
           Error (unix_detail error call argument)
       in
       Fun.protect ~finally:(fun () -> Unix.close disk) (fun () -> use save))
;;

(* Keep both stream directions nonblocking through terminal delivery. The
   interactive EOF contract is cancellation, not a finite input flush. *)
let pump ~stdin_mode ~conn ~pid ~stdin_w ~outputs ~save ~host_signal_number =
  let input = Input.create stdin_mode in
  let to_child = Pending.create () in
  let to_host = Pending.create () in
  let child_stdin = ref (Some stdin_w) in
  let open_outputs = ref outputs in
  let host_sending = ref true in
  let host_reading = ref true in
  let status = ref None in
  let reaped_at = ref None in
  let exit_queued = ref false in
  let finished = ref false in
  let close fd = try Unix.close fd with Unix.Unix_error _ -> () in
  let close_child_stdin () =
    match !child_stdin with
    | None -> ()
    | Some fd ->
      close fd;
      child_stdin := None;
      Pending.clear to_child
  in
  let host_gone () =
    host_sending := false;
    host_reading := false;
    Pending.clear to_host;
    close_child_stdin ()
  in
  let host_send_closed () =
    host_sending := false;
    match stdin_mode with
    | Interactive | Interactive_blocks -> close_child_stdin ()
    | Finite ->
      if Pending.is_empty to_child then close_child_stdin ()
  in
  let poll_peer () =
    if !host_reading then
      match Shim_stream.peer_state conn with
      | Shim_stream.Disconnected -> host_gone ()
      | Shim_stream.Send_closed ->
        (* Finite input must read its queued socket bytes before closing stdin.
           Interactive input must cancel even when the input queue cannot
           accept a read. *)
        (match stdin_mode with
         | Interactive -> host_send_closed ()
         | Interactive_blocks -> host_gone ()
         | Finite -> ())
      | Shim_stream.Connected -> ()
  in
  let poll_child () =
    match !status with
    | Some _ -> ()
    | None ->
      (match Unix.waitpid [ Unix.WNOHANG ] pid with
       | 0, _ -> ()
       | _, actual ->
         status := Some actual;
         reaped_at := Some (Shim_clock.elapsed_seconds ());
         close_child_stdin ()
       | exception Unix.Unix_error (Unix.EINTR, _, _) -> ())
  in
  let close_outputs () =
    List.iter (fun output -> close output.fd) !open_outputs;
    open_outputs := []
  in
  let incomplete () =
    (* Do not append Exit after dropping any stream bytes. Shutdown makes
       the missing completion observable even before the caller closes fd. *)
    host_gone ();
    close_outputs ();
    (try Unix.shutdown conn Unix.SHUTDOWN_ALL with Unix.Unix_error _ -> ());
    finished := true
  in
  let cleanup () =
    close_child_stdin ();
    close_outputs ();
    match !status with
    | Some _ -> ()
    | None ->
      (* An unexpected relay exception must not leave its exact shim child
         behind. The real shim owns its payload group's lifetime. *)
      (try Unix.kill pid Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
      status := Some (waitpid_retrying pid)
  in
  let buffer = Bytes.create Relay.max_payload_bytes in
  Fun.protect ~finally:cleanup (fun () ->
    Unix.set_nonblock conn;
    Unix.set_nonblock stdin_w;
    List.iter (fun output -> Unix.set_nonblock output.fd) outputs;
    while not !finished do
      poll_peer ();
      poll_child ();
      let now = Shim_clock.elapsed_seconds () in
      (match !status with
       | Some actual when !open_outputs = [] && Pending.is_empty to_host ->
         if !host_reading && not !exit_queued then begin
           let last =
             match save () with
             | Ok () -> Relay.Exit (exit_of_status ~host_signal_number actual)
             | Error reason -> Relay.Unsaved reason
           in
           Pending.push to_host (Relay.encode last);
           exit_queued := true;
           (* The host still has its whole grace to read it. *)
           reaped_at := Some (Shim_clock.elapsed_seconds ())
         end else finished := true
       | Some _ | None -> ());
      (match !reaped_at with
       | Some reaped when not !finished
                           && now -. reaped >= Shim_stream.drain_grace_sec -> incomplete ()
       | Some _ | None -> ());
      if not !finished then begin
        let output_room () = pending_high_water - Pending.length to_host - 5 in
        let room = min (Bytes.length buffer) (pending_high_water - Pending.length to_child) in
        let reads =
          (if !host_sending && Input.can_read input ~room
           then [ conn ] else [])
          @ (if not !host_reading || output_room () > 0
             then List.map (fun output -> output.fd) !open_outputs else [])
        in
        let writes =
          (match !child_stdin with
           | Some fd when not (Pending.is_empty to_child) -> [ fd ]
           | Some _ | None -> [])
          @ if !host_reading && not (Pending.is_empty to_host) then [ conn ] else []
        in
        let wait = match !reaped_at with
          | None -> Shim_stream.lifecycle_poll_sec
          | Some reaped ->
            min Shim_stream.lifecycle_poll_sec
              (max 0.0 (reaped +. Shim_stream.drain_grace_sec -. now))
        in
        let readable, writable, _ =
          try Unix.select reads writes [] wait with
          | Unix.Unix_error (Unix.EINTR, _, _) -> [], [], []
        in
        (* A half-close may arrive while select waits on a full input queue.
           Observe it before forwarding any further queued interactive input. *)
        poll_peer ();
        if !host_sending && List.memq conn readable then begin
          match Input.read input conn buffer ~room with
          | Input.End_input -> host_send_closed ()
          | Input.Disconnected -> host_gone ()
          | Input.Need_more -> ()
          | Input.Received read ->
            if Option.is_some !child_stdin then
              Pending.push to_child (Bytes.sub_string buffer 0 read)
          | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
          | exception Unix.Unix_error ((Unix.ECONNRESET | Unix.EPIPE), _, _) -> host_gone ()
        end;
        (match !child_stdin with
         | Some fd when List.memq fd writable ->
           (match Pending.write_some to_child fd with
            | () ->
              if not !host_sending && Pending.is_empty to_child then close_child_stdin ()
            | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
            | exception Unix.Unix_error (Unix.EPIPE, _, _) -> close_child_stdin ())
         | Some _ | None -> ());
        List.iter
          (fun output ->
            let room = if !host_reading then min (Bytes.length buffer) (output_room ())
              else Bytes.length buffer in
            if room > 0 && List.memq output.fd readable then
              match Unix.read output.fd buffer 0 room with
              | 0 ->
                close output.fd;
                open_outputs := List.filter (fun other -> other.fd != output.fd) !open_outputs
              | read ->
                if !host_reading then
                  Pending.push to_host
                    (Relay.encode (output.chunk (Bytes.sub_string buffer 0 read)))
              | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ())
          !open_outputs;
        if !host_reading && List.memq conn writable then
          match Pending.write_some to_host conn with
          | () -> ()
          | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
          | exception Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) -> host_gone ()
      end
    done)
;;

let read_kind conn =
  let byte = Bytes.create 1 in
  let rec read () =
    match Unix.read conn byte 0 1 with
    | 0 -> None
    | _ -> Relay.request_kind_of_byte (Bytes.get byte 0)
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> read ()
    | exception Unix.Unix_error ((Unix.ECONNRESET | Unix.EPIPE), _, _) -> None
  in
  read ()
;;

let report message = prerr_endline ("masc-exec-shim agent: " ^ message)

let run_child ~stdin_mode ~conn ~program ~argv ~env ~save ~host_signal_number =
  let stdin_r, stdin_w = Unix.pipe ~cloexec:true () in
  let stdout_r, stdout_w = Unix.pipe ~cloexec:true () in
  let stderr_r, stderr_w = Unix.pipe ~cloexec:true () in
  let spawned =
    match Unix.create_process_env program argv env stdin_r stdout_w stderr_w with
    | pid -> Ok pid
    | exception Unix.Unix_error (error, call, argument) ->
      Error (unix_detail error call argument)
  in
  List.iter Unix.close [ stdin_r; stdout_w; stderr_w ];
  match spawned with
  | Error detail ->
    (* No exit chunk: the host reads a connection that ends without one as a
       transport failure, which is what a shim that never ran is. *)
    report (Printf.sprintf "run %s: %s" program detail);
    List.iter Unix.close [ stdin_w; stdout_r; stderr_r ]
  | Ok pid ->
    pump ~stdin_mode ~conn ~pid ~stdin_w
      ~outputs:
        [ { fd = stdout_r; chunk = (fun bytes -> Relay.Stdout bytes) }
        ; { fd = stderr_r; chunk = (fun bytes -> Relay.Stderr bytes) }
        ]
      ~save ~host_signal_number
;;

let relay ~conn ~program ~env ~work_disk ~host_signal_number =
  match write_all conn (Relay.encode (Relay.Hello (hello ()))) 0 with
  | exception Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) -> ()
  | () ->
    let answer chunk =
      match write_all conn (Relay.encode chunk) 0 with
      | () -> ()
      | exception Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) -> ()
    in
    let unopened reason = answer (Relay.Unsaved reason) in
    let run stdin_mode =
      with_save work_disk ~unopened (fun save ->
        run_child ~stdin_mode ~conn ~program ~argv:[| program |] ~env ~save ~host_signal_number)
    in
    (match read_kind conn with
     | None -> ()
     | Some Relay.Save ->
       with_save work_disk ~unopened (fun save ->
         match save () with
         | Ok () -> answer (Relay.Exit (Relay.Exited 0))
         | Error reason -> answer (Relay.Unsaved reason))
     | Some Relay.Run -> run Finite
     | Some Relay.Interactive_run -> run Interactive
     | Some Relay.Vsock_interactive_run -> run Interactive_blocks
     | Some Relay.Probe ->
       run_child ~stdin_mode:Finite ~conn ~program ~argv:[| program; "--probe" |]
         ~env ~save:no_disk ~host_signal_number)
;;

(* As the VM's first process the agent inherits every orphan, and it reaps at
   least this often. SIGCHLD stays at its default: ignoring it would have the
   kernel reap a relay's shim child before the relay reads its status, because
   a forked relay inherits the ignored SIGCHLD. *)
let reap_interval_sec = 1.0

let rec reap_children workers =
  match Unix.waitpid [ Unix.WNOHANG ] (-1) with
  | 0, _ -> workers
  | pid, _ -> reap_children (List.filter (fun child -> child <> pid) workers)
  | exception Unix.Unix_error (Unix.ECHILD, _, _) -> []
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap_children workers
;;

let fork_relay ~listeners ~conn handle =
  match Unix.fork () with
  | 0 ->
    (match List.iter Unix.close listeners; handle conn with
     | () -> Unix._exit 0
     | exception Unix.Unix_error (error, call, _) ->
       report ("relay: " ^ unix_detail error call "");
       Unix._exit 1
     | exception exn ->
       (* A forked relay must never return into the accept loop it was
          forked from. *)
       report ("relay: " ^ Printexc.to_string exn);
       Unix._exit 1)
  | pid -> Unix.close conn; Some pid
  | exception Unix.Unix_error (error, call, argument) ->
    report (unix_detail error call argument);
    Unix.close conn;
    None
;;

let accept_stream listener = Some (fst (Unix.accept ~cloexec:true listener))

let accept_one ~listeners listener accept handle =
  match accept listener with
  | Some conn -> fork_relay ~listeners ~conn handle
  | None -> None
  | exception Unix.Unix_error
      ((Unix.EINTR | Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.ECONNABORTED | Unix.ECONNRESET), _, _) ->
    None
  | exception Unix.Unix_error (error, call, argument) ->
    (* A broken listener is a failed guest. A new boot can bind it again. *)
    report (unix_detail error call argument);
    exit 1
;;

let serve_with accept ~listener ~policy ~program ~work_disk ~host_signal_number =
  let env = Unix.environment () in
  let command conn = relay ~conn ~program ~env ~work_disk ~host_signal_number in
  let listeners = listener :: List.map fst (Option.to_list policy) in
  let rec loop workers =
    let workers = reap_children workers in
    (* Bound TCP workers to one listen backlog. When full, leave new
       clients in the kernel queue. Always admit commands first, including
       probes, and close both listener descriptors in every worker. *)
    let watching = if List.length workers < listen_backlog then listeners else [listener] in
    let ready =
      match Unix.select watching [] [] reap_interval_sec with
      | ready, _, _ -> ready
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> []
    in
    if List.memq listener ready then ignore (accept_one ~listeners listener accept command);
    match policy with
    | Some (tcp, route) when List.memq tcp ready ->
      (match accept_one ~listeners tcp accept_stream (Policy.forward route) with
       | Some pid -> loop (pid :: workers)
       | None -> loop workers)
    | Some _ | None -> loop workers
  in
  loop []
;;

let serve ~listener ~program ~host_signal_number =
  serve_with accept_stream ~listener ~policy:None ~program ~work_disk:None ~host_signal_number
;;

let fail message =
  report message;
  exit 1
;;

(* scripts/firecracker/masc-init mounts it here. *)
let firecracker_work_disk = "/masc-work"

let run_agent address ~host_signal_number ~argv0 ~owner =
  (* Every EPIPE branch above depends on this: with SIGPIPE at its default, a
     host that goes away would kill the relay writing to it. Forked relays
     inherit the disposition. *)
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  mark_inherited_descriptors_close_on_exec ();
  match parse_owner owner with
  | Error message -> fail message
  | Ok owner ->
    if Filename.is_relative argv0
    then
      fail
        (Printf.sprintf
           "started as %S; start it by its absolute path, which is the shim each \
            relay runs"
           argv0)
    else (
      match start_agent address ~owner with
      | Error error -> fail (start_error_to_string error)
      | Ok (listener, policy) ->
        let accept, work_disk =
          match address with
          | Published _ -> accept_stream, None
          | Vsock -> accept_vsock, Some firecracker_work_disk
        in
        serve_with accept ~listener ~policy ~program:argv0 ~work_disk ~host_signal_number)
;;

let main ~host_signal_number ~argv0 ~socket ~owner =
  run_agent (Published socket) ~host_signal_number ~argv0 ~owner
;;

let main_vsock ~host_signal_number ~argv0 ~owner =
  run_agent Vsock ~host_signal_number ~argv0 ~owner
;;
