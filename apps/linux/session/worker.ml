open Masc_desktop_chat
open Masc_desktop_net
open Masc_desktop_store

type connection = {
  server : Http_exchange.server;
  scope : Connection_scope.t;
}

type identify_failure =
  | Sign_in of Local_login.failure
  | Whoami of Server_reads.failure

type command =
  | Load_settings
  | Connect of Settings.t
  | Identify of Settings.t
  | Load_records of Connection_scope.t
  | Read_roster of connection
  | Chat of { connection : connection; keeper : string; request : Chat_screen.request }
  | Quit

type answer =
  | Settings_loaded of (Settings.t, Settings.problem) result
  | Settings_saved of (Settings.t, string) result
  | Identified of { settings : Settings.t; result : (connection, identify_failure) result }
  | Saved_records of { scope : Connection_scope.t; loaded : (Operation_store.loaded, string) result }
  | Roster of { connection : connection; roster : (Server_reads.roster, Server_reads.failure) result }
  | Chat_reply of { connection : connection; keeper : string; reply : Chat_screen.reply }

let read_timeout_s = 30.0

(* What the requests show the server: the token itself, or a session
   the local operator's key signs in for (RFC D3). *)
let credential_of env (settings : Settings.t) =
  match settings.credential with
  | Token token -> Ok (Http_exchange.Bearer token)
  | Workspace workspace ->
    Result.map_error
      (fun failure -> Sign_in failure)
      (Local_login.sign_in env ~timeout_s:read_timeout_s settings.server ~workspace)

let identify env (settings : Settings.t) =
  let ( let* ) = Result.bind in
  let* credential = credential_of env settings in
  let server : Http_exchange.server = { base_uri = settings.server; credential } in
  let* principal =
    Result.map_error (fun failure -> Whoami failure) (Server_reads.whoami env ~timeout_s:read_timeout_s server)
  in
  Ok { server; scope = Connection_scope.make ~server:server.base_uri principal }
let store_of records scope = Operation_store.make Eio.Path.(records / Connection_scope.key scope)

(* An exception a run raises would fail the worker's switch and stop
   every other read and run, with the window still up. It goes to the
   screen instead (cancellation goes on as it is). Http_exchange lets an
   exception raised while a connection closes reach its caller; this is
   where a run's lands. A read's comes back from Server_reads as Raised. *)
let guarded ~on_error work () =
  match work () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> on_error (Printexc.to_string error)

let run_operation ~sw env store ~post ~connection ~keeper (record : Chat_operation.record) start request =
  let request_id = record.request_id in
  let reply reply = post (Chat_reply { connection; keeper; reply }) in
  let report_store_error = function
    | Ok () -> ()
    | Error problem -> reply (Store_failed { request_id; problem })
  in
  (* After Ended the message's outcome stands and its record is gone, so a
     later exception (closing the connection) is not the screen's: it would
     say the record resumes. *)
  let ended = ref false in
  Eio.Fiber.fork ~sw
    (guarded
       ~on_error:(fun problem ->
         if !ended then Printf.eprintf "masc-desktop: run %s raised after it ended: %s\n%!" request_id problem
         else reply (Run_stopped { request_id; problem }))
       (fun () ->
         Operation_runner.run (Chat_transport.make env connection.server)
           ~body:(fun since_seq -> Stream_request.body request ~since_seq)
           ~on_event:(fun (event : Operation_runner.event) ->
             (match event with
              | Record_changed changed -> report_store_error (Operation_store.save store changed)
              | Ended _ ->
                ended := true;
                report_store_error (Operation_store.remove store ~request_id)
              | Show _ | Reload_history | Sign_in _ | Interrupted _ -> ());
             reply (Event { request_id; event }))
           start))

let chat ~sw env store ~post ~connection ~keeper (request : Chat_screen.request) =
  let reply reply = post (Chat_reply { connection; keeper; reply }) in
  match request with
  | Read_history read ->
    let cursor =
      match read.page_kind with
      | Latest | After_end -> None
      | Earlier cursor -> Some cursor
    in
    Eio.Fiber.fork ~sw (fun () ->
        reply
          (History { read; page = Server_reads.history_page env ~timeout_s:read_timeout_s connection.server ~keeper ~cursor }))
  | Send { text } -> (
    let request_id = Request_id.make (Eio.Stdenv.secure_random env) in
    let request = Stream_request.make ~keeper ~request_id ~message:text in
    let record : Chat_operation.record =
      { keeper; request_id; body = Stream_request.body request ~since_seq:None; accepted = false }
    in
    (* Saved before the POST, so an app that quits finds it again (D3). *)
    match Operation_store.save store record with
    | Error problem -> reply (Send_refused problem)
    | Ok () ->
      reply (Started { request_id; text });
      run_operation ~sw env store ~post ~connection ~keeper record (Chat_operation.submit record) request)
  | Run { record; request; after_sign_in } ->
    let after_sign_in =
      match (connection.server.credential, after_sign_in) with
      | Bearer _, Some Chat_operation.First_post_refused -> None
      | Bearer _, (Some (Replay_after_lookup _) | None) | Session _, _ -> after_sign_in
    in
    run_operation ~sw env store ~post ~connection ~keeper record (Chat_operation.restore ?after_sign_in record) request

let run env ~getenv ~config ~records ~commands ~answers =
  let post answer = Mailbox.push answers answer in
  let exception Quit_requested in
  match
    Eio.Switch.run @@ fun sw ->
    let handle = function
      | Load_settings -> post (Settings_loaded (Settings.load ~getenv config))
      | Connect settings -> post (Settings_saved (Result.map (fun () -> settings) (Settings.save config settings)))
      | Identify settings -> Eio.Fiber.fork ~sw (fun () -> post (Identified { settings; result = identify env settings }))
      | Load_records scope -> post (Saved_records { scope; loaded = Operation_store.load (store_of records scope) })
      | Read_roster connection ->
        Eio.Fiber.fork ~sw (fun () ->
            post (Roster { connection; roster = Server_reads.roster env ~timeout_s:read_timeout_s connection.server }))
      | Chat { connection; keeper; request } ->
        chat ~sw env (store_of records connection.scope) ~post ~connection ~keeper request
      | Quit -> raise Quit_requested
    in
    let rec serve () =
      Eio_unix.await_readable (Mailbox.wake_fd commands);
      List.iter handle (Mailbox.take_all commands);
      serve ()
    in
    serve ()
  with
  | () -> ()
  | exception Quit_requested -> ()

