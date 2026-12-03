open Masc_desktop_chat
open Masc_desktop_net
open Masc_desktop_store

type command =
  | Load_settings
  | Connect of Settings.t
  | Read_roster of Http_exchange.server
  | Chat of { server : Http_exchange.server; keeper : string; request : Chat_screen.request }
  | Quit

type answer =
  | Settings_loaded of (Settings.t, Settings.problem) result
  | Connected of (Settings.t, string) result
  | Saved_records of (Operation_store.loaded, string) result
  | Roster of (Server_reads.roster, Server_reads.failure) result
  | Chat_reply of { keeper : string; reply : Chat_screen.reply }

let read_timeout_s = 30.0

let server_of (settings : Settings.t) : Http_exchange.server = { base_uri = settings.server; token = settings.token }

(* An exception a fiber raises would fail the worker's switch and stop
   every other read and run, with the window still up. It goes to the
   screen instead (cancellation goes on as it is). Http_exchange lets an
   exception raised while a connection closes reach its caller; this is
   where it lands. *)
let guarded ~on_error work () =
  match work () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception error -> on_error (Printexc.to_string error)

let run_operation ~sw env store ~post ~server ~keeper (record : Chat_operation.record) start request =
  let request_id = record.request_id in
  let reply reply = post (Chat_reply { keeper; reply }) in
  let report_store_error = function
    | Ok () -> ()
    | Error problem -> reply (Store_failed { request_id; problem })
  in
  Eio.Fiber.fork ~sw
    (guarded
       ~on_error:(fun problem -> reply (Run_stopped { request_id; problem }))
       (fun () ->
         Operation_runner.run (Chat_transport.make env server)
           ~body:(fun since_seq -> Stream_request.body request ~since_seq)
           ~on_event:(fun (event : Operation_runner.event) ->
             (match event with
              | Record_changed changed -> report_store_error (Operation_store.save store changed)
              | Ended _ -> report_store_error (Operation_store.remove store ~request_id)
              | Show _ | Reload_history | Sign_in _ | Interrupted _ -> ());
             reply (Event { request_id; event }))
           start))

let chat ~sw env store ~post ~server ~keeper (request : Chat_screen.request) =
  let reply reply = post (Chat_reply { keeper; reply }) in
  match request with
  | Read_history { cursor } ->
    Eio.Fiber.fork ~sw
      (guarded
         ~on_error:(fun problem -> reply (History { cursor; page = Error (No_answer (Unreachable problem)) }))
         (fun () ->
           reply (History { cursor; page = Server_reads.history_page env ~timeout_s:read_timeout_s server ~keeper ~cursor })))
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
      run_operation ~sw env store ~post ~server ~keeper record (Chat_operation.submit record) request)
  | Run { record; request; shown } ->
    run_operation ~sw env store ~post ~server ~keeper record (Chat_operation.restore ?shown record) request

let run env ~getenv ~config ~records ~commands ~answers =
  let store = Operation_store.make records in
  let post answer = Mailbox.push answers answer in
  let exception Quit_requested in
  match
    Eio.Switch.run @@ fun sw ->
    let handle = function
      | Load_settings -> (
        let loaded = Settings.load ~getenv config in
        post (Settings_loaded loaded);
        match loaded with
        | Ok _ -> post (Saved_records (Operation_store.load store))
        | Error _ -> ())
      | Connect settings -> (
        match Settings.save config settings with
        | Ok () ->
          post (Connected (Ok settings));
          post (Saved_records (Operation_store.load store))
        | Error problem -> post (Connected (Error problem)))
      | Read_roster server ->
        Eio.Fiber.fork ~sw
          (guarded
             ~on_error:(fun problem -> post (Roster (Error (No_answer (Unreachable problem)))))
             (fun () -> post (Roster (Server_reads.roster env ~timeout_s:read_timeout_s server))))
      | Chat { server; keeper; request } -> chat ~sw env store ~post ~server ~keeper request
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

