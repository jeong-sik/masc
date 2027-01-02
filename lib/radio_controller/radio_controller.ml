module Deadline = Monotonic_deadline
module Errno = System_error_class
module Flow = Eio.Flow
module Time = Eio.Time

open Result.Syntax

let private_entry kind (info : Eio.File.Stat.t) =
  info.kind = kind && Int64.equal info.uid (Int64.of_int (Unix.geteuid ()))
  && info.perm land 0o077 = 0

let identity (info : Eio.File.Stat.t) = info.dev, info.ino

let endpoint fs path =
  let stat name = Eio.Path.stat ~follow:false Eio.Path.(fs / name) in
  (* The service owns both entries. On reboot even its runtime directory
     can be absent until the supervisor starts it. Never create either. *)
  try
    let directory = stat (Filename.dirname path) in
    if not (private_entry `Directory directory) then
      Error "The radio socket needs a private directory owned by this user"
    else
      let socket = stat path in
      if private_entry `Socket socket then Ok (Some (identity directory, identity socket))
      else Error "The radio endpoint must be a private Unix socket owned by this user"
  with
  | (Eio.Io _ | Unix.Unix_error _) as exn
    when Errno.errno_of_exn exn = Some Errno.Enoent -> Ok None

let startup_error exn =
  let error = Errno.errno_of_exn exn in
  error = Some Errno.Enoent || error = Some Errno.Econnrefused

let greet socket greeting =
  Flow.copy_string greeting socket;
  (* Read exactly the echo. The first reply may already be on this stream. *)
  let echo = Cstruct.create (String.length greeting) in
  match Flow.read_exact socket echo with
  | () when String.equal greeting (Cstruct.to_string echo) -> Ok (Some socket)
  | () -> Error "The station does not match this radio controller"
  | exception End_of_file ->
    Error "The station closed during the radio handshake. Check that it runs from this package and has a free controller slot."

let connect ~sw env path greeting =
  let fs = Eio.Stdenv.fs env in
  let* before = endpoint fs path in
  match before with
  | None -> Ok None
  | Some _ ->
    (* Only connect itself can fail back to a retry. Once connected,
       even a failed greeting may have reached the station. *)
    match Eio.Net.connect ~sw (Eio.Stdenv.net env) (`Unix path) with
    | exception ((Eio.Io _ | Unix.Unix_error _) as exn) when startup_error exn -> Ok None
    | socket ->
      let* after = endpoint fs path in
      if before <> after then Error "The radio endpoint changed during connection"
      else greet socket greeting

(* Stdio belongs to the caller. Changing O_NONBLOCK affects every inherited
   copy of the file description. Eio waits for writability on blocking
   pipes, so keep each write within POSIX's minimum PIPE_BUF guarantee. *)
let replies socket stdout =
  let posix_pipe_buf = 512 in
  let buffer = Cstruct.create posix_pipe_buf in
  let rec receive () =
    match Flow.single_read socket buffer with
    | count ->
      Flow.write stdout [Cstruct.sub buffer 0 count];
      receive ()
    | exception End_of_file -> () in
  receive ()

let relay env socket =
  let requests () =
    Flow.copy (Eio.Stdenv.stdin env) socket;
    Flow.shutdown socket `Send;
    (* No more requests, but the station may still be preparing replies.
       Station EOF or an error on either stream ends both fibers. *)
    Eio.Fiber.await_cancel () in
  Eio.Fiber.first (fun () -> replies socket (Eio.Stdenv.stdout env)) requests

type attempt = Retry | Finished

let session env ~socket_path ~greeting ~timeout ~retry =
  let clock = Eio.Stdenv.mono_clock env in
  let deadline = Deadline.after ~seconds:timeout in
  let expired = Error "The radio station handshake timed out" in
  let attempt sw =
    let remaining = Deadline.remaining_seconds deadline in
    if remaining <= 0. then expired
    else
      let allowance = Time.Timeout.seconds clock remaining in
      match Time.Timeout.run_exn allowance (fun () -> connect ~sw env socket_path greeting) with
      | exception Time.Timeout -> expired
      | Error _ as error -> error
      | Ok None -> Ok Retry
      | Ok (Some socket) ->
        if Deadline.passed deadline then expired
        else (relay env socket; Ok Finished) in
  let rec start () =
    (* Drop every refused socket before waiting for the next attempt. *)
    let* outcome = Eio.Switch.run attempt in
    match outcome with
    | Finished -> Ok ()
    | Retry ->
      Time.Mono.sleep clock (min retry (Deadline.remaining_seconds deadline));
      start () in
  start ()

let run env ~socket_path ~greeting ~timeout ~retry =
  let positive seconds = Float.is_finite seconds && seconds > 0. in
  if Filename.is_relative socket_path || String.contains socket_path '\000' then
    Error "The radio station socket needs an absolute path"
  else if String.equal greeting "" then Error "The radio controller needs a greeting"
  else if not (positive timeout && positive retry) then Error "Invalid radio handshake timing"
  else
    try session env ~socket_path ~greeting ~timeout ~retry with
    | Eio.Io _ as exn -> Error (Format.asprintf "%a" Eio.Exn.pp exn)
    | Unix.Unix_error (error, operation, _) ->
      Error (Printf.sprintf "%s: %s" operation (Unix.error_message error))
