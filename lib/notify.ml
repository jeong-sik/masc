(** macOS notices for the operator of the server's host, posted through
    terminal-notifier or, without it, osascript. See notify.mli. *)

(* A post returns in well under a second: three terminal-notifier posts
   measured on this machine on 2026-09-14 took 0.38 s, 0.38 s and 0.45 s. The
   slow failure is a notifier that never returns, blocked on a permission
   dialog or started where no window session can show it. Notices are posted
   in order, each after the one before it returned, so without a bound that
   one would hold every later notice. A spent budget is logged as the failed
   notice it is. *)
let notifier_timeout_sec = 10.

(* The one process this module starts. Anything but a clean exit is a log
   line: a desktop notice that did not post has no other consequence.

   Standard input is empty and closed: terminal-notifier reads it to the end
   when it is started without a message, as a removal is, and would otherwise
   wait on whatever the server inherited. *)
let run_notifier argv =
  let command () = String.concat " " argv in
  (try
     let status, _output =
       Process_eio.run_argv_with_stdin_and_status ~timeout_sec:notifier_timeout_sec
         ~stdin_content:"" argv
     in
     match Process_eio.exit_reason_of_status status with
     | Process_eio.Completed 0 -> ()
     | Process_eio.Timed_out ->
       Log.Misc.warn
         "notify command did not return within %.0fs and was stopped: %s"
         notifier_timeout_sec (command ())
     | Process_eio.Completed code ->
       Log.Misc.warn "notify command exited %d: %s" code (command ())
     | Process_eio.Signaled signal ->
       Log.Misc.warn "notify command was killed by signal %d: %s" signal (command ())
     | Process_eio.Stopped signal ->
       Log.Misc.warn "notify command was stopped by signal %d: %s" signal (command ())
   with
   | Eio.Cancel.Cancelled _ as e -> raise e
   | exn -> Log.Misc.error "notify command failed to run: %s" (Printexc.to_string exn))

type notifier =
  | Terminal_notifier
  | Osascript

(* Both programs exist only on macOS, so finding one is the platform check
   as well; a host with neither posts nothing and starts no process. The
   lookup is a PATH scan, not a spawned [which]: a probe that runs a program
   to ask whether a program can run puts a second unbounded process in front
   of the notice for an answer the scan already gives. *)
let available_notifier () =
  if Executable_path.command_available "terminal-notifier" then Some Terminal_notifier
  else if Executable_path.command_available "osascript" then Some Osascript
  else None

(** Remove control characters from text passed as an argv value without quoting:
    argv values stay outside AppleScript source and must arrive unchanged. A NUL
    in one would keep the notifier from starting at all. *)
let sanitize_notification_text s =
  let buf = Buffer.create (String.length s) in
  String.iter (fun c ->
    match c with
    | '\n' | '\r' -> Buffer.add_char buf ' '
    | c when Char.code c < 0x20 -> Buffer.add_char buf ' '
    | _ -> Buffer.add_char buf c
  ) s;
  Buffer.contents buf

(* The dashboard screen a click opens. The base URL is absent only in a
   process that serves no HTTP: a server writes the address it binds when the
   operator configured none (Server_bootstrap_http). *)
let dashboard_url screen =
  Option.map
    (fun base_url -> base_url.Public_base_url.text ^ Dashboard_link.path screen)
    (Env_config_core.masc_http_base_url_opt ())

(* terminal-notifier reads its options as macOS user defaults, which parse a
   value starting with a bracket, a brace or a quote as a property list and
   drop what does not parse. It takes one leading backslash off every value,
   so a value that starts with one arrives as written. *)
let literal text = "\\" ^ sanitize_notification_text text

(** Post through terminal-notifier (preferred). A later post with the same
    [group] replaces this one, and a click opens [open_url]. *)
let send_via_terminal_notifier ~group ~open_url ~title ~subtitle ~message ~sound =
  let argv =
    ["terminal-notifier";
     "-title"; literal title;
     "-subtitle"; literal subtitle;
     "-message"; literal message;
     "-group"; group]
    @ (match open_url with Some url -> ["-open"; url] | None -> [])
    @ (if sound then ["-sound"; "default"] else [])
  in
  run_notifier argv

(** Post through osascript (fallback). Its notices take no click action. *)
let send_via_osascript ~title ~subtitle ~message =
  let script =
    "on run argv\n\
    \  display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv)\n\
     end run"
  in
  run_notifier
    [ "osascript"
    ; "-e"
    ; script
    ; "--"
    ; sanitize_notification_text message
    ; sanitize_notification_text title
    ; sanitize_notification_text subtitle
    ]

let title = "MASC"

let notify_operator ~group ~screen ~subtitle ~message ~sound =
  match available_notifier () with
  | None -> ()
  | Some Terminal_notifier ->
    send_via_terminal_notifier ~group ~open_url:(dashboard_url screen) ~title
      ~subtitle ~message ~sound
  | Some Osascript -> send_via_osascript ~title ~subtitle ~message

let withdraw_operator_notice ~group =
  match available_notifier () with
  | Some Terminal_notifier -> run_notifier ["terminal-notifier"; "-remove"; group]
  | Some Osascript | None -> ()
