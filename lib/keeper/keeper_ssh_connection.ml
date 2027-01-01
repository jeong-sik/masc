module Plan = Keeper_ssh_connection_plan

let ( let* ) = Result.bind

type machine =
  { ssh : control:string list -> string list
  ; open_command : string
  ; identity_file : string
  ; known_hosts_file : string
  }

type limits =
  { opens_within_sec : float
  ; serves_for_sec : float
  ; answers_within_sec : float
  }

let limits ~opens_within_sec ~answers_within_sec =
  { opens_within_sec; serves_for_sec = 1800.; answers_within_sec }
;;

type cause =
  | Host_failure of string
  | No_answer
  | Not_a_shim of string
  | Ssh_exited of Unix.process_status
  | Let_go of Plan.let_go
  | Cut_off

type ended =
  { cause : cause
  ; said : string
  }

type change =
  | Opened of Exec_ssh_protocol.probe
  | Not_opened of ended
  | Ended of
      { ended : ended
      ; open_sec : float
      ; commands : int
      }

let let_go_to_string = function
  | Plan.Files_changed -> "the key file or the host key file changed"
  | Plan.Files_unreadable -> "the key file or the host key file could not be read"
  | Plan.Served_long_enough -> "it had taken commands for as long as a connection does"
  | Plan.Silent -> "it was up, and one command's end of it said nothing"
  | Plan.Session_refused -> "it was up, and the machine ran no more commands on it"
;;

let cause_to_string = function
  | Host_failure detail -> "this host failed: " ^ detail
  | No_answer -> "the machine's shim did not answer in time"
  | Not_a_shim line -> Printf.sprintf "the machine answered %S, which is not a shim's answer" line
  | Ssh_exited status -> "ssh " ^ Process_exit_text.of_status status
  | Let_go why -> let_go_to_string why
  | Cut_off -> "this host ended it"
;;

let ended_to_string { cause; said } =
  match String.trim said with
  | "" -> cause_to_string cause
  | said -> Printf.sprintf "%s: %s" (cause_to_string cause) said
;;

type opened =
  { socket : string
  ; since : Monotonic_deadline.stopwatch
  ; answer : Exec_ssh_protocol.probe
  }

type connection =
  { opening : (opened, ended) result Eio.Promise.t
  ; set_opening : (opened, ended) result Eio.Promise.u
  ; finish : cause Eio.Promise.t  (* it has to end, for this cause *)
  ; set_finish : cause Eio.Promise.u
  ; over : ended Eio.Promise.t
  ; set_over : ended Eio.Promise.u
  ; phase : Eio_process_capture.phase ref  (* of its [ssh -M] *)
  ; mutable commands : int  (* that run on it *)
  }

let fresh () =
  let opening, set_opening = Eio.Promise.create () in
  let finish, set_finish = Eio.Promise.create () in
  let over, set_over = Eio.Promise.create () in
  { opening
  ; set_opening
  ; finish
  ; set_finish
  ; over
  ; set_over
  ; phase = ref Eio_process_capture.Spawning
  ; commands = 0
  }
;;

type t =
  { domain : Domain.id
  ; sw : Eio.Switch.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; cwd : Eio.Fs.dir_ty Eio.Path.t
  ; env : string array
  ; on_change : change -> unit
  ; limits : limits
  ; machine : machine
  ; mutable plan : connection Plan.t
    (* Read and replaced with nothing in between that lets another fiber run,
       and only on [domain]. *)
  ; mutable live : connection list
    (* Started and not over. The plan forgets one when it is told to finish. *)
  }

let create ~sw ~clock ~cwd ~env ~on_change ~limits machine =
  { domain = Domain.self ()
  ; sw
  ; clock
  ; cwd
  ; env
  ; on_change
  ; limits
  ; machine
  ; plan = Plan.none
  ; live = []
  }
;;

let check_domain t =
  if Domain.self () <> t.domain
  then invalid_arg "Keeper_ssh_connection: used on another domain than its own"
;;

(* The fibers here belong to the server's switch: an exception that gets out of
   one stops the server. *)
let logged what callback =
  try Eio.Cancel.protect callback with
  | exn -> Log.Keeper.warn "[ssh connection] %s: %s" what (Printexc.to_string exn)
;;

let tell_to_finish connection cause =
  (* The first cause stands. *)
  ignore (Eio.Promise.try_resolve connection.set_finish cause : bool)
;;

let adopt t (after : connection Plan.after) =
  t.plan <- after.plan;
  List.iter (fun (connection, why) -> tell_to_finish connection (Let_go why)) after.finish
;;

(* ── The ssh command lines ─────────────────────────────────────────────── *)

let opening_control socket =
  [ "-o"; "ControlMaster=yes"; "-o"; "ControlPath=" ^ socket; "-o"; "ControlPersist=no" ]
;;

(* ssh dials the machine itself when the socket is gone, when nobody listens
   on it and when the machine refuses the session. A proxy that fails leaves
   it no way to. *)
let command_control socket =
  [ "-o"
  ; "ControlMaster=no"
  ; "-o"
  ; "ControlPath=" ^ socket
  ; "-o"
  ; "ProxyCommand=/usr/bin/false"
  ]
;;

(* macOS takes 86 bytes of socket path from ssh, and its own temporary folder
   is 49 already. *)
let socket_parent = "/tmp"

(* A new folder for every connection. The socket an [ssh -M] left behind keeps
   the next one of that name from serving anybody, although it logs in and the
   shim answers. *)
let new_socket_folder () =
  Systhread_host.run ~label:"ssh-socket-folder" (fun () ->
    Filename.temp_dir ~temp_dir:socket_parent ~perms:0o700 "masc-ssh-" "")
;;

let remove_socket_folder folder =
  logged ("removing socket folder " ^ folder) (fun () ->
    Systhread_host.run ~label:"ssh-socket-folder" (fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat folder name)) (Sys.readdir folder);
      Sys.rmdir folder))
;;

let spawned t ~sw ~phase ~on_stderr_chunk argv talk =
  Eio_process_capture.with_stdio ~phase_ref:phase ~sw Posix_spawn_process_mgr.mgr ~cwd:t.cwd
    ~env:t.env ~clock:t.clock ~on_stderr_chunk ~on_stdout_tail:ignore argv talk
;;

(* Asks the kernel, so it is true before the last output has been read here. *)
let exited phase =
  match !phase with
  | Eio_process_capture.Running { all_exited; _ } -> all_exited ()
  | Eio_process_capture.Spawning | Eio_process_capture.Launching _ -> false
;;

(* Returns when the time is up. A server that was held up past it sees the
   timer before it sees that the ssh has ended, so an ssh that is gone by then
   gets the usual moment for its last output to be read. *)
let sleep_out t phase seconds =
  Eio.Time.sleep t.clock seconds;
  if exited phase then Eio.Time.sleep t.clock Eio_process_capture.child_exit_grace_seconds
;;

(* [None] when the time was up first. *)
let within t phase seconds work =
  Watched_work.run
    ~watcher:(fun () ->
      sleep_out t phase seconds;
      None)
    (fun () -> Some (work ()))
;;

(* As much as a pipe holds. *)
let read_bytes = 65536

let read_to_end input use =
  let buffer = Cstruct.create read_bytes in
  let rec next () =
    match Eio.Flow.single_read input buffer with
    | count ->
      use (Cstruct.to_string ~len:count buffer);
      next ()
    | exception End_of_file -> ()
  in
  next ()
;;

(* ── One connection ────────────────────────────────────────────────────── *)

(* How much an [ssh -M] may say, and how long the shim's answer may be. *)
let said_bytes = 4096
let answer_bytes = 65536

let first_line input =
  let reader = Eio.Buf_read.of_flow ~max_size:answer_bytes input in
  match Eio.Buf_read.line reader with
  | line -> Some line
  | exception End_of_file -> None
  | exception Eio.Buf_read.Buffer_limit_exceeded ->
    Some (Cstruct.to_string (Eio.Buf_read.peek reader))
;;

let settle t connection cause ~said =
  t.plan <- Plan.ended t.plan connection;
  t.live <- List.filter (fun other -> other != connection) t.live;
  let ended = { cause; said } in
  let change =
    match Eio.Promise.peek connection.opening with
    | Some (Ok { since; socket = _; answer = _ }) ->
      Ended
        { ended
        ; open_sec = Monotonic_deadline.elapsed_seconds since
        ; commands = connection.commands
        }
    | Some (Error _) -> Not_opened ended
    | None ->
      Eio.Promise.resolve_error connection.set_opening ended;
      Not_opened ended
  in
  Eio.Promise.resolve connection.set_over ended;
  logged "the report of an ended connection" (fun () -> t.on_change change)
;;

(* From the shim's answer on. Returns only when the connection has to end. *)
let serve t connection ~socket ~answer =
  match
    within t connection.phase t.limits.opens_within_sec (fun () -> Eio.Promise.await answer)
  with
  | None -> No_answer
  | Some line ->
    (match Exec_ssh_protocol.parse_probe line with
     | Error _ -> Not_a_shim (Exec_policy.truncate_for_log line)
     | Ok probe ->
       t.plan <- Plan.opened t.plan connection;
       Eio.Promise.resolve_ok connection.set_opening
         { socket; since = Monotonic_deadline.start (); answer = probe };
       logged "the report of an opened connection" (fun () -> t.on_change (Opened probe));
       Eio.Time.sleep t.clock t.limits.serves_for_sec;
       adopt t (Plan.release t.plan connection Plan.Served_long_enough);
       Eio.Fiber.await_cancel ())
;;

let write_request output request =
  try Eio.Flow.write output [ Cstruct.of_string request ] with
  | exn when Eio_process_capture.is_downstream_pipe_closed exn -> ()
;;

(* The pool master's stdin goes to the forced command, never to the
   guest. Announce a pending run while SSH opens. A worker that hears
   this after its probe has already returned simply echoes it. *)
let bridge_probe ~sw output release =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    if not (Eio.Promise.is_resolved release) then (
      write_request output "+";
      Eio.Promise.await release;
      write_request output "-");
    `Stop_daemon)
;;

(* One [ssh -M], from its start until it is gone. *)
let hold_open t connection ~handoff =
  let said = Exec_buffer.create ~head_cap:said_bytes ~tail_cap:said_bytes in
  let until_over socket =
    Eio.Switch.run (fun sw ->
      let answer, set_answer = Eio.Promise.create () in
      Watched_work.run
        ~watcher:(fun () ->
          Eio.Fiber.first
            (fun () -> Eio.Promise.await connection.finish)
            (fun () -> serve t connection ~socket ~answer))
        (fun () ->
          let (), status =
            spawned t ~sw ~phase:connection.phase
              ~on_stderr_chunk:(Exec_buffer.add_string said)
              (t.machine.ssh ~control:(opening_control socket) @ [ t.machine.open_command ])
              (fun ~input ~output ->
                Option.iter (bridge_probe ~sw output) handoff;
                Option.iter (Eio.Promise.resolve set_answer) (first_line input);
                read_to_end input ignore)
          in
          Ssh_exited status))
  in
  let host_failure exn =
    match Eio.Switch.get_error t.sw with
    | Some _ -> Cut_off
    | None -> Host_failure (Printexc.to_string exn)
  in
  match new_socket_folder () with
  | exception exn -> settle t connection (host_failure exn) ~said:""
  | folder ->
    let cause =
      try until_over (Filename.concat folder "s") with
      | exn -> host_failure exn
    in
    settle t connection cause ~said:(Exec_buffer.render said);
    remove_socket_folder folder
;;

let start t connection ~handoff =
  match Eio.Switch.get_error t.sw with
  | Some _ -> settle t connection Cut_off ~said:""
  | None ->
    t.live <- connection :: t.live;
    Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
      hold_open t connection ~handoff;
      `Stop_daemon)
;;

(* ── Borrowing ─────────────────────────────────────────────────────────── *)

type lease =
  { owner : t
  ; held : connection option ref
  ; socket : string
  ; first_answer : Exec_ssh_protocol.probe option
  ; release_probe : unit -> unit
  }

let first_answer lease = lease.first_answer

type no_lease =
  | Files_unreadable of string
  | No_connection of ended

let no_lease_to_string = function
  | Files_unreadable detail -> "the key file or the host key file could not be read: " ^ detail
  | No_connection ended -> "no connection: " ^ ended_to_string ended
;;

let read_files t =
  match
    let identity = Fs_compat.load_file t.machine.identity_file in
    Plan.files ~identity ~known_hosts:(Fs_compat.load_file t.machine.known_hosts_file)
  with
  | files -> Ok files
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    adopt t (Plan.files_unreadable t.plan);
    Error (Files_unreadable (Printexc.to_string exn))
;;

type pool_open = Command | Preflight of unit Eio.Promise.t

let borrow ?pool_open ~sw t =
  check_domain t;
  let held = ref None in
  let probe = ref None in
  let release_probe () =
    let pending = !probe in
    probe := None;
    Option.iter (fun signal -> Eio.Promise.resolve signal ()) pending
  in
  Eio.Switch.on_release sw (fun () ->
    release_probe ();
    let borrowed = !held in
    held := None;
    Option.iter (fun connection -> adopt t (Plan.leave t.plan connection)) borrowed);
  let await_opened connection =
    held := Some connection;
    Result.map_error (fun ended -> No_connection ended) (Eio.Promise.await connection.opening)
  in
  let rec follow ~waited (after, use) =
    adopt t after;
    match use with
    | Plan.Cut_off ->
      held := None;
      Error (No_connection { cause = Cut_off; said = "" })
    | Plan.Use connection ->
      let* { socket; answer; since = _ } = await_opened connection in
      Ok { owner = t; held; socket; first_answer = (if waited then Some answer else None); release_probe }
    | Plan.Start connection ->
      held := Some connection;
      release_probe ();
      let handoff =
        match pool_open with
        | None -> None
        | Some (Preflight until) -> Some until
        | Some Command ->
          let finished, signal = Eio.Promise.create () in
          probe := Some signal;
          Some finished
      in
      start t connection ~handoff;
      ask_again_once_open connection
    | Plan.Wait connection -> ask_again_once_open connection
  and ask_again_once_open connection =
    let* (_ : opened) = await_opened connection in
    let* files = read_files t in
    match Plan.want_after_opening t.plan connection files ~fresh with
    | Some next -> follow ~waited:true next
    | None -> Error (No_connection (Eio.Promise.await connection.over))
  in
  let* files = read_files t in
  follow ~waited:false (Plan.want t.plan files ~fresh)
;;

(* ── One command ───────────────────────────────────────────────────────── *)

type unready =
  | Ready_line_late
  | Other_first_line of string
  | Ended_before_ready of Unix.process_status option
  | Failed_before_ready of string
  | Ended_before_input of Unix.process_status option
  | Withdrawn of string

type request =
  { text : string
  ; timeout_sec : float
  }

type outcome =
  | Not_ready of
      { cause : unready
      ; stderr : string
      ; connection : ended option
      }
  | Exited of
      { status : Unix.process_status
      ; stdout : string
      ; stderr : string
      ; connection : ended option
      }
  | Timed_out of
      { stdout : string
      ; stderr : string
      }
  | Broken of
      { reason : string
      ; stdout : string
      ; stderr : string
      }

(* What the fiber of an [ssh -S] hands to the fiber that called {!run}. *)
type step =
  | Ready of string option Eio.Promise.u  (* [None] closes stdin without sending a request. *)
  | Over of (stdout:string -> stderr:string -> outcome)

type event =
  | Stdout of string
  | Stderr of string
  | Step of step

(* ssh's own exit code when it could not run the command. *)
let ssh_failed_exit_code = 255

let failed_in_ssh = function
  | Unix.WEXITED code -> code = ssh_failed_exit_code
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false
;;

let refused = function
  | Not_ready { cause = Ended_before_ready (Some status); connection; stderr = _ } ->
    failed_in_ssh status && Option.is_none connection
  | Not_ready
      { cause =
          ( Ended_before_ready None
          | Ready_line_late
          | Other_first_line _
          | Failed_before_ready _
          | Ended_before_input _
          | Withdrawn _ )
      ; connection = _
      ; stderr = _
      }
  | Exited _ | Timed_out _ | Broken _ -> false
;;

(* The end of [ssh -M] ends each [ssh -S], so both arrive together and in
   either order. *)
let end_notice_sec = 1.

let connection_end t connection =
  within t connection.phase end_notice_sec (fun () -> Eio.Promise.await connection.over)
;;

(* A failed session and a dying master can report in either order.
   Retire a live master on silence or a refusal before the first answer.
   Let commands already on it drain. *)
let after_session t connection = function
  | `Silent ->
    adopt t (Plan.release t.plan connection Plan.Silent);
    None
  | `Exited (status, answered) when failed_in_ssh status ->
    let over = connection_end t connection in
    if not answered && Option.is_none over
    then adopt t (Plan.release t.plan connection Plan.Session_refused);
    over
  | `Exited _ -> None
;;

(* A fresh probe on a warm master needs its own channel. It speaks the same
   opening protocol as the master, but EOF on this channel releases just
   the probe. Its borrower can finish before the dispatch takes over. *)
let probe_for_dispatch lease ~until ~on_ended =
  let t = lease.owner in
  check_domain t;
  let ended () = logged "the end of a pool probe" on_ended in
  match Eio.Switch.get_error t.sw, !(lease.held) with
  | Some _, _ | None, None ->
    ended ();
    Error (No_connection { cause = Cut_off; said = "" })
  | None, Some connection ->
    let answer, publish = Eio.Promise.create () in
    let phase = ref Eio_process_capture.Spawning in
    let said = Exec_buffer.create ~head_cap:said_bytes ~tail_cap:said_bytes in
    let fail cause =
      let ended = { cause; said = Exec_buffer.render said } in
      ignore (Eio.Promise.try_resolve publish (Error (No_connection ended)) : bool)
    in
    let probe ~input ~output =
      write_request output "+";
      match first_line input with
      | None -> ()
      | Some line ->
        match Exec_ssh_protocol.parse_probe line with
        | Error _ -> fail (Not_a_shim (Exec_policy.truncate_for_log line))
        | Ok probe ->
          Eio.Promise.resolve_ok publish probe;
          Eio.Promise.await until
    in
    let bound () =
      (* A client abandoning a queued probe should not wake a guest.
         After a reply, bound the handoff itself without blaming the
         master if the tool stalls. *)
      let limit = t.limits.answers_within_sec in
      let first () =
        Eio.Fiber.first
          (fun () -> ignore (Eio.Promise.await answer); `Answered)
          (fun () -> Eio.Promise.await until; `Left)
      in
      match within t phase limit first with
      | None -> No_answer
      | Some `Left when not (Eio.Promise.is_resolved answer) -> Cut_off
      | Some (`Left | `Answered) ->
        sleep_out t phase limit;
        Cut_off
    in
    let run () =
      Eio.Switch.run @@ fun sw ->
      let (), status =
        spawned t ~sw ~phase ~on_stderr_chunk:(Exec_buffer.add_string said)
          (t.machine.ssh ~control:(command_control lease.socket) @ [ t.machine.open_command ])
          probe
      in
      Ssh_exited status
    in
    t.plan <- Plan.join t.plan connection;
    Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
      let cause =
        try
          let cause = Watched_work.run ~watcher:bound run in
          let record ending = ignore (after_session t connection ending : ended option) in
          (match cause with
           | No_answer -> record `Silent
           | Ssh_exited status -> record (`Exited (status, Eio.Promise.is_resolved answer))
           | Cut_off | Host_failure _ | Not_a_shim _ | Let_go _ -> ());
          cause
        with
        | exn -> Host_failure (Printexc.to_string exn)
      in
      adopt t (Plan.leave t.plan connection);
      ended ();
      fail cause;
      `Stop_daemon);
    Eio.Promise.await answer
;;

let output_buffer () =
  Exec_buffer.create ~head_cap:Common.max_process_capture_head_bytes
    ~tail_cap:Common.max_process_capture_tail_bytes
;;

(* One [ssh -S], from its start until it is gone, in a fiber of the server.
   [gone] is resolved when nobody listens to [tell] any more. The result is for
   a caller that still does. *)
let converse t ~connection ~socket ~phase ~command ~ready_line ~gone ~tell =
  let written = ref false in
  let not_sent ?connection cause ~stdout:_ ~stderr = Not_ready { cause; stderr; connection } in
  let lost reason =
    if !written
    then fun ~stdout ~stderr -> Broken { reason; stdout; stderr }
    else not_sent (Failed_before_ready reason)
  in
  let answered, set_answered = Eio.Promise.create () in
  let closing, set_closing = Eio.Promise.create () in
  (* Returns when the machine has owed its first line, or an end after its
     input closed, for too long. A caller that leaves does not put off the
     first of the two. *)
  let silence () =
    let limit = t.limits.answers_within_sec in
    match within t phase limit (fun () -> Eio.Promise.await answered) with
    | None -> ()
    | Some () ->
      Eio.Promise.await closing;
      sleep_out t phase limit;
      (* An ssh that has ended owes nothing. What it wrote waits for a caller
         that is slow to take it. *)
      if exited phase
      then (
        Eio.Promise.await gone;
        sleep_out t phase limit)
  in
  (* From the ready line until the output has ended or the caller is gone. *)
  let exchange ~input ~output =
    let go, set_go = Eio.Promise.create () in
    tell (Step (Ready set_go));
    match
      Eio.Fiber.first
        (fun () -> Eio.Promise.await go)
        (fun () ->
          Eio.Promise.await gone;
          None)
    with
    | Some request when not (Eio.Promise.is_resolved gone) ->
      written := true;
      Watched_work.run
        ~watcher:(fun () ->
          Eio.Fiber.first
            (fun () -> Eio.Promise.await gone)
            (fun () ->
              write_request output request;
              Eio.Fiber.await_cancel ()))
        (fun () -> read_to_end input (fun chunk -> tell (Stdout chunk)))
    | Some _ | None -> ()
  in
  let talk ~input ~output =
    let first =
      Watched_work.run
        ~watcher:(fun () ->
          Eio.Promise.await gone;
          None)
        (fun () ->
          let line = Eio_process_capture.read_first_line input ~expected:ready_line in
          Eio.Promise.resolve set_answered ();
          Some line)
    in
    (match first with
     | Some Eio_process_capture.Expected_line -> exchange ~input ~output
     | Some (Eio_process_capture.Other_line line) ->
       tell (Step (Over (not_sent (Other_first_line line))))
     | Some Eio_process_capture.No_line | None -> ());
    (* The input closes when this returns, and that is what tells the shim to
       stop its command. *)
    Eio.Promise.resolve set_closing ();
    first
  in
  let session () =
    Eio.Switch.run (fun sw ->
      Watched_work.run
        ~watcher:(fun () ->
          silence ();
          None)
        (fun () ->
          Some
            (spawned t ~sw ~phase
               ~on_stderr_chunk:(fun chunk -> tell (Stderr chunk))
               (t.machine.ssh ~control:(command_control socket) @ [ command ])
               talk)))
  in
  try
    match session () with
    | None ->
      ignore (after_session t connection `Silent : ended option);
      if !written
      then lost "the output ended and the ssh of the command did not"
      else not_sent Ready_line_late
    | Some (first, status) ->
      let answered =
        match first with
        | Some Eio_process_capture.No_line | None -> false
        | Some (Eio_process_capture.Expected_line | Eio_process_capture.Other_line _) -> true
      in
      let connection_over = after_session t connection (`Exited (status, answered)) in
      (match first with
       | Some Eio_process_capture.Expected_line when not !written ->
         not_sent ?connection:connection_over (Ended_before_input (Some status))
       | Some Eio_process_capture.Expected_line ->
         fun ~stdout ~stderr ->
           Exited { status; stdout; stderr; connection = connection_over }
       | Some (Eio_process_capture.Other_line line) ->
         not_sent (Other_first_line line)
       | Some Eio_process_capture.No_line | None ->
         not_sent ?connection:connection_over (Ended_before_ready (Some status)))
  with
  | exn -> lost (Printexc.to_string exn)
;;

let run ?admit lease ~command ~ready_line ~ready_within_sec ~request ~on_request_write
    ~on_stdout_chunk ~on_stderr_chunk ~on_ended =
  let t = lease.owner in
  check_domain t;
  let ended () = logged "the report of an ended command" on_ended in
  let not_started reason =
    ended ();
    Not_ready { cause = Failed_before_ready reason; stderr = ""; connection = None }
  in
  match Eio.Switch.get_error t.sw, !(lease.held) with
  | Some _, (None | Some _) -> not_started "the server is stopping"
  | None, None -> not_started "the lease has ended"
  | None, Some connection ->
    let phase = ref Eio_process_capture.Spawning in
    let events = Eio.Stream.create 0 in
    let gone, set_gone = Eio.Promise.create () in
    (* Returns when the caller has taken it, so that a command does not print
       faster than its caller listens. *)
    let tell event =
      if not (Eio.Promise.is_resolved gone)
      then
        Eio.Fiber.first
          (fun () -> Eio.Stream.add events event)
          (fun () -> Eio.Promise.await gone)
    in
    (* The command is a user of its own: it can outlast the lease. *)
    t.plan <- Plan.join t.plan connection;
    connection.commands <- connection.commands + 1;
    Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
      let ending =
        converse t ~connection ~socket:lease.socket ~phase ~command ~ready_line ~gone ~tell
      in
      connection.commands <- connection.commands - 1;
      adopt t (Plan.leave t.plan connection);
      ended ();
      (* A caller that a stopping server does not cancel hears of it too. *)
      Eio.Cancel.protect (fun () -> tell (Step (Over ending)));
      `Stop_daemon);
    let stdout = output_buffer () in
    let stderr = output_buffer () in
    let keep buffer on_chunk chunk =
      Exec_buffer.add_string buffer chunk;
      Eio_process_capture.invoke_output_chunk_callback on_chunk chunk
    in
    let rec next_step () =
      match Eio.Stream.take events with
      | Stdout chunk ->
        keep stdout on_stdout_chunk chunk;
        next_step ()
      | Stderr chunk ->
        keep stderr on_stderr_chunk chunk;
        next_step ()
      | Step step -> step
    in
    let not_sent cause =
      Not_ready { cause; stderr = Exec_buffer.render stderr; connection = None }
    in
    let finish outcome =
      outcome ~stdout:(Exec_buffer.render stdout) ~stderr:(Exec_buffer.render stderr)
    in
    let prepare () =
      match admit with
      | None -> Some (request ())
      | Some wait ->
        Option.map (fun slot -> Result.bind slot request)
          (Eio_process_capture.before_exit !phase wait)
    in
    let hear_exit go =
      (* Keep listening for the child's stderr and status. [gone] would
         discard both. A connection may be ending along with this session. *)
      Eio.Promise.resolve go None;
      match within t phase end_notice_sec next_step with
      | Some (Over outcome) -> finish outcome
      | None | Some (Ready _) -> not_sent (Ended_before_input None)
    in
    let rec follow ~within_sec ~late =
      match within t phase within_sec next_step with
      | None -> late ()
      | Some (Over outcome) -> finish outcome
      | Some (Ready go) ->
        lease.release_probe ();
        (match prepare () with
         | None -> hear_exit go
         | Some (Error reason) -> not_sent (Withdrawn reason)
         | Some (Ok { text; timeout_sec }) ->
           on_request_write ();
           Eio.Promise.resolve go (Some text);
           follow ~within_sec:timeout_sec ~late:(fun () ->
             Timed_out { stdout = Exec_buffer.render stdout; stderr = Exec_buffer.render stderr }))
    in
    Fun.protect
      ~finally:(fun () -> Eio.Promise.resolve set_gone ())
      (fun () ->
        follow ~within_sec:ready_within_sec ~late:(fun () ->
          Not_ready
            { cause = Ready_line_late
            ; stderr = Exec_buffer.render stderr
            ; connection = None
            }))
;;

let cut t =
  check_domain t;
  t.plan <- Plan.cut;
  let live = t.live in
  List.iter (fun connection -> tell_to_finish connection Cut_off) live;
  List.iter (fun connection -> ignore (Eio.Promise.await connection.over : ended)) live
;;
