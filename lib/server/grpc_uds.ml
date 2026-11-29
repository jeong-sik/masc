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

(* A stale socket from a dead server must not block the fresh bind, but a
   live server's socket must. A socket file whose connect succeeds is live
   (raising EADDRINUSE so [with_listener] maps it to Address_in_use); a
   refused one — or any non-socket file at the path — is stale and removed. *)
let is_live path =
  try
    let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
      Unix.connect fd (Unix.ADDR_UNIX path);
      true)
  with _ -> false

let clear_stale ~path =
  match Sys.file_exists path with
  | false -> ()
  | true ->
    (match Unix.file_kind (Unix.lstat path) with
    | Unix.S_SOCK ->
      if is_live path then raise (Unix.Unix_error (Unix.EADDRINUSE, "bind", path))
      else Sys.remove path
    | _ -> Sys.remove path)

let bind ~sw ~net ~path =
  ensure_parent ~path;
  clear_stale ~path;
  (* Eio does not unlink the socket file; do it when the scope ends so a
     later server does not inherit a stale path. *)
  let socket = Eio.Net.listen net ~sw ~backlog:128 (`Unix_domain path) in
  Unix.chmod path 0o600;
  Eio.Switch.on_release sw (fun () -> Sys.remove path);
  socket

let serve ?authorize_request ~env ~base_path server =
  let path = path ~base_path in
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Server_grpc_listener.with_listener
    ~listen:(fun ~sw -> bind ~sw ~net ~path)
    ~serve:(fun ~sw socket ->
      Server_grpc_listener.serve_socket ?authorize_request ~sw ~clock ~socket server)
