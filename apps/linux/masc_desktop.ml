(* masc-desktop, the Linux Keeper chat app (RFC-native-keeper-chat-clients
   D6). GTK runs in the main domain and the Eio worker in another; they
   talk through two mailboxes (D6 rule 2). The loop is GMain.main (rule 1),
   and a timer beats for the stall watch (rule 3). *)

open Masc_desktop_session
open Masc_desktop_store

let fail_to_start problem =
  prerr_endline ("masc-desktop: " ^ problem);
  exit 2

(* How long a closed window waits for the worker to stop, and how often it
   looks. *)
let quit_wait = Mtime.Span.(3 * s)
let quit_poll_s = 0.05

let stall_line = function
  | Stall_watch.Stalled quiet -> Printf.eprintf "masc-desktop: the window has not drawn for %.1f s\n%!" quiet
  | Recovered length -> Printf.eprintf "masc-desktop: the window drew again after %.1f s\n%!" length
  | Running -> ()

let () =
  ignore (GMain.init ());
  let getenv = Sys.getenv_opt in
  let config, records =
    match (Settings.config_folder ~getenv, Settings.state_folder ~getenv) with
    | Ok config, Ok records -> (config, records)
    | Error problem, _ | _, Error problem -> fail_to_start problem
  in
  let commands = Mailbox.create () and answers = Mailbox.create () in
  let stall = Stall_watch.create ~now:(Mtime_clock.now ()) ~limit_ms:Stall_watch.default_limit_ms in
  let worker_done = Atomic.make false in
  let worker =
    Domain.spawn (fun () ->
        Fun.protect ~finally:(fun () -> Atomic.set worker_done true) @@ fun () ->
        Eio_posix.run @@ fun env ->
        let fs = Eio.Stdenv.fs env in
        Eio.Switch.run @@ fun sw ->
        Eio.Fiber.fork_daemon ~sw (fun () -> Stall_watch.watch stall (Eio.Stdenv.clock env) ~on_reading:stall_line);
        (* The stall watch is a daemon: it ends when the worker returns on Quit. *)
        Worker.run
          (env :> Eio_unix.Stdenv.base)
          ~getenv ~config:Eio.Path.(fs / config) ~records:Eio.Path.(fs / records) ~commands ~answers)
  in
  let app, first = App_screen.start () in
  let app = ref app in
  let window_ref = ref None in
  let step (next, sent) =
    app := next;
    List.iter (Mailbox.push commands) sent
  in
  let draw () = Option.iter (fun window -> Window.draw window !app) !window_ref in
  let apply change =
    step change;
    draw ()
  in
  let on_action : Window.action -> unit = function
    | Connect_clicked { server_text; credential } -> apply (App_screen.connect !app ~server_text ~credential)
    | Refresh_clicked -> apply (App_screen.refresh_roster !app)
    | Disconnect_clicked -> apply (App_screen.disconnect !app)
    | Keeper_selected keeper -> apply (App_screen.select !app keeper)
    | Draft_changed text -> (
      (* The entry already shows the text: the state takes it without a draw. *)
      match App_screen.selected !app with
      | Some keeper -> step (App_screen.act !app keeper (fun chat -> (Chat_screen.edit_draft chat text, [])))
      | None -> ())
    | Send_clicked -> (
      match App_screen.selected !app with
      | Some keeper -> apply (App_screen.act !app keeper Chat_screen.send)
      | None -> ())
    | Earlier_clicked -> (
      match App_screen.selected !app with
      | Some keeper -> apply (App_screen.act !app keeper Chat_screen.load_earlier)
      | None -> ())
  in
  let window = Window.create ~on_action in
  window_ref := Some window;
  ignore
    (GMain.Io.add_watch ~cond:[ `IN ]
       ~callback:(fun _ ->
         (* A burst of frames is drawn once. *)
         List.iter (fun answer -> step (App_screen.answer !app answer)) (Mailbox.take_all answers);
         draw ();
         true)
       (GMain.Io.channel_of_descr (Mailbox.wake_fd answers)));
  ignore
    (GMain.Timeout.add ~ms:Stall_watch.beat_interval_ms ~callback:(fun () ->
         Stall_watch.beat stall ~now:(Mtime_clock.now ());
         true));
  ignore
    (window.window#connect#destroy ~callback:(fun () ->
         Stall_watch.stop stall;
         Mailbox.push commands Worker.Quit;
         GMain.quit ()));
  apply (!app, first);
  window.window#show ();
  GMain.main ();
  (* WORKAROUND: a name lookup runs in a systhread that Eio cannot cancel
     (eio_posix's getaddrinfo goes through Eio_unix.run_in_systhread), so
     Quit can wait for the resolver's own timeout with no window shown. Each
     record is on disk before its POST, so the app ends without the worker
     after quit_wait. Root fix: a lookup Eio can cancel. *)
  let waited = Mtime_clock.counter () in
  let rec wait () =
    if Atomic.get worker_done then Domain.join worker
    else if Mtime.Span.compare (Mtime_clock.count waited) quit_wait > 0 then
      prerr_endline "masc-desktop: the worker did not stop in time (a name lookup Eio cannot cancel); ending without it"
    else begin
      Unix.sleepf quit_poll_s;
      wait ()
    end
  in
  wait ()
