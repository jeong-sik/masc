(* The walk hook and the desk it asks
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.3): what the
   hook reads, what a desk answers a thread it has open and one it has not,
   what it keeps, and which directory it takes.

   The hook's own side runs here as the function the hook program calls,
   over a real socket. That Codex starts it and obeys its exit status
   is measured against a real Codex (test/codex_asks_first). *)
open Alcotest

module Hook = Codex_walk_hook
module Desk = Runtime_codex_walk_hook_desk

let reply : Hook.reply testable =
  testable
    (fun formatter reply -> Format.pp_print_string formatter (Hook.reply_to_line reply))
    ( = )
;;

let asked_line ({ question; reply } : Desk.asked) =
  Printf.sprintf "%s %s" (Hook.question_to_line question) (Hook.reply_to_line reply)
;;

(* {1 What the hook reads and writes} *)

(* The members codex-cli 0.179.0 writes on a pre-tool hook's input. *)
let hook_input =
  {|{"session_id":"thread-1","turn_id":"turn-1","tool_name":"masc_lookup","tool_input":{"q":"x"},"tool_use_id":"call-1","cwd":"/work","model":"gpt-fixture"}|}
;;

let test_question_is_read_from_hook_input () =
  check
    (option string)
    "the three members the hook passes on"
    (Some {|{"session_id":"thread-1","tool_use_id":"call-1","tool_name":"masc_lookup"}|})
    (Option.map Hook.question_to_line (Hook.question_of_text hook_input));
  List.iter
    (fun (what, text) ->
       check bool what true (Option.is_none (Hook.question_of_text text)))
    [ "not JSON", "not json"
    ; "not an object", {|["thread-1","call-1","masc_lookup"]|}
    ; "no tool name", {|{"session_id":"thread-1","tool_use_id":"call-1"}|}
    ; "a tool name that is no string", {|{"session_id":"thread-1","tool_use_id":"call-1","tool_name":7}|}
    ; "nothing", ""
    ]
;;

let test_reply_line_is_read_back () =
  List.iter
    (fun sent -> check (option reply) "a reply" (Some sent) (Hook.reply_of_text (Hook.reply_to_line sent)))
    [ Hook.Allow; Hook.Deny ];
  List.iter
    (fun (what, text) -> check (option reply) what None (Hook.reply_of_text text))
    [ "another word", {|{"reply":"maybe"}|}
    ; "a bare word", "allow"
    ; "a second member", {|{"reply":"allow","more":1}|}
    ; "nothing", ""
    ]
;;

let test_command_names_the_program_and_the_socket () =
  check
    string
    "quoted for a shell"
    "'/opt/masc bin/masc-codex-walk-hook' '/tmp/desk dir/desk.sock'"
    (Hook.command ~program:"/opt/masc bin/masc-codex-walk-hook" ~socket:"/tmp/desk dir/desk.sock")
;;

(* {1 The desk} *)

let with_directory ?(perms = 0o700) f =
  let directory = Filename.temp_dir "masc-desk-" "" in
  (* Set here, so that the process's umask has no say. *)
  Unix.chmod directory perms;
  let finally () =
    match
      Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
      Sys.rmdir directory
    with
    | () -> ()
    | exception Sys_error detail -> prerr_endline ("could not remove " ^ directory ^ ": " ^ detail)
  in
  Fun.protect ~finally (fun () -> f directory)
;;

let with_desk f =
  with_directory (fun directory ->
    Eio_main.run (fun _env ->
      Eio.Switch.run (fun sw ->
        match Desk.start ~sw ~directory with
        | Error detail -> fail ("the desk did not start: " ^ detail)
        | Ok desk -> f desk)))
;;

(* The hook's side blocks, so it runs off the desk's own thread. *)
let ask desk question =
  Eio_unix.run_in_systhread (fun () -> Hook.ask ~socket:(Desk.socket desk) question)
;;

let question ?(session_id = "thread-1") ~tool_use_id tool_name : Hook.question =
  { session_id; tool_use_id; tool_name }
;;

let admits_lookup (question : Hook.question) =
  if String.equal question.tool_name "masc_lookup" then Hook.Allow else Hook.Deny
;;

let opened desk ~session_id =
  match Desk.open_session desk ~session_id ~answer:admits_lookup with
  | Ok () -> ()
  | Error detail -> fail detail
;;

let test_an_open_thread_gets_its_answer () =
  with_desk (fun desk ->
    opened desk ~session_id:"thread-1";
    check
      (result reply string)
      "the tool the thread holds"
      (Ok Hook.Allow)
      (ask desk (question ~tool_use_id:"call-1" "masc_lookup"));
    check
      (result reply string)
      "another tool"
      (Ok Hook.Deny)
      (ask desk (question ~tool_use_id:"call-2" "shell"));
    let kept =
      [ {|{"session_id":"thread-1","tool_use_id":"call-1","tool_name":"masc_lookup"} {"reply":"allow"}|}
      ; {|{"session_id":"thread-1","tool_use_id":"call-2","tool_name":"shell"} {"reply":"deny"}|}
      ]
    in
    check (list string) "kept while open, oldest first" kept
      (List.map asked_line (Desk.asked desk ~session_id:"thread-1"));
    check (list string) "handed over on closing" kept
      (List.map asked_line (Desk.close_session desk ~session_id:"thread-1"));
    check int "nothing strayed" 0 (Desk.strays desk))
;;

let test_a_thread_nobody_opened_is_refused () =
  with_desk (fun desk ->
    opened desk ~session_id:"thread-1";
    check
      (result reply string)
      "a thread that was never opened"
      (Ok Hook.Deny)
      (ask desk (question ~session_id:"thread-2" ~tool_use_id:"call-1" "masc_lookup"));
    let (_ : Desk.asked list) = Desk.close_session desk ~session_id:"thread-1" in
    check
      (result reply string)
      "a thread that was closed"
      (Ok Hook.Deny)
      (ask desk (question ~tool_use_id:"call-2" "masc_lookup"));
    check int "both are counted" 2 (Desk.strays desk);
    check int "the closed thread holds nothing" 0
      (List.length (Desk.asked desk ~session_id:"thread-1")))
;;

let test_a_thread_is_opened_once () =
  with_desk (fun desk ->
    opened desk ~session_id:"thread-1";
    check bool "a second opening is refused" true
      (Result.is_error (Desk.open_session desk ~session_id:"thread-1" ~answer:admits_lookup));
    let (_ : Desk.asked list) = Desk.close_session desk ~session_id:"thread-1" in
    opened desk ~session_id:"thread-1")
;;

(* What a connection that is not the hook could send. *)
let send_raw desk text =
  Eio_unix.run_in_systhread (fun () ->
    let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    Fun.protect
      ~finally:(fun () -> Unix.close fd)
      (fun () ->
         Unix.connect fd (Unix.ADDR_UNIX (Desk.socket desk));
         let bytes = Bytes.of_string text in
         let (_ : int) = Unix.write fd bytes 0 (Bytes.length bytes) in
         (* The end of what is sent, for a desk still waiting for a line. A
            desk that has answered a line has closed already, and on macOS
            the call then fails with ENOTCONN. *)
         (match Unix.shutdown fd Unix.SHUTDOWN_SEND with
          | () -> ()
          | exception Unix.Unix_error (Unix.ENOTCONN, _, _) -> ());
         let answer = Bytes.create 256 in
         let count = Unix.read fd answer 0 (Bytes.length answer) in
         String.trim (Bytes.sub_string answer 0 count)))
;;

let test_what_is_no_question_is_refused () =
  with_desk (fun desk ->
    opened desk ~session_id:"thread-1";
    check string "a line that is no question" {|{"reply":"deny"}|} (send_raw desk "let me in\n");
    check string "no line at all" {|{"reply":"deny"}|} (send_raw desk "");
    check int "both are counted" 2 (Desk.unread desk);
    check int "the open thread was not asked" 0
      (List.length (Desk.asked desk ~session_id:"thread-1")))
;;

let test_no_desk_is_an_error_to_the_hook () =
  with_directory (fun directory ->
    check bool "nothing listens there" true
      (Result.is_error
         (Hook.ask
            ~socket:(Filename.concat directory "desk.sock")
            (question ~tool_use_id:"call-1" "masc_lookup"))))
;;

let start_refused ~directory =
  Eio_main.run (fun _env ->
    Eio.Switch.run (fun sw -> Result.is_error (Desk.start ~sw ~directory)))
;;

let test_the_directory_is_private_and_short () =
  with_directory ~perms:0o755 (fun directory ->
    check bool "a directory others can enter" true (start_refused ~directory));
  with_directory (fun directory ->
    let long = Filename.concat directory (String.make 100 'd') in
    Unix.mkdir long 0o700;
    let refused = start_refused ~directory:long in
    Unix.rmdir long;
    check bool "a path no socket address holds" true refused);
  check bool "a relative path" true (start_refused ~directory:"desk");
  with_directory (fun directory ->
    check bool "a directory that is not there" true
      (start_refused ~directory:(Filename.concat directory "absent")))
;;

(* A second desk on the directory of a first: it does not start, and its
   switch ending takes nothing from the first. *)
let test_a_taken_socket_is_left_alone () =
  with_desk (fun first ->
    opened first ~session_id:"thread-1";
    Eio.Switch.run (fun second ->
      check bool "a second desk on the same directory" true
        (Result.is_error (Desk.start ~sw:second ~directory:(Filename.dirname (Desk.socket first)))));
    check
      (result reply string)
      "the first desk still answers"
      (Ok Hook.Allow)
      (ask first (question ~tool_use_id:"call-1" "masc_lookup")))
;;

let () =
  run
    "Runtime_codex_walk_hook_desk"
    [ ( "hook"
      , [ test_case "a question is read from the hook's input" `Quick
            test_question_is_read_from_hook_input
        ; test_case "a reply line is read back" `Quick test_reply_line_is_read_back
        ; test_case "the command names the program and the socket" `Quick
            test_command_names_the_program_and_the_socket
        ; test_case "no desk is an error to the hook" `Quick
            test_no_desk_is_an_error_to_the_hook
        ] )
    ; ( "desk"
      , [ test_case "an open thread gets its answer" `Quick test_an_open_thread_gets_its_answer
        ; test_case "a thread nobody opened is refused" `Quick
            test_a_thread_nobody_opened_is_refused
        ; test_case "a thread is opened once" `Quick test_a_thread_is_opened_once
        ; test_case "what is no question is refused" `Quick test_what_is_no_question_is_refused
        ; test_case "the directory is private and short" `Quick
            test_the_directory_is_private_and_short
        ; test_case "a taken socket is left alone" `Quick test_a_taken_socket_is_left_alone
        ] )
    ]
;;
