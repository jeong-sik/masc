type error = string

type taken =
  | Taken
  | Held_by_another

type owner =
  { pid : int
  ; socket : string
  }

let file_mode = 0o600

let guarded path run =
  match run () with
  | result -> result
  | exception Unix.Unix_error (code, call, _) ->
    Error (Printf.sprintf "%s %s: %s" call path (Unix.error_message code))

let open_file path =
  Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] file_mode

let with_file path run =
  guarded path (fun () ->
    let descriptor = open_file path in
    Fun.protect ~finally:(fun () -> Unix.close descriptor) (fun () -> run descriptor))

let record_socket ~path ~socket =
  with_file path (fun descriptor ->
    Unix.ftruncate descriptor 0;
    let written = Unix.write_substring descriptor socket 0 (String.length socket) in
    if written = String.length socket
    then Ok ()
    else Error (Printf.sprintf "write %s: %d of %d bytes" path written (String.length socket)))

(* The descriptor stays open on purpose: closing it would drop the lock. *)
let take ~path =
  guarded path (fun () ->
    let descriptor = open_file path in
    match Unix.lockf descriptor Unix.F_TLOCK 0 with
    | () -> Ok Taken
    | exception Unix.Unix_error ((Unix.EACCES | Unix.EAGAIN), _, _) ->
      Unix.close descriptor;
      Ok Held_by_another)

let read_socket path = In_channel.with_open_bin path In_channel.input_all

let recorded_socket ~path =
  with_file path (fun (_ : Unix.file_descr) ->
    match read_socket path with
    | "" -> Ok None
    | socket -> Ok (Some socket))

let nobody_or_error path = function
  | Owner_process_identity.No_owner -> Ok None
  | Owner_process_identity.Owner_changed | Owner_process_identity.Unsupported
  | Owner_process_identity.Unavailable | Owner_process_identity.Closed ->
    Error (Printf.sprintf "the kernel did not say who holds %s" path)

let owner ~path =
  with_file path (fun descriptor ->
    match Owner_process_identity.lease_holder ~lease_fd:descriptor with
    | Error error -> nobody_or_error path error
    | Ok pid ->
      Ok (Some { pid; socket = read_socket path }))

let ask_holder_to_end ~path =
  with_file path (fun descriptor ->
    match Owner_process_identity.capture ~lease_fd:descriptor with
    | Error error -> Result.map ignore (nobody_or_error path error)
    | Ok holder ->
      let asked = Owner_process_identity.request_termination holder in
      Owner_process_identity.close holder;
      (match asked with
       | Ok () -> Ok ()
       | Error error -> Result.map ignore (nobody_or_error path error)))

let await_free ~path =
  with_file path (fun descriptor ->
    Unix.lockf descriptor Unix.F_LOCK 0;
    Ok ())
