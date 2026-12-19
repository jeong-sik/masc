module Hook = Codex_walk_hook

type asked =
  { question : Hook.question
  ; reply : Hook.reply
  }

type session =
  { answer : Hook.question -> Hook.reply
  ; mutable heard : asked list (* newest first *)
  }

type t =
  { socket : string
  ; lock : Mutex.t
  ; sessions : (string, session) Hashtbl.t
  ; mutable strays : int
  ; mutable unread : int
  }

let socket t = t.socket
let hook_command t ~program = Hook.command ~program ~socket:t.socket

let open_session t ~session_id ~answer =
  Mutex.protect t.lock (fun () ->
    if Hashtbl.mem t.sessions session_id
    then Error (Printf.sprintf "the walk hook desk already has session %s open" session_id)
    else (
      Hashtbl.replace t.sessions session_id { answer; heard = [] };
      Ok ()))
;;

let heard_of = function
  | Some session -> List.rev session.heard
  | None -> []
;;

let asked t ~session_id =
  Mutex.protect t.lock (fun () -> heard_of (Hashtbl.find_opt t.sessions session_id))
;;

let close_session t ~session_id =
  Mutex.protect t.lock (fun () ->
    let heard = heard_of (Hashtbl.find_opt t.sessions session_id) in
    Hashtbl.remove t.sessions session_id;
    heard)
;;

let strays t = Mutex.protect t.lock (fun () -> t.strays)
let unread t = Mutex.protect t.lock (fun () -> t.unread)

(* Looking the session up, answering and keeping the answer are one step:
   a session closed meanwhile is either asked and holds the answer, or was
   not asked. *)
let answer t (question : Hook.question) =
  Mutex.protect t.lock (fun () ->
    match Hashtbl.find_opt t.sessions question.session_id with
    | None ->
      t.strays <- t.strays + 1;
      Hook.Deny
    | Some session ->
      let reply = session.answer question in
      session.heard <- { question; reply } :: session.heard;
      reply)
;;

let refuse_unread t =
  Mutex.protect t.lock (fun () -> t.unread <- t.unread + 1);
  Hook.Deny
;;

(* A question is three short strings. A line past this is not one. *)
let question_bound_bytes = 65536

let serve t flow =
  let reader = Eio.Buf_read.of_flow flow ~max_size:question_bound_bytes in
  let reply =
    match Eio.Buf_read.line reader with
    | line ->
      (match Hook.question_of_text line with
       | Some question -> answer t question
       | None -> refuse_unread t)
    | exception (End_of_file | Eio.Buf_read.Buffer_limit_exceeded) -> refuse_unread t
  in
  Eio.Flow.copy_string (Hook.reply_to_line reply ^ "\n") flow
;;

let socket_name = "desk.sock"

(* A socket address holds 104 bytes on macOS and 108 on Linux, the ending
   zero included. *)
let socket_path_limit_bytes = 103

(* Connections the kernel holds while the desk accepts the one before. *)
let listen_backlog = 64
let directory_label = "walk hook desk directory"

let private_directory directory =
  if Filename.is_relative directory
  then Error (Printf.sprintf "%s %s is not an absolute path" directory_label directory)
  else (
    match
      Resource_requirement.lstat
        ~label:directory_label
        Resource_requirement.private_directory
        directory
    with
    | Ok (_ : Unix.stats) -> Ok ()
    | Error _ as refused -> refused
    | exception Unix.Unix_error (error, call, _) ->
      Error
        (Printf.sprintf "%s %s: %s: %s" directory_label directory call (Unix.error_message error)))
;;

(* The desk binds the socket itself. [Eio.Net.listen] removes the path when
   its switch ends even when its bind failed, and that would take away a
   socket this desk did not make: a second desk started on the directory of
   a first. Here a path that is taken fails the bind and is left alone. *)
let listen ~sw socket =
  let refused error call =
    Error
      (Printf.sprintf
         "the walk hook desk could not listen on %s: %s: %s"
         socket
         call
         (Unix.error_message error))
  in
  let close fd =
    match Unix.close fd with
    | () -> ()
    | exception Unix.Unix_error (_, _, _) -> ()
  in
  (* Raises for a switch that has ended, before anything is made. *)
  Eio.Switch.check sw;
  match Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 with
  | exception Unix.Unix_error (error, call, _) -> refused error call
  | fd ->
    (match Unix.bind fd (Unix.ADDR_UNIX socket) with
     | exception Unix.Unix_error (error, call, _) ->
       close fd;
       refused error call
     | () ->
       (* From here the file at [socket] is this desk's to remove. *)
       let remove () =
         match Unix.unlink socket with
         | () -> ()
         | exception Unix.Unix_error (_, _, _) -> ()
       in
       (match Unix.listen fd listen_backlog with
        | exception Unix.Unix_error (error, call, _) ->
          remove ();
          close fd;
          refused error call
        | () ->
          Eio.Switch.on_release sw remove;
          Ok (Eio_unix.Net.import_socket_listening ~sw ~close_unix:true fd)))
;;

let start ~sw ~directory =
  let ( let* ) = Result.bind in
  let* () = private_directory directory in
  let socket = Filename.concat directory socket_name in
  let* () =
    if String.length socket > socket_path_limit_bytes
    then
      Error
        (Printf.sprintf
           "the walk hook desk socket path %s is %d bytes; a socket path holds %d"
           socket
           (String.length socket)
           socket_path_limit_bytes)
    else Ok ()
  in
  let* listening = listen ~sw socket in
  let t =
    { socket; lock = Mutex.create (); sessions = Hashtbl.create 8; strays = 0; unread = 0 }
  in
  let on_error failed =
    Log.Runtime_agent.warn
      "walk hook desk: a connection ended with %s"
      (Printexc.to_string failed)
  in
  let rec accept () =
    Eio.Net.accept_fork ~sw listening ~on_error (fun flow _address -> serve t flow);
    accept ()
  in
  Eio.Fiber.fork_daemon ~sw accept;
  Ok t
;;
