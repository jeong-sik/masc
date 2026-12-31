module B = Browser_lane
module Peer = Browser_ego_peer
module Live = Browser_live_peer
open Result.Syntax

let arguments (served : Browser_configuration.served_ego) =
  ["--live-ego-command";served.executable;
   "--live-ego-space";Yojson.Safe.to_string (Browser_configuration.admission_to_json served.admission)]

(* A stopped run gets TERM, then KILL after this long, with its process
   group. The foreground manager waits this long even when the run ends at
   once, so stopping a run costs it. *)
let stop_grace_s = 2.
(* ego-browser --version answers without starting the browser. *)
let version_timeout_s = 10.
let read_chunk_bytes = 65_536

let run_command ~env ~timeout_s ~stdin ~command arguments =
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run (fun sw ->
    let manager = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:stop_grace_s in
    let input_read, input_write = Eio_unix.pipe sw in
    let output_read, output_write = Eio_unix.pipe sw in
    match Eio.Process.spawn ~sw manager ~stdin:input_read ~stdout:output_write ~stderr:output_write
            (command :: arguments) with
    | exception (Eio.Io _ as exn) -> Error (Peer.Unstarted (Printexc.to_string exn))
    | exception Unix.Unix_error (code, _, _) -> Error (Peer.Unstarted (Unix.error_message code))
    | process ->
      Eio.Flow.close input_read; Eio.Flow.close output_write;
      let output = Buffer.create read_chunk_bytes and chunk = Cstruct.create read_chunk_bytes in
      let rec drain () = match Eio.Flow.single_read output_read chunk with
        | read when Buffer.length output + read > Peer.output_limit_bytes -> `Exceeded
        | read -> Buffer.add_string output (Cstruct.to_string ~len:read chunk); drain ()
        | exception End_of_file -> `Drained in
      (* A run that exits before it read its whole script is answered by
         its exit status. Once the script is written the output decides, so
         a run past the output limit is stopped even while it does not read. *)
      let feed () =
        (try Eio.Flow.copy_string stdin input_write with Eio.Io _ -> ());
        Eio.Flow.close input_write;
        Eio.Fiber.await_cancel () in
      (* Leaving the switch stops a run that is still going, with its group. *)
      match Eio.Time.with_timeout clock timeout_s (fun () ->
        Eio.Fiber.first feed (fun () -> match drain () with
          | `Exceeded -> Ok None
          | `Drained -> Ok (Some (Eio.Process.await process)))) with
      | exception (Eio.Io _ | Unix.Unix_error _ as exn) -> Error (Peer.Unobserved (Printexc.to_string exn))
      | Error `Timeout -> Error Peer.Timed_out
      | Ok None -> Error Peer.Output_exceeded
      | Ok (Some (`Exited 0)) -> Ok (Buffer.contents output)
      | Ok (Some (`Exited code)) -> Error (Peer.Exited {code; output = Buffer.contents output})
      | Ok (Some (`Signaled signal)) -> Error (Peer.Signaled signal))

(* One ego-browser nodejs process serves every command of a connection.
   ego's SDK keeps a page's dialog and event state in the process, and a
   page blocked on a dialog is not readable from a different SDK process.
   Installed .20 reproduces that asymmetry even while the opener stays alive.
   The SDK's own dialog requirement documents the process-local state. ego hands
   back a process's own output only once it exits, and its console.log is
   read-only, so the process connects back to a Unix socket in the
   connection's private directory, runs each script it receives as an async
   function whose console keeps the lines it writes, and answers them over
   the socket. A command that does not answer within its window, writes past
   the output limit or is cancelled stops the process with its group, as a
   one-run command was stopped; the next command starts another. *)
(* sun_path is 104 bytes on macOS, NUL included; Linux allows 108. The path of
   the directory takes about 90 bytes on macOS, so the name is one byte. *)
let socket_name = "s"
let socket_path_limit_bytes = 103

(* The owner socket is also the SDK process's lifetime authority. A worker
   can disappear while an async SDK call is pending, before the surrounding
   process manager gets to kill its separate foreground group. Merely waking
   the receive loop neither interrupts that call nor drops buffered scripts.
   On owner loss exit this Node session, without finishing a task space or
   closing Ego's user browser. Already dispatched effects remain unknown.
   Socket events require a responsive Node event loop; this is not a promise
   to interrupt arbitrary synchronous CPU work. *)
let session_loop ~socket = String.concat "\n" [
  "const net = await import(\"node:net\");";
  "const AsyncFunction = (async () => {}).constructor;";
  "const socket = net.createConnection(" ^ Yojson.Safe.to_string (`String socket) ^ ");";
  "socket.setEncoding(\"utf8\");";
  "const received = [];";
  "let pending = \"\", closed = false, wake = () => {};";
  "socket.on(\"data\", chunk => { pending += chunk; let end; while ((end = pending.indexOf(\"\\n\")) >= 0) { received.push(pending.slice(0, end)); pending = pending.slice(end + 1); } wake(); });";
  "const ownerGone = () => { if (closed) return; closed = true; socket.destroy(); process.exit(0); };";
  "socket.once(\"end\", ownerGone);";
  "socket.once(\"close\", ownerGone);";
  "socket.once(\"error\", ownerGone);";
  "while (true) {";
  "  while (received.length === 0 && !closed) await new Promise(resolve => { wake = resolve; });";
  "  if (closed) break;";
  "  const command = JSON.parse(received.shift());";
  "  const runStopsAt = typeof command.leftMs === \"number\" ? Date.now() + command.leftMs : null;";
  "  const lines = [];";
  "  const log = (...parts) => { lines.push(parts.map(String).join(\" \")); };";
  "  try { await new AsyncFunction(\"console\", \"runStopsAt\", command.script)({log}, runStopsAt); }";
  "  catch (error) { lines.push(\"the script threw outside its frame: \" + String(error && error.message || error)); }";
  "  socket.write(JSON.stringify({id: command.id, lines}) + \"\\n\");";
  "}";
  "socket.destroy();" ]

(* A started process: [ask] sends one script and reads its answer, and
   stops the process with its group when it does not answer; [close] closes
   its socket, so a process that leaves its loop exits by itself, then stops
   what is left. Both return once the process has ended. [started_at] is when
   it connected; what a script set through CDP lives as long as it does. *)
type session_process = {
  ask : timeout_s:float option -> id:int -> string -> (string, Peer.run_failure) result;
  close : unit -> unit;
  started_at : float }
type session = { sw : Eio.Switch.t; env : Eio_unix.Stdenv.base; command : string; socket : string;
  mutable current : session_process option; mutable next_id : int }

let session ~sw ~env ~command ~directory =
  { sw; env; command; socket = Filename.concat directory socket_name; current = None; next_id = 0 }

let remove_socket path = match Unix.unlink path with
  | () | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let answer_of ~id line = match Yojson.Safe.from_string line with
  | exception Yojson.Json_error _ -> Error (Peer.Unobserved "the ego session answered unreadable JSON")
  | `Assoc fields ->
    (match List.assoc_opt "id" fields, List.assoc_opt "lines" fields with
     | Some (`Int answered), Some (`List lines) when answered = id ->
       let rec texts acc = function
         | [] -> Ok (String.concat "" (List.rev acc))
         | `String line :: rest -> texts ((line ^ "\n") :: acc) rest
         | _ :: _ -> Error (Peer.Unobserved "the ego session answered a line that is not text") in
       texts [] lines
     | Some (`Int _), Some (`List _) -> Error (Peer.Unobserved "the ego session answered another command")
     | _ -> Error (Peer.Unobserved "the ego session answered outside its frame"))
  | _ -> Error (Peer.Unobserved "the ego session answered outside its frame")

(* The process runs under its own switch in a fiber of the connection's
   switch, so it outlives each command and ends with the connection. *)
let start_session t ~timeout_s =
  let clock = Eio.Stdenv.clock t.env in
  if String.length t.socket > socket_path_limit_bytes then
    Error (Peer.Unstarted (Printf.sprintf "the ego session socket path %s is longer than %d bytes" t.socket socket_path_limit_bytes))
  else
    let ready, set_ready = Eio.Promise.create () in
    let stop_requested, request_stop = Eio.Promise.create () in
    let ended, set_ended = Eio.Promise.create () in
    let stop () = ignore (Eio.Promise.try_resolve request_stop ()); Eio.Promise.await ended in
    (* A fork on a cancelled switch never runs its fiber, so nothing would
       resolve [ended] for the stop below; the check raises the
       cancellation before anything starts. *)
    Eio.Switch.check t.sw;
    Eio.Fiber.fork ~sw:t.sw (fun () ->
      Fun.protect ~finally:(fun () ->
          ignore (Eio.Promise.try_resolve set_ready (Error (Peer.Unstarted "the ego session ended before it connected")));
          Eio.Promise.resolve set_ended ()) (fun () ->
        match Eio.Switch.run (fun process_sw ->
          (* Eio owns the listening socket's path until its switch ends.
             End that scope once the handshake answers; the accepted flow
             and process belong to the outer switch and keep serving. *)
          let written = Buffer.create read_chunk_bytes and chunk = Cstruct.create read_chunk_bytes in
          let drained, set_drained = Eio.Promise.create () in
          let ended_early status = match status with
            | `Exited code -> Peer.Exited {code; output = Buffer.contents written}
            | `Signaled signal -> Peer.Signaled signal in
          let connected = Eio.Switch.run (fun listener_sw ->
            remove_socket t.socket;
            let listening = Eio.Net.listen ~sw:listener_sw ~backlog:1 (Eio.Stdenv.net t.env) (`Unix t.socket) in
            let manager = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:stop_grace_s in
            let input_read, input_write = Eio_unix.pipe process_sw in
            let output_read, output_write = Eio_unix.pipe process_sw in
            match Eio.Process.spawn ~sw:process_sw manager ~stdin:input_read ~stdout:output_write ~stderr:output_write
                    [t.command; "nodejs"; "-e"; session_loop ~socket:t.socket] with
            | exception (Eio.Io _ as exn) -> Error (Peer.Unstarted (Printexc.to_string exn))
            | exception Unix.Unix_error (code, _, _) -> Error (Peer.Unstarted (Unix.error_message code))
            | process ->
              Eio.Flow.close input_read; Eio.Flow.close input_write; Eio.Flow.close output_write;
              (* What the process writes reaches ego only when it exits; the
                 start of it says why a process ended early. *)
              (* A daemon, so a switch that is leaving stops the process
                 instead of waiting for its output to end. *)
              Eio.Fiber.fork_daemon ~sw:process_sw (fun () ->
                let rec drain () = match Eio.Flow.single_read output_read chunk with
                  | read ->
                    if Buffer.length written + read <= Peer.output_limit_bytes then
                      Buffer.add_string written (Cstruct.to_string ~len:read chunk);
                    drain ()
                  | exception (End_of_file | Eio.Io _) -> Eio.Promise.resolve set_drained (); `Stop_daemon in
                drain ());
              (* A stop asked for while the process has not connected, by a
                 start that was cancelled, ends the wait as well. *)
              match Eio.Time.with_timeout clock timeout_s (fun () ->
                Eio.Fiber.any [
                  (fun () -> Ok (`Connected (fst (Eio.Net.accept ~sw:process_sw listening))));
                  (fun () -> Ok (`Ended (Eio.Process.await process)));
                  (fun () -> Eio.Promise.await stop_requested; Ok `Stopped) ]) with
              | Error `Timeout -> Error Peer.Timed_out
              | Ok (`Ended status) -> Error (ended_early status)
              | Ok `Stopped -> Error (Peer.Unstarted "the ego session was stopped before it connected")
              | Ok (`Connected flow) -> Ok (process, flow)) in
          match connected with
          | Error failure -> ignore (Eio.Promise.try_resolve set_ready (Error failure))
          | Ok (process, flow) ->
              let reader = Eio.Buf_read.of_flow flow ~initial_size:read_chunk_bytes ~max_size:Peer.output_limit_bytes in
              let ended_now () =
                (* The socket closed: the process is ending, and its status says how. *)
                match Eio.Time.with_timeout clock stop_grace_s (fun () ->
                  let status = Eio.Process.await process in Eio.Promise.await drained; Ok status) with
                | Ok status -> ended_early status
                | Error `Timeout -> Peer.Unobserved "the ego session closed its socket and did not exit" in
              let ask ~timeout_s ~id script =
                let failed failure = Eio.Cancel.protect stop; Error failure in
                let exchange () =
                  let left_ms = match timeout_s with
                    | Some seconds -> `Int (Float.to_int (seconds *. 1000.))
                    | None -> `Null in
                  Eio.Flow.copy_string (Yojson.Safe.to_string (`Assoc ["id",`Int id;"script",`String script;"leftMs",left_ms]) ^ "\n") flow;
                  Ok (Wire_line.line reader) in
                match (match timeout_s with None -> exchange ()
                  | Some seconds -> Eio.Time.with_timeout clock seconds exchange) with
                | Ok line -> (match answer_of ~id line with Ok output -> Ok output | Error failure -> failed failure)
                | Error `Timeout -> failed Peer.Timed_out
                | exception Eio.Buf_read.Buffer_limit_exceeded -> failed Peer.Output_exceeded
                | exception End_of_file -> let failure = ended_now () in failed failure
                | exception (Eio.Io _ as exn) -> failed (Peer.Unobserved (Printexc.to_string exn))
                | exception (Eio.Cancel.Cancelled _ as exn) -> Eio.Cancel.protect stop; raise exn in
              let close () =
                (try Eio.Flow.shutdown flow `All with Eio.Io _ -> ());
                ignore (Eio.Time.with_timeout clock stop_grace_s (fun () -> Ok (Eio.Process.await process)));
                stop () in
              ignore (Eio.Promise.try_resolve set_ready (Ok {ask; close; started_at = Eio.Time.now clock}));
              Eio.Promise.await stop_requested) with
        | () -> ()
        | exception (Eio.Io _ as exn) ->
          ignore (Eio.Promise.try_resolve set_ready (Error (Peer.Unstarted (Printexc.to_string exn))))));
    (* A start that failed has stopped its process by the time it answers.
       A start that is cancelled stops it too, so no process connects
       later to a caller that is gone and holds the connection open. *)
    match Eio.Promise.await ready with
    | Ok process -> Ok process
    | Error failure -> Eio.Promise.await ended; Error failure
    | exception (Eio.Cancel.Cancelled _ as exn) -> Eio.Cancel.protect stop; raise exn

(* Stopping a run spends the stop grace, so it is taken out of the window
   the peer gives. Commands come one at a time: the connection's fiber
   answers one before it takes the next. *)
let run_session t ~window_s script =
  let clock = Eio.Stdenv.clock t.env in
  let timeout_s = Option.map (fun window -> window -. stop_grace_s) window_s in
  match timeout_s with
  | Some seconds when seconds <= 0. -> Error (Peer.Unstarted "the reply window has no time left to stop its SDK process")
  | None | Some _ ->
    let deadline = Option.map (fun seconds -> Eio.Time.now clock +. seconds) timeout_s in
    let startup_window = match timeout_s with Some seconds -> seconds
      | None -> B.reply_timeout_sec B.Tabs_list -. stop_grace_s in
    let started = match t.current with
      | Some process -> Ok process
      | None -> start_session t ~timeout_s:startup_window in
    match started with
    | Error failure -> Error failure
    | Ok process ->
      t.current <- Some process;
      t.next_id <- t.next_id + 1;
      let timeout_s = Option.map (fun deadline -> Float.max 0. (deadline -. Eio.Time.now clock)) deadline in
      match process.ask ~timeout_s ~id:t.next_id script with
      | Ok _ as answered -> answered
      | Error _ as failed -> t.current <- None; failed
      | exception (Eio.Cancel.Cancelled _ as exn) -> t.current <- None; raise exn
let runner t : Peer.runner = fun ~window_s script -> run_session t ~window_s:(Some window_s) script
let native_runner t script = run_session t ~window_s:None script
let sdk_process_started_at t = Option.map (fun process -> process.started_at) t.current

(* The connection's end: the process leaves its loop once its socket closes. *)
let end_session t = match t.current with
  | None -> ()
  | Some process -> t.current <- None; process.close ()

let version ~env ~program ~command =
  let* output = run_command ~env ~timeout_s:version_timeout_s ~stdin:"" ~command ["--version"]
    (* Named, so that a slow version probe is not read as a slow script. *)
    |> Result.map_error (fun failure -> Browser_runtime_dependencies.name program ^ " --version: " ^ Peer.run_failure_message failure) in
  Browser_runtime_dependencies.versions program output

let capture_directory () = Systhread_host.run ~label:__FUNCTION__ (fun () ->
  match Runtime_process_folder.create ~purpose:"ego" with
  | directory -> Ok directory
  | exception Sys_error detail -> Error detail)

(* Only ego writes into this run's directory, and only screenshots, which the
   peer removes once read; a stopped capture leaves its file behind. The
   session's socket is there only until its process connects. *)
let remove_capture_directory directory = Systhread_host.run ~label:__FUNCTION__ (fun () ->
  let unix_error path code = Error (path ^ ": " ^ Unix.error_message code) in
  match Sys.readdir directory with
  | exception Sys_error detail -> Error detail
  | names ->
    let* () = Array.fold_left (fun removed name ->
      let* () = removed in
      let path = Filename.concat directory name in
      match Unix.lstat path with
      | {Unix.st_kind = Unix.S_REG; _} ->
        (match Unix.unlink path with () -> Ok () | exception Unix.Unix_error (code, _, _) -> unix_error path code)
      | {Unix.st_kind = (Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK); _} ->
        Error (path ^ " is not a screenshot file")
      | exception Unix.Unix_error (code, _, _) -> unix_error path code) (Ok ()) names in
    match Unix.rmdir directory with
    | () -> Ok ()
    | exception Unix.Unix_error (code, _, _) -> unix_error directory code)

(* The ego connection's downloads sit in the worker's download folder the
   broker publishes from. *)
let downloads_folder = "ego"
(* How a connection cycle that got as far as serving or publishing ended: with
   this run, by a failure, or with a published reason and the wake of the
   recovery that was attached before it. The wake carries that reason. *)
type connection_end = Connected | Broke of string
  | Waits_for_recovery of Browser_addon_observation.unavailable Eio.Promise.t

let run ?(on_lane_ended=fun () -> ()) ~backend ~env ~owner ~downloads (served : Browser_configuration.served_ego) work =
  let command = served.executable and admission = served.admission in
  let label, by = match admission with
    | Browser_configuration.Profiled_space {name; _} -> name, Peer.By_name name
    | Agent_space id | Claim_operator_space id -> Printf.sprintf "id %d" id, Peer.By_id id in
  let downloads = {Peer.root = Filename.concat downloads downloads_folder;
    publish = (fun path -> Systhread_host.run ~label:__FUNCTION__ (fun () -> Browser_addon_owner.publish_download owner path))} in
  let startup, started = Eio.Promise.create () in
  (* [work] returning ends this run: the supervisor stops waiting for a
     reclaim that can no longer be served, and a serving cycle closes. *)
  let work_done, work_finished = Eio.Promise.create () in
  (* One take_over: a fresh session reads ego's list once more, since the
     published reason is about the moment the connection ended, and the proved
     rule decides by that list. The same session claims a Space that the
     operator holds and the declaration names as theirs. One that is to be
     opened is left to the supervisor cycle below. The answer goes to the
     request that asked, the connection follows on its own. Only a claim that
     was sent can have done something, and the peer says what may be told of
     it. *)
  let recover (published : Browser_addon_observation.unavailable) =
    let nothing_done detail = Error (Browser_outcome_laws.Nothing_done, detail) in
    let space = match published with
      | Browser_addon_observation.Ego_user_owned_name {space; _} | Ego_space_missing {space; _}
      | Ego_end_unconfirmed {space; _} -> space in
    let take_back run = match Browser_space_laws.to_take_back admission (Peer.observe_space ~run ~by) with
      | The_operator_has_it (Claim space_id) ->
        (match Peer.claim_space ~run ~space_id with
         | Ok (space_id, space_name) -> Ok (Browser_addon_owner.Reclaimed {space_id; space_name})
         | Error (Nothing_done, detail) -> nothing_done detail
         | Error ((Not_known as told), detail) ->
           Error (told, detail ^ "; ego may have made the claim all the same. This worker now reads ego's task space list again and opens the Space if the agent has it. Read BrowserTabs mode=connections before another take_over"))
      | The_operator_has_it Not_declared ->
        nothing_done (Printf.sprintf "ego lists task space %s as the operator's, and this worker's declaration does not name it with operator_space_id, so it was not claimed. Ask again once ego no longer lists it as the operator's; until then open_space opens a task space of another name" label)
      | The_operator_has_it No_number -> nothing_done "the refused ego task space was observed without its id"
      | The_operator_has_it Several ->
        nothing_done "several ego task spaces share the refused name, so one is not chosen for the operator"
      | Open_it_again -> Ok (Browser_addon_owner.Reopening {space})
      | Its_number_is_gone id ->
        nothing_done (Printf.sprintf "ego no longer lists task space %d, and this worker's declaration names that Space by its number, so it is not opened again; change the declared Space" id)
      | Not_looked_up detail ->
        nothing_done (Printf.sprintf "ego's task space listing could not be read, so nothing was done with task space %s: %s" label detail) in
    let* directory = match capture_directory () with
      | Ok directory -> Ok directory
      | Error detail -> nothing_done detail in
    (* A folder that stays behind says nothing about the Space, so the answer
       does not depend on it. *)
    let remove () = match Eio.Cancel.protect (fun () -> remove_capture_directory directory) with
      | Ok () -> ()
      | Error detail -> Log.Server.warn "browser Add-on the ego screenshot directory was not removed: %s" detail in
    let taken_back () = Eio.Switch.run (fun sw ->
      let session = session ~sw ~env ~command ~directory in
      let answer = take_back (runner session) in
      Eio.Cancel.protect (fun () -> end_session session);
      answer) in
    match taken_back () with
    | exception exn -> remove (); raise exn
    | answer -> remove (); answer in
  (* Attach the recovery for the record about to be published and return
     its wake. The hook runs in the caller's fiber; a later record replaces
     it with its own wake. The record goes, and the supervisor wakes, when the
     Space came back and also when a claim may have run: the record can be
     wrong then. Without a record no take_over is served, so the supervisor
     starts again before anybody can ask for a second claim. *)
  let await_recovery () =
    Browser_addon_owner.detach_ego_recovery owner;
    let wake, awake = Eio.Promise.create () in
    (match Browser_addon_owner.attach_ego_recovery owner (fun published ->
       let answer = recover published in
       let starts_again = match answer with
         | Ok (Browser_addon_owner.Reclaimed _ | Reopening _) -> true
         | Error (told, (_ : string)) -> Browser_outcome_laws.is_looked_up_again told in
       if starts_again then begin
         Browser_addon_owner.clear_ego_unavailable owner;
         ignore (Eio.Promise.try_resolve awake published)
       end;
       answer) with
     | Error detail ->
       Log.Server.warn "browser Add-on ego recovery was not attached: %s" detail
     | Ok () -> ());
    wake in
  (* The recovery is attached before the record is published, so whoever reads
     the record can act on it. *)
  let publish (record : Browser_addon_observation.unavailable) =
    let wake = await_recovery () in
    (match Browser_addon_owner.mark_ego_unavailable owner record with
     | Error detail -> Log.Server.warn "browser Add-on could not publish ego unavailability: %s" detail
     | Ok () ->
       (match record, admission with
        | Ego_user_owned_name {space; _}, _ ->
          Log.Server.warn "browser Add-on ego unavailable: task space %S is user-owned; take_over with lane=live and no clientId reclaims one declared with operator_space_id once the operator asks to continue" space
        | Ego_space_missing {space; space_id; _}, Browser_configuration.Profiled_space _ ->
          Log.Server.info "browser Add-on ego connection ended: ego no longer has task space %d (%S); its name opens it again" space_id space
        | Ego_space_missing {space; space_id; _}, (Agent_space _ | Claim_operator_space _) ->
          Log.Server.warn "browser Add-on ego connection ended: ego no longer has task space %d (%S), and this worker names it by its number, so change the declared Space" space_id space
        | Ego_end_unconfirmed {space; space_id; _}, _ ->
          Log.Server.warn "browser Add-on ego connection ended: the end of ego task space %d (%S) was not confirmed; ego's list is read again when the Space is asked for" space_id space));
    wake in
  let serve_space directory ~version ~engine_version = Eio.Switch.run (fun sw ->
    let session = session ~sw ~env ~command ~directory in
    let ended outcome = Eio.Cancel.protect (fun () -> end_session session); outcome in
    (* The listing is read before anything opens: a Space the operator owns
       is never opened, since opening one by its number ends the SDK process.
       Only a Space declared with operator_space_id is claimed back, by the
       Keeper's take_over. A Space declared by number is not opened when the
       listing cannot be read: by name ego refuses a taken name without
       harm, by number there is no such refusal. *)
    let observation = Peer.observe_space ~run:(runner session) ~by in
    (match observation with
     | Peer.Listing_unavailable detail ->
       Log.Server.warn "browser Add-on could not inspect ego task space %s: %s" label detail
     | Peer.None_listed | Peer.Only_an_agents | Peer.User_owned_matches _ -> ());
    ended @@ match Browser_space_laws.before_opening admission observation with
    | Wait_for_a_claim ids ->
      Ok (Waits_for_recovery (publish (Ego_user_owned_name
        {space=label; ids; observed_at=Eio.Time.now (Eio.Stdenv.clock env)})))
    | The_operators ->
      Error (Printf.sprintf "ego task space %s belongs to the operator; declare it with operator_space_id so the Keeper can claim it" label)
    | Owner_not_known detail ->
      Error (Printf.sprintf "ego task space %s was not opened: ego's task space listing could not be read (%s), and opening a Space the operator owns by its number ends the ego process" label detail)
    | Go_on ->
    let browser = B.browser_of_backend backend in
    let* numbering = Peer.numbering ~run:(runner session) ~browser in
    let* peer = Peer.open_space ~admission ~browser ~version ~capture_directory:directory ~downloads
        ~now:(fun () -> Eio.Time.now (Eio.Stdenv.clock env))
        ~run:(runner session) ~run_native:(native_runner session) in
    let client_id = Peer.connection_id ~browser ~numbering (Peer.space peer) in
    let client = {B.client_id; browser; version; engine_version; transport = B.Ego_task_space;
      space=Some (Peer.space peer)} in
    (* One connection cycle owns its own stop pair: this cycle's cleanup
       waits for this cycle's own end, never for an earlier refusal's, and
       [work] returning closes the cycle with the run. *)
    let cycle_stopping, stop_cycle = Eio.Promise.create ()
    and cycle_stopped, settle_cycle = Eio.Promise.create () in
    let poll window_sec = Browser_addon_owner.poll_live owner ~client ~window_sec in
    let attached =
      let* first = poll 0. in
      let* () = if Option.is_none first then Ok () else Error "the ego connection received input before attachment" in
      Browser_addon_owner.attach_live ~ego_space:{Browser_addon_owner.space_observation=(fun () -> Peer.space_observation peer);
        space_presence=(fun () -> Peer.space_presence peer)}
        owner ~client_id ~cleanup:(fun () ->
        ignore (Eio.Promise.try_resolve stop_cycle ());
        let* () = Eio.Promise.await cycle_stopped in
        Peer.retirement_settlement peer) in
    let served = match attached with
      | Error detail -> Error detail
      | Ok () ->
        ignore (Eio.Promise.try_resolve started (Ok Connected));
        let rec serve () =
          let* command = poll B.default_timeout_sec in
          match command with
          | None -> if Browser_addon_owner.is_retired owner then Ok Connected else serve ()
          | Some (command : B.issued) ->
            let result =
              let* verb, args, actor = Live.decode command |> Result.map_error (fun detail -> Live.Before_effect detail) in
              Peer.dispatch ~command_id:command.id peer ?actor ~verb args in
            let stamped = Peer.with_session_state peer ~sdk_process_started_at:(sdk_process_started_at session) result in
            (* A refused delivery loses this one result. The server stopped
               waiting for it, and its caller was told the outcome is
               unknown; a connection that is gone fails the next poll. *)
            let deliver () =
              match Browser_addon_owner.deliver_live owner ~client_id ~id:command.id ~payload:(Live.payload stamped) with
              | Ok () -> ()
              | Error detail ->
                Log.Server.warn "browser Add-on ego result of command %s was not delivered: %s" command.id detail in
            (* The command after which no Page can be reached here is the
               last one. The reason is published while the connection is still
               listed, so nobody sees it gone without one. No fiber runs
               between the answer and the disconnect, so whoever has the
               answer is not offered this connection again. Nothing opens a
               Space until someone asks for it. *)
            let over record =
              let wake = publish record in
              deliver ();
              Browser_addon_owner.disconnect_live owner client_id;
              Ok (Waits_for_recovery wake) in
            let {B.id=space_id; name=space} = Peer.space peer and observed_at = Eio.Time.now (Eio.Stdenv.clock env) in
            match Peer.fate peer with
            | Goes_on -> deliver (); serve ()
            | Its_space_is_gone -> over (Ego_space_missing {space; space_id; observed_at})
            | Its_space_is_the_operators -> over (Ego_user_owned_name {space; ids=[space_id]; observed_at})
            | Its_end_is_not_known -> over (Ego_end_unconfirmed {space; space_id; observed_at}) in
        (* The connection was listed, so a failure from here on is not one of
           a Space that did not open. *)
        (match Eio.Fiber.first serve
          (fun () -> Eio.Fiber.first
             (fun () -> ignore (Eio.Promise.await cycle_stopping); Ok Connected)
             (fun () -> ignore (Eio.Promise.await work_done); Ok Connected)) with
         | Ok _ as ended -> ended
         | Error detail -> Ok (Broke detail)) in
    Browser_addon_owner.disconnect_live owner client_id;
    ignore (Eio.Promise.try_resolve settle_cycle (Ok ()));
    served) in
  let connect () =
    let* version, engine_version = version ~env ~program:(Browser_runtime_dependencies.of_backend backend) ~command in
    let* directory = capture_directory () in
    let removed () = Eio.Cancel.protect (fun () -> remove_capture_directory directory)
      |> Result.map_error (fun detail -> "the ego screenshot directory was not removed: " ^ detail) in
    match serve_space directory ~version ~engine_version with
    | exception exn ->
      (match removed () with Ok () -> () | Error detail -> Log.Server.warn "browser Add-on %s" detail);
      raise exn
    | served ->
      match served, removed () with
      | Error detail, Error removal -> Error (detail ^ "; " ^ removal)
      | Error detail, Ok () -> Error detail
      | Ok (Broke detail), Error removal -> Ok (Broke (detail ^ "; " ^ removal))
      | Ok (Connected | Waits_for_recovery _), Error removal -> Ok (Broke removal)
      | Ok outcome, Ok () -> Ok outcome in
  Eio.Switch.run (fun lifetime ->
    Eio.Fiber.fork ~sw:lifetime (fun () ->
      let settle outcome =
        (* Answering the startup promise is idempotent; revoking on an
           error before any answer is the once-only part. *)
        Eio.Cancel.protect (fun () ->
          (match outcome with Ok _ -> () | Error _ -> Browser_addon_owner.revoke owner);
          ignore (Eio.Promise.try_resolve started outcome)) in
      (* A connection that broke after the run started leaves the lane done: the
         owner stops serving, and the embedder's [on_lane_ended] ends the
         worker host. The worker binary passes its own stop switch; an
         embedded run decides for itself how to end. *)
      let failed_after_start detail =
        Log.Server.warn "browser Add-on ego lane ended: %s" detail;
        Browser_addon_owner.revoke owner;
        on_lane_ended () in
      let rec recovered_or_ended wake =
        match Eio.Fiber.first
          (fun () -> `Recovered (Eio.Promise.await wake))
          (fun () -> ignore (Eio.Promise.await work_done); `Work_ended) with
        | `Recovered published -> loop (Some published)
        | `Work_ended -> ()
      (* [taken_back]: the reason of the connection that a take_over brings
         back, or none for the first one. *)
      and loop taken_back =
        match connect (), taken_back with
        | Ok (Waits_for_recovery wake as unserved), _ ->
          (* The cycle published its reason before it ended, so a caller that
             reads the snapshot right after start sees why nothing is served. *)
          settle (Ok unserved);
          recovered_or_ended wake
        | Ok Connected, _ ->
          (* The serving cycle ends itself when work does; the run then
             returns from [work] below. *)
          settle (Ok Connected)
        | Error detail, Some published ->
          (* The Space did not open again. Nobody serves it, as before the
             take_over, so its reason stands again and the next one looks
             again. The other ego connections do not depend on this Space. *)
          Log.Server.warn "browser Add-on ego task space %s did not open again: %s" label detail;
          recovered_or_ended (publish published)
        | Error detail, None | Ok (Broke detail), _ ->
          (* A failure before startup answered ends the run with its reason;
           after it answered — including a first cycle that connected and
           then failed — the lane is done and the worker host must stop. *)
          (match Eio.Promise.peek startup with
           | Some (Ok _) -> failed_after_start detail
           | Some (Error _) | None -> settle (Error detail))
        | exception (Eio.Cancel.Cancelled _ as exn) ->
          Eio.Cancel.protect (fun () ->
            Browser_addon_owner.revoke owner;
            ignore (Eio.Promise.try_resolve started (Error "the ego connection was cancelled")));
          raise exn
        | exception exn ->
          let detail = Printexc.to_string exn in
          (match Eio.Promise.peek startup with
           | Some (Ok _) -> failed_after_start detail
           | Some (Error _) | None -> settle (Error detail)) in
      loop None);
    match Eio.Promise.await startup with
    | Error detail -> invalid_arg ("ego connection: " ^ detail)
    | Ok _ ->
        work ();
        ignore (Eio.Promise.try_resolve work_finished ()))