type source =
  | Complete_file of { path : string; byte_length : int }
  | Redirected_file of { path : string; byte_length : int }
  | Incomplete_file of { path : string; byte_length : int }
  | Capture_failed of { path : string option; message : string; limit_exceeded : bool }

type files = { stdout : source; stderr : source }
type stream = Stdout | Stderr

type block =
  { pending : bytes
  ; mutable length : int
  ; mutable written : int
  }

let block () = { pending = Bytes.create Sys.io_buffer_size; length = 0; written = 0 }

type open_file = {
  path : string;
  channel : out_channel;
  block : block;
  limit : int option;
}

type state = Open of open_file | Closed of source
type named = { stdout : state ref; stderr : state ref }

let blocking f =
  Eio_guard.run_in_systhread ~label:"process-output-capture" f

let io_message = function
  | Sys_error message -> message
  | Unix.Unix_error (error, operation, _) ->
    operation ^ ": " ^ Unix.error_message error
  | exn -> Printexc.to_string exn

let failed ?path exn =
  Closed (Capture_failed { path; message = io_message exn; limit_exceeded = false })

let open_stream ~capture_dir ~limit prefix =
  match
    Filename.open_temp_file ~temp_dir:capture_dir ~mode:[ Open_binary ]
      ~perms:0o600 prefix ".raw"
  with
  | path, channel ->
    (try
       Unix.set_close_on_exec (Unix.descr_of_out_channel channel);
       Open
         { path; channel; block = block (); limit }
     with
     | (Sys_error _ | Unix.Unix_error _) as exn ->
       close_out_noerr channel;
       failed ~path exn)
  | exception ((Sys_error _ | Unix.Unix_error _) as exn) -> failed exn

let ensure_directory capture_dir =
  Fs_compat.mkdir_p (Filename.dirname capture_dir);
  try Unix.mkdir capture_dir 0o700 with
  | Unix.Unix_error (Unix.EEXIST, _, _) -> ()

let create ?stdout_limit ?stderr_limit ~capture_dir () =
  List.iter (function
    | Some limit when limit < 0 -> invalid_arg "negative process output capture limit"
    | Some _ | None -> ()) [ stdout_limit; stderr_limit ];
  blocking (fun () ->
    match ensure_directory capture_dir with
    | () ->
      { stdout = ref (open_stream ~capture_dir ~limit:stdout_limit "stdout-")
      ; stderr = ref (open_stream ~capture_dir ~limit:stderr_limit "stderr-")
      }
    | exception ((Sys_error _ | Unix.Unix_error _) as exn) ->
      { stdout = ref (failed exn); stderr = ref (failed exn) })

let select t = function Stdout -> t.stdout | Stderr -> t.stderr

let flush_block block fd =
  Fresh_file_write.write_prefix fd ~length:block.length block.pending;
  block.written <- block.written + block.length;
  block.length <- 0

(* One producer per stream. Batch small pipe chunks into I/O blocks before
   paying for a system-thread transition. A full last block need not spill. *)
let feed block chunk ~flush_full ~flush =
  let rec copy offset =
    let count = min (String.length chunk - offset) (Bytes.length block.pending - block.length) in
    Bytes.blit_string chunk offset block.pending block.length count;
    block.length <- block.length + count;
    let more = offset + count < String.length chunk in
    if (more || (flush_full && block.length = Bytes.length block.pending))
       && flush () && more then copy (offset + count)
  in
  copy 0

let append_named t ~stream chunk =
  let state = select t stream in
  match !state with
  | Open file when Option.exists (fun limit ->
      String.length chunk > limit - file.block.written - file.block.length) file.limit ->
    blocking (fun () ->
      close_out_noerr file.channel;
      state := Closed (Capture_failed { path = Some file.path; message = "capture byte limit exceeded"; limit_exceeded = true }))
  | Open file ->
    feed file.block chunk ~flush_full:true ~flush:(fun () ->
      blocking (fun () ->
        try flush_block file.block (Unix.descr_of_out_channel file.channel); true with
        | (Sys_error _ | Unix.Unix_error _) as exn ->
          close_out_noerr file.channel;
          state := failed ~path:file.path exn;
          false))
  | Closed _ -> ()

let close_state ~complete state =
  match !state with
  | Closed _ -> ()
  | Open file ->
    (try
       flush_block file.block (Unix.descr_of_out_channel file.channel);
       close_out file.channel;
       state :=
         Closed
           (if complete
            then Complete_file { path = file.path; byte_length = file.block.written }
            else Incomplete_file { path = file.path; byte_length = file.block.written })
     with
     | (Sys_error _ | Unix.Unix_error _) as exn ->
       close_out_noerr file.channel;
       state := failed ~path:file.path exn)

(* What a state holds now: its closed form, or what an open file has
   written so far. *)
let source_of_state state =
  match !state with
  | Closed source -> source
  | Open file ->
    Incomplete_file { path = file.path; byte_length = file.block.written }

let unavailable_named t ~message =
  blocking (fun () ->
    let invalidate state =
      close_state ~complete:false state;
      match source_of_state state with
      | Capture_failed _ -> ()
      | Complete_file { path; _ } | Redirected_file { path; _ } | Incomplete_file { path; _ } ->
        state := Closed (Capture_failed { path = Some path; message; limit_exceeded = false })
    in
    invalidate t.stdout;
    invalidate t.stderr)

let close t =
  blocking (fun () ->
    close_state ~complete:false t.stdout;
    close_state ~complete:false t.stderr)

let files t : files =
  { stdout = source_of_state t.stdout; stderr = source_of_state t.stderr }

module Checked_file = struct
  type t = { channel : in_channel; before : Unix.stats }

  let with_open ?expected_bytes path use =
    let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 in
    let channel =
      match Unix.in_channel_of_descr fd with
      | channel -> channel
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        (try Unix.close fd with Unix.Unix_error _ -> ());
        Printexc.raise_with_backtrace exn backtrace
    in
    Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
      let before = Unix.fstat fd in
      if before.st_kind <> Unix.S_REG then
        raise (Sys_error "captured output is not a regular file");
      (match expected_bytes with
       | Some expected when expected <> before.st_size ->
         raise (Sys_error "captured output size differs from its EOF receipt")
       | Some _ | None -> ());
      let result = use { channel; before } in
      close_in channel;
      result)
  ;;

  let same_file before after =
    before.Unix.st_dev = after.Unix.st_dev && before.st_ino = after.st_ino
  ;;

  let aliases t fd = same_file t.before (Unix.fstat fd)

  let copy { channel; before } emit =
    let rec loop remaining =
      if remaining > 0 then (
        let length = min Sys.io_buffer_size remaining in
        emit (really_input_string channel length);
        loop (remaining - length))
    in
    (try loop before.st_size with
     | End_of_file -> raise (Sys_error "captured output ended before its EOF receipt"));
    let after = Unix.fstat (Unix.descr_of_in_channel channel) in
    if not (same_file before after) || before.st_size <> after.st_size
       || before.st_mtime <> after.st_mtime || before.st_ctime <> after.st_ctime
    then raise (Sys_error "captured output changed while copying")
  ;;
end

type stdout_error =
  | Stdout_incomplete
  | Stdout_limit_exceeded
  | Stdout_unavailable
  | Stdout_io_failed of Unix.error option
  | Stdout_length_mismatch

let stdout_error_message = function
  | Stdout_incomplete -> "stdout EOF was not established"
  | Stdout_limit_exceeded -> "stdout exceeded the capture byte limit"
  | Stdout_unavailable -> "complete stdout capture unavailable"
  | Stdout_io_failed None -> "stdout capture I/O failed"
  | Stdout_io_failed (Some error) -> "stdout capture I/O failed: " ^ Unix.error_message error
  | Stdout_length_mismatch -> "stdout capture byte length changed"

(* Read carries no evidence lifetime. Open read/write with exclusive
   creation in a fresh directory. Retire both names while the file is still
   empty, then use that same open description for writing and reading. *)
module Temporary = struct
  type phase = Receiving | Eof | Failed of stdout_error

  type t =
    { capture_dir : string
    ; block : block
    ; mutable writer : Unix.file_descr option
    ; limit : int
    ; mutable phase : phase
    }

  let create ~stdout_limit capture_dir =
    if stdout_limit < 0 then invalid_arg "negative stdout capture limit";
    let limit = min stdout_limit Sys.max_string_length in
    { capture_dir; block = block (); writer = None; limit; phase = Receiving }

  let release t =
    (* A callback may have retained [t]. No late chunk can reopen a file. *)
    t.phase <- Failed Stdout_unavailable;
    match t.writer with
    | None -> ()
    | Some writer ->
      t.writer <- None;
      (* Only failed or interrupted captures have a descriptor left here.
         Preserve that original outcome even if closing it reports a fault. *)
      blocking (fun () -> try Unix.close writer with Unix.Unix_error _ -> ())

  let writer t =
    match t.writer with
    | Some writer -> writer
    | None ->
      let dir = Filename.temp_dir ~temp_dir:t.capture_dir ~perms:0o700 "read-" "" in
      let path = Filename.concat dir "stdout" in
      let fd = match Unix.openfile path [ Unix.O_RDWR; O_CREAT; O_EXCL; O_CLOEXEC ] 0o600 with
        | fd -> fd
        | exception exn -> Unix.rmdir dir; raise exn
      in
      match
        Unix.unlink path;
        Unix.rmdir dir;
        if (Unix.fstat fd).st_nlink <> 0 then raise (Unix.Unix_error (Unix.EMLINK, "unlink", ""));
        fd
      with
      | writer -> t.writer <- Some writer; writer
      | exception exn -> Unix.close fd; raise exn

  let fail t reason =
    match t.phase with
    | Failed _ -> ()
    | Receiving | Eof -> t.phase <- Failed reason

  let with_io f =
    blocking (fun () ->
      try f () with
      | Unix.Unix_error (error, _, _) -> Error (Stdout_io_failed (Some error))
      | Sys_error _ -> Error (Stdout_io_failed None))

  let reserve t =
    with_io (fun () -> ignore (writer t); Ok ())

  let append t chunk =
    match t.phase with
    | Eof | Failed _ -> ()
    | Receiving ->
      if String.length chunk > t.limit - t.block.written - t.block.length
      then fail t Stdout_limit_exceeded
      else feed t.block chunk ~flush_full:false ~flush:(fun () ->
        match with_io (fun () -> Ok (flush_block t.block (writer t))) with
        | Ok () -> true
        | Error reason -> fail t reason; false)

  let end_of_stream t =
    match t.phase with
    | Receiving -> t.phase <- Eof
    | Eof | Failed _ -> ()

  let read_back t fd =
    flush_block t.block fd;
    let reader = Unix.in_channel_of_descr fd in
    t.writer <- None;
    let read () =
      In_channel.seek reader 0L;
      if In_channel.length reader <> Int64.of_int t.block.written
      then Error Stdout_length_mismatch
      else match In_channel.really_input_string reader t.block.written with
        | Some bytes -> Ok bytes
        | None -> Error Stdout_length_mismatch
    in
    match read () with
    | result -> close_in reader; result
    | exception exn -> close_in_noerr reader; raise exn

  let finish t =
    match t.phase, t.writer with
    | Failed reason, _ -> Error reason
    | Receiving, _ -> Error Stdout_incomplete
    | Eof, None -> Ok (Bytes.sub_string t.block.pending 0 t.block.length)
    | Eof, Some fd -> with_io (fun () -> read_back t fd)
end

type t = Named of named | Stdout_bytes of Temporary.t

let append capture ~stream chunk =
  match capture, stream with
  | Named named, _ -> append_named named ~stream chunk
  | Stdout_bytes t, Stdout -> Temporary.append t chunk
  | Stdout_bytes _, Stderr -> ()

let end_of_stream capture ~stream =
  match capture, stream with
  | Named named, _ -> blocking (fun () -> close_state ~complete:true (select named stream))
  | Stdout_bytes t, Stdout -> Temporary.end_of_stream t
  | Stdout_bytes _, Stderr -> ()

let unavailable capture ~message =
  match capture with
  | Named named -> unavailable_named named ~message
  | Stdout_bytes t -> Temporary.fail t Stdout_unavailable

let with_temporary ?(stdout_limit = Sys.max_string_length) ~capture_dir use =
  let t = Temporary.create ~stdout_limit capture_dir in
  Eio_guard.protect ~finally:(fun () -> Temporary.release t) (fun () -> use t)

let collect_stdout f t =
  let result = f (Stdout_bytes t) in
  result, Temporary.finish t

let with_stdout_bytes ?stdout_limit ~capture_dir f =
  with_temporary ?stdout_limit ~capture_dir (collect_stdout f)

let with_reserved_stdout_bytes ?stdout_limit ~capture_dir f =
  with_temporary ?stdout_limit ~capture_dir (fun t ->
    match Temporary.reserve t with
    | Error _ as error -> error
    | Ok () -> Ok (collect_stdout f t))

let remove (files : files) =
  let remove_source = function
    | Capture_failed { path = None; _ } -> ()
    | Complete_file { path; _ } | Redirected_file { path; _ } | Incomplete_file { path; _ }
    | Capture_failed { path = Some path; _ } ->
      (try Unix.unlink path with
       | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
       | Unix.Unix_error _ as exn ->
         Log.Misc.warn "[Process_output_capture] %s could not be removed: %s" path (io_message exn))
  in
  let remove_both () =
    blocking (fun () ->
      remove_source files.stdout;
      remove_source files.stderr)
  in
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect remove_both
  | Eio_guard.Non_eio -> remove_both ()

let with_capture ?stdout_limit ?stderr_limit ~capture_dir f =
  let capture = create ?stdout_limit ?stderr_limit ~capture_dir () in
  match
    Eio_guard.protect ~finally:(fun () -> close capture) (fun () -> f (Named capture))
  with
  | result -> result, files capture
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    remove (files capture);
    Printexc.raise_with_backtrace exn backtrace
