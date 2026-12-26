(* Darwin's sun_path holds 104 bytes and Linux's 108, the final NUL included. *)
let longest_path_bytes = 103

let remove_link link =
  Unix.unlink link;
  Unix.rmdir (Filename.dirname link)
;;

let with_short_path path run =
  if String.length path <= longest_path_bytes
  then run path
  else (
    let link = Filename.concat (Filename.temp_dir "masc" "") "l" in
    Unix.symlink (Filename.dirname path) link;
    Fun.protect
      ~finally:(fun () -> remove_link link)
      (fun () -> run (Filename.concat link (Filename.basename path))))
;;

let remove ~path =
  match Unix.unlink path with
  | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ()
;;

(* A connection waits here while the process has not accepted it yet: the one of
   a server that has gone, and the one of the server after it. *)
let waiting_connections = 8

let listen ~path =
  remove ~path;
  let socket = Unix.socket ~cloexec:true PF_UNIX SOCK_STREAM 0 in
  match
    with_short_path path (fun path -> Unix.bind socket (ADDR_UNIX path));
    Unix.listen socket waiting_connections
  with
  | () -> socket
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Unix.close socket;
    Printexc.raise_with_backtrace exn backtrace
;;

let connect ~sw ~net ~path = with_short_path path (fun path -> Eio.Net.connect ~sw net (`Unix path))
