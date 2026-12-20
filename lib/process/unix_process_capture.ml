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
  | Timed_out

type capture =
  { completion : completion
  ; stdout : Exec_buffer.t
  ; stderr : string
  }

type failure =
  | Not_started of exn
  | After_start of exn * string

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

let rec read_once chunk ({ source; into; _ } as reader) =
  match Unix.read source.fd chunk 0 (Bytes.length chunk) with
  | 0 -> close source; false
  | count -> Exec_buffer.add_bytes into chunk 0 count; true
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> false
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_once chunk reader
;;

let drain_remainder chunk reader =
  (* The leader has exited and the owner has signalled its group. An
     escaped descendant holding the pipe must not keep the parent waiting. *)
  if reader.source.live then (
    while read_once chunk reader do () done;
    close reader.source)
;;

let write_once writer =
  let { sink; data; offset; _ } = writer in
  match Unix.write_substring sink.fd data offset (String.length data - offset) with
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

(* Preserve the existing bound between status polls when a leader exits
   without a readable pipe, for instance when descendants hold all ends. *)
let poll_seconds = 0.05

let pump ~deadline children readers writers =
  let chunk = Bytes.create Process_preview.chunk_size in
  let rec step () =
    let live = ref false in
    Array.iter (fun child ->
      if Option.is_none child.status then child.status <- Owner.poll child.owner;
      if Option.is_none child.status then live := true) children;
    if not !live then Finished (Array.to_list (Array.map finish children))
    else if Option.exists Monotonic_deadline.passed deadline then (
      Array.iter (fun child -> ignore (finish child : Unix.process_status)) children;
      Timed_out)
    else (
      let inputs = List.filter_map (fun reader ->
        if Option.is_some reader.producer.status then drain_remainder chunk reader;
        if reader.source.live then Some reader.source.fd else None) readers in
      let outputs = List.filter_map (fun writer ->
        if Option.is_some writer.consumer.status then close writer.sink;
        if writer.sink.live then Some writer.sink.fd else None) writers in
      let wait =
        match deadline with
        | None -> poll_seconds
        | Some limit -> Float.min poll_seconds (Monotonic_deadline.remaining_seconds limit)
      in
      (* One transfer per ready end before polling again. A continuous
         stdout stream cannot starve stdin, stderr or deadline checks. *)
      (match Unix.select inputs outputs [] wait with
       | ready, writable, _ ->
         List.iter (fun reader ->
           if reader.source.live && List.mem reader.source.fd ready then
             ignore (read_once chunk reader : bool)) readers;
         List.iter (fun writer ->
           if writer.sink.live && List.mem writer.sink.fd writable then write_once writer) writers
       | exception Unix.Unix_error (Unix.EINTR, _, _) -> ());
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
  let started = ref false in
  let pipe () =
    let r, w = Unix.pipe ~cloexec:true () in
    let source = { fd = r; live = true } and sink = { fd = w; live = true } in
    handles := source :: sink :: !handles;
    source, sink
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
      writers := { sink; data; offset = 0; consumer } :: !writers);
    source
  in
  let cleanup () =
    List.iter close !handles;
    let first_error = ref None in
    Array.iter (fun child ->
      try Owner.close child.owner with exn ->
        if Option.is_none !first_error then first_error := Some exn) children;
    Option.iter raise !first_error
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
    Array.iteri (fun i stage ->
      let input, out, err = endpoints.(i) in
      let stderr_fd = match err with None -> Unix.stderr | Some stream -> stream.fd in
      Owner.spawn ?cwd:stage.cwd children.(i).owner stage.program
        (stage.program :: stage.arguments) stage.env input.fd out.fd stderr_fd;
      started := true;
      close input;
      close out;
      Option.iter close err) stages;
    let completion = pump ~deadline children !readers !writers in
    Ok { completion; stdout; stderr = stderr () }
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn when !started -> Error (After_start (exn, stderr ()))
  | exn -> Error (Not_started exn)
;;
