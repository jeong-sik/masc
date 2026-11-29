(** gRPC workspace service over a unix-domain socket. *)

let path ~base_path = Filename.concat (Filename.concat base_path ".masc") "grpc.sock"

let ensure_parent ~path =
  let parent = Filename.dirname path in
  if Sys.file_exists parent then (
    if Sys.is_directory parent then ()
    else failwith (Printf.sprintf "gRPC UDS parent %S is not a directory" parent))
  else (
    Unix.mkdir parent 0o700;
    Unix.chmod parent 0o700)

(* Whether the socket file at [path] is stale, to be removed and retried.
   Only ever consulted AFTER the kernel refused our bind with EADDRINUSE,
   so a live listener is never unlinked: the failure proves the file is
   occupied; the probe then decides. A non-socket file is stale by nature.
   A connect that succeeds means live. A refused connect (ECONNREFUSED —
   the Linux/macOS signal for a dead AF_UNIX listener) means stale. Any
   other probe outcome is unknown and fails closed (treated as live) rather
   than risking unlinking a live socket. *)
let is_stale ~sw ~env ~path =
  let is_socket = (Unix.lstat path).Unix.st_kind = Unix.S_SOCK in
  if not is_socket
  then true
  else
    (match Eio.Net.connect (Eio.Stdenv.net env) ~sw (`Unix path) with
    | _flow ->
      (* The listener answered: live. Leave its file alone. *)
      false
    | exception
        (Unix.Unix_error (Unix.ECONNREFUSED, _, _)
        | Eio.Io (Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, _, _)), _)) ->
      (* Nobody is listening: the file is a leftover from a dead server. *)
      true
    | exception _ -> false)

let bind ~sw ~(env : Eio_unix.Stdenv.base) ~path =
  ensure_parent ~path;
  (* Eio removes the unix socket file when the socket closes. *)
  let try_listen () =
    Eio.Net.listen (Eio.Stdenv.net env) ~sw ~backlog:128 (`Unix path)
  in
  let socket =
    match
      (try Some (try_listen ())
       with Unix.Unix_error (Unix.EADDRINUSE, _, _) -> None)
    with
    | Some socket -> socket
    | None ->
      (* The kernel refused the bind, so the file is occupied. Only unlink a
         file proven stale; a live listener keeps its path. *)
      if is_stale ~sw ~env ~path then (
        Sys.remove path;
        try_listen ())
      else raise (Unix.Unix_error (Unix.EADDRINUSE, "bind", path))
  in
  Unix.chmod path 0o600;
  socket

let serve ?authorize_request ~env ~base_path server =
  let path = path ~base_path in
  let clock = Eio.Stdenv.clock env in
  Server_grpc_listener.with_listener
    ~listen:(fun ~sw -> bind ~sw ~env ~path)
    ~serve:(fun ~sw socket ->
      Server_grpc_listener.serve_socket ?authorize_request ~sw ~clock ~socket server)