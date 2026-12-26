type error =
  { path : string
  ; call : string
  ; cause : Unix.error
  }

let error_to_string { path; call; cause } =
  Printf.sprintf "%s %s: %s" call path (Unix.error_message cause)
;;

type t = Unix.file_descr

type taken =
  | Taken of t
  | Held_by_another

type received =
  | Received of t
  | Not_the_lease

let file_mode = 0o600

let guarded path run =
  match run () with
  | value -> Ok value
  | exception Unix.Unix_error (cause, call, _) -> Error { path; call; cause }
;;

let closing_on_failure descriptor run =
  match run () with
  | value -> value
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Unix.close descriptor;
    Printexc.raise_with_backtrace exn backtrace
;;

let lock descriptor =
  closing_on_failure descriptor (fun () ->
    if Storage_file_lock.try_lock descriptor Exclusive
    then Taken descriptor
    else (
      Unix.close descriptor;
      Held_by_another))
;;

let take ~path =
  guarded path (fun () ->
    lock (Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] file_mode))
;;

let descriptor lease = lease
let drop = Unix.close

let is_held ~path =
  guarded path (fun () ->
    match Unix.openfile path [ Unix.O_RDWR; Unix.O_CLOEXEC ] file_mode with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
    | descriptor ->
      (match lock descriptor with
       | Held_by_another -> true
       | Taken lease ->
         drop lease;
         false))
;;

let same_file (one : Unix.stats) (other : Unix.stats) =
  one.st_dev = other.st_dev && one.st_ino = other.st_ino
;;

let names_file path descriptor =
  match Unix.stat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> false
  | at_path -> same_file at_path (Unix.fstat descriptor)
;;

let is_at lease ~path = guarded path (fun () -> names_file path lease)

(* The lock came with the descriptor, so taking it again finds it held by the
   same open file. A descriptor somebody else's lock is on is refused. *)
let receive ~path given =
  guarded path (fun () ->
    let descriptor = Unix.dup ~cloexec:true given in
    let ours =
      closing_on_failure descriptor (fun () ->
        names_file path descriptor && Storage_file_lock.try_lock descriptor Exclusive)
    in
    if ours
    then Received descriptor
    else (
      Unix.close descriptor;
      Not_the_lease))
;;
