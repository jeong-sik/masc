module Owner = Unix_foreground_process

type stage =
  { program : string
  ; arguments : string list
  ; env : string array
  ; cwd : string option
  ; input : string option
  }

type completion =
  | Finished of Unix.process_status list
  | Timed_out of Timeout_origin.t

type capture =
  { completion : completion
  ; stdout : Exec_buffer.t
  ; stderr : string
  }

type failure =
  | Not_started of exn
  | After_start of { during_spawn : string option; cause : exn; stderr : string }

(* A later allocation may reuse the same fd number. Its previous owner
   must forget it before closing, even if the close itself fails. *)
type handle = { fd : Unix.file_descr; mutable live : bool }

let close handle =
  if handle.live then (
    handle.live <- false;
    try Unix.close handle.fd with Unix.Unix_error _ -> ())
;;

type child = { owner : Owner.t; mutable status : Unix.process_status option }
type reader = { source : handle; into : Exec_buffer.t; producer : child }
type writer = { sink : handle; data : string; mutable offset : int; consumer : child }

external queued_bytes : Unix.file_descr -> int = "masc_foreground_queued_bytes"
external prepare_input : Unix.file_descr -> unit = "masc_foreground_prepare_input"
external write_input : Unix.file_descr -> string -> int -> int = "masc_foreground_write_input"
external wait_io : Unix.file_descr array -> Unix.file_descr array -> float -> unit
  = "masc_foreground_wait"

let rec read_once chunk limit ({ source; into; _ } as reader) =
  match Unix.read source.fd chunk 0 limit with
  | 0 -> close source; 0
  | count -> Exec_buffer.add_bytes into chunk 0 count; count
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> 0
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_once chunk limit reader
;;

let drain_remainder chunk reader =
  (* Drain only the bytes already queued at release. A descendant which
     left the group can keep writing indefinitely after the leader exits. *)
  if reader.source.live then (
    let rec drain remaining =
      if remaining > 0 then (
        let n = read_once chunk (min (Bytes.length chunk) remaining) reader in
        if n > 0 then drain (remaining - n))
    in
    Fun.protect ~finally:(fun () -> close reader.source) (fun () ->
      drain (queued_bytes reader.source.fd)))
;;

let write_once writer =
  let { sink; data; offset; _ } = writer in
  match write_input sink.fd data offset with
  | count ->
    writer.offset <- offset + count;
    if writer.offset = String.length data then close sink
  | exception Unix.Unix_error ((Unix.EINTR | Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> ()
  | exception Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) -> close sink
;;

let finish child =
  match child.status with
  | Some status -> status
  | None ->
    let status = Owner.terminate child.owner in
    child.status <- Some status;
    status
;;

(* Only a leader without an exit descriptor needs the historical poll
   interval. It can exit while descendants still hold every pipe end. *)
let poll_seconds = 0.05

let pump ~deadline children notifications readers writers =
  let chunk = Bytes.create Process_preview.chunk_size in
  let rec step () =
    let needs_poll = ref false and exits = ref [] in
    Array.iteri (fun i child ->
      if Option.is_none child.status then child.status <- Owner.poll child.owner;
      if Option.is_none child.status then
        match notifications.(i) with
        | None -> needs_poll := true
        | Some handle -> exits := handle.fd :: !exits) children;
    if not !needs_poll && List.is_empty !exits then
      Finished (Array.to_list (Array.map finish children))
    else if Option.exists Monotonic_deadline.passed deadline then (
      Array.iter (fun child -> ignore (finish child : Unix.process_status)) children;
      Timed_out Timeout_origin.Command)
    else (
      let inputs = List.filter_map (fun reader ->
        if Option.is_some reader.producer.status then drain_remainder chunk reader;
        if reader.source.live then Some reader.source.fd else None) readers in
      let outputs = List.filter_map (fun writer ->
        if Option.is_some writer.consumer.status then close writer.sink;
        if writer.sink.live then Some writer.sink.fd else None) writers in
      let wait =
        match !needs_poll, deadline with
        | false, None -> -1.0
        | false, Some limit -> Monotonic_deadline.remaining_seconds limit
        | true, None -> poll_seconds
        | true, Some limit -> Float.min poll_seconds (Monotonic_deadline.remaining_seconds limit)
      in
      wait_io (Array.of_list (List.rev_append !exits inputs)) (Array.of_list outputs) wait;
      (* Nonblocking transfers keep work per live stream bounded even
         when a continuous stream and a blocked writer share the pump. *)
      List.iter (fun reader ->
        if reader.source.live then ignore (read_once chunk (Bytes.length chunk) reader : int)) readers;
      List.iter (fun writer -> if writer.sink.live then write_once writer) writers;
      step ())
  in
  let completion = step () in
  List.iter (drain_remainder chunk) readers;
  completion
;;

let run ~deadline ~capture_stderr ~first ~rest =
  let stages = Array.of_list (first :: rest) in
  let count = Array.length stages in
  let children = Array.init count (fun _ -> { owner = Owner.create (); status = None }) in
  let handles = ref [] and readers = ref [] and writers = ref [] in
  let started = ref false and during_spawn = ref None in
  let track fd =
    let handle = { fd; live = true } in
    handles := handle :: !handles;
    handle
  in
  let pipe () =
    let r, w = Unix.pipe ~cloexec:true () in
    track r, track w
  in
  let capture producer into =
    let source, sink = pipe () in
    Unix.set_nonblock source.fd;
    readers := { source; into; producer } :: !readers;
    sink
  in
  let feed consumer data =
    let source, sink = pipe () in
    if String.equal data "" then close sink
    else (
      Unix.set_nonblock sink.fd;
      prepare_input sink.fd;
      writers := { sink; data; offset = 0; consumer } :: !writers);
    source
  in
  let stop_children () =
    let first_error = ref None in
    Array.iter (fun child ->
      try Owner.close child.owner with exn ->
        if Option.is_none !first_error then first_error := Some exn) children;
    Option.iter raise !first_error;
    (* A later spawn can fail after an earlier stage wrote diagnostics.
       Retain those bytes before closing its pipe. *)
    if !started && List.exists (fun reader -> reader.source.live) !readers then
      List.iter (drain_remainder (Bytes.create Process_preview.chunk_size)) !readers
  in
  let cleanup () =
    Fun.protect ~finally:(fun () -> List.iter close !handles) stop_children
  in
  let stdout = Process_preview.create () in
  let errors =
    if capture_stderr then Array.init count (fun _ -> Process_preview.create ()) else [||]
  in
  let stderr () = String.concat "" (Array.to_list (Array.map Exec_buffer.render errors)) in
  try
    Fun.protect ~finally:cleanup @@ fun () ->
    let links = Array.init (count - 1) (fun _ -> pipe ()) in
    let output = capture children.(count - 1) stdout in
    (* Reserve the complete topology before submitting any command. *)
    let endpoints = Array.mapi (fun i stage ->
      let input =
        match stage.input with
        | None when i > 0 -> fst links.(i - 1)
        | None -> feed children.(i) ""
        | Some data ->
          if i > 0 then close (fst links.(i - 1));
          feed children.(i) data
      in
      let out = if i = count - 1 then output else snd links.(i) in
      let err = if capture_stderr then Some (capture children.(i) errors.(i)) else None in
      input, out, err) stages in
    let rec launch i =
      if i = count then (
        (* Register before checking status so an exit in between cannot
           leave the pump waiting for a second notification. *)
        let notifications = Array.map (fun child ->
          Option.map track (Owner.open_exit_notification child.owner)) children in
        pump ~deadline children notifications !readers !writers)
      else if Option.exists Monotonic_deadline.passed deadline then (
        stop_children ();
        Timed_out Timeout_origin.Spawn)
      else (
        let stage = stages.(i) in
        let input, out, err = endpoints.(i) in
        let stderr_fd = match err with None -> Unix.stderr | Some stream -> stream.fd in
        during_spawn := Some stage.program;
        Owner.spawn ?cwd:stage.cwd children.(i).owner stage.program
          (stage.program :: stage.arguments) stage.env input.fd out.fd stderr_fd;
        started := true;
        during_spawn := None;
        close input;
        close out;
        Option.iter close err;
        launch (i + 1))
    in
    let completion = launch 0 in
    Ok { completion; stdout; stderr = stderr () }
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | cause when !started ->
    Error (After_start { during_spawn = !during_spawn; cause; stderr = stderr () })
  | exn -> Error (Not_started exn)
;;
