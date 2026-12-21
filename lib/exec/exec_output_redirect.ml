module Capture = Process_output_capture
module File = Capture.Checked_file

type input =
  | Text of string
  | File of { reader : File.t; byte_length : int }

let with_source preview receipt use =
  match receipt with
  | None -> use (Text preview)
  | Some (Capture.Complete_file { path; byte_length }) ->
    File.with_open ~expected_bytes:byte_length path (fun reader ->
      use (File {reader; byte_length}))
  | Some (Capture.Incomplete_file _) ->
    raise (Sys_error "cannot redirect a capture without EOF")
  | Some (Capture.Capture_failed {message; _}) -> raise (Sys_error message)
  | Some (Capture.Redirected_file _) ->
    raise (Sys_error "capture already redirected")
;;

let aliases fd = function
  | Text _ -> false
  | File {reader; _} -> File.aliases reader fd
;;

let length = function
  | Text text -> String.length text
  | File {byte_length; _} -> byte_length
;;

(* No truncation while opening. Check the descriptors we will actually
   use, including a hard link to the other stream's private capture. *)
type sink = {fd : Unix.file_descr; append : bool; key : string}

let with_destination ~inputs destination use =
  match destination with
  | Process_eio.Captured -> use None
  | Process_eio.Written_to { path; append } ->
    let flags = [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_CLOEXEC; Unix.O_NONBLOCK] in
    let fd = Unix.openfile path (if append then Unix.O_APPEND :: flags else flags) 0o644 in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
      let info = Unix.LargeFile.fstat fd in
      if info.st_kind <> Unix.S_REG then
        raise (Sys_error "sandbox redirect requires a regular file");
      if List.exists (aliases fd) inputs then
        raise (Sys_error "cannot overwrite a private output capture");
      let key = Printf.sprintf "\000redirect:%d:%d" info.st_dev info.st_ino in
      use (Some {fd; append; key}))
;;

(* Cooperating redirects serialize by the opened inode, including hard
   links. Acquire distinct keys in order so reversed destinations cannot
   deadlock. Other files can proceed while this worker is copying. *)
let with_sinks out err use =
  let keys = List.filter_map (Option.map (fun sink -> sink.key)) [out; err] in
  let rec acquire = function
    | [] -> use ()
    | key :: rest -> File_lock_eio.with_mutex_canonical key (fun () -> acquire rest)
  in
  acquire (List.sort_uniq String.compare keys)
;;

let size sink = (Unix.LargeFile.fstat sink.fd).st_size

let check_at input position =
  let length = length input in
  Fresh_file_write.check_extent ~position ~length;
  Int64.add position (Int64.of_int length)
;;

let prepare out out_fd err err_fd =
  match out_fd, err_fd with
  | Some first, Some second when String.equal first.key second.key ->
    (* Separate opens have separate offsets even for the same inode.
       Either truncation empties the file before stdout starts. Only an
       appending stderr follows stdout. A plain write starts at zero. *)
    let keep = first.append && second.append in
    let after_out = check_at out (if keep then size first else 0L) in
    ignore (check_at err (if second.append then after_out else 0L));
    if not keep then Unix.ftruncate (if first.append then second.fd else first.fd) 0
  | None, _ | Some _, None | Some _, Some _ ->
    let check input sink =
      ignore (check_at input (if sink.append then size sink else 0L))
    in
    let truncate sink = if not sink.append then Unix.ftruncate sink.fd 0 in
    Option.iter (check out) out_fd;
    Option.iter (check err) err_fd;
    Option.iter truncate out_fd;
    Option.iter truncate err_fd
;;

let transfer input preview = function
  | None -> preview
  | Some {fd; append; _} ->
    let write =
      if append then Fresh_file_write.append_string fd
      else Fresh_file_write.write_string fd
    in
    (match input with
     | Text text -> write text
     | File {reader; _} -> File.copy reader write);
    ""
;;

let receipt destination (source : Capture.source) =
  match destination, source with
  | Some _, Complete_file {path; byte_length} ->
    Capture.Redirected_file {path; byte_length}
  | None, Complete_file _
  | _, (Redirected_file _ | Incomplete_file _ | Capture_failed _) -> source
;;

let deliver ~stdout_to ~stderr_to ~stdout ~stderr ~(output_files : Capture.files option) =
  Eio_guard.run_in_systhread ~label:"sandbox-output-redirect" (fun () ->
    try
      let out = Option.map (fun (files : Capture.files) -> files.stdout) output_files in
      let err = Option.map (fun (files : Capture.files) -> files.stderr) output_files in
      with_source stdout out @@ fun out ->
      with_source stderr err @@ fun err ->
      let inputs = [out; err] in
      with_destination ~inputs stdout_to @@ fun out_fd ->
      with_destination ~inputs stderr_to @@ fun err_fd ->
      with_sinks out_fd err_fd @@ fun () ->
      prepare out out_fd err err_fd;
      let stdout = transfer out stdout out_fd in
      let stderr = transfer err stderr err_fd in
      let files =
        Option.map (fun (files : Capture.files) ->
          { Capture.stdout = receipt out_fd files.stdout
          ; stderr = receipt err_fd files.stderr }) output_files
      in
      Ok (stdout, stderr, files)
    with
    | Sys_error message -> Error ("sandbox redirect: " ^ message)
    | Unix.Unix_error (error, operation, path) ->
      Error (Printf.sprintf "sandbox redirect: %s %s: %s" operation path
               (Unix.error_message error)))
;;
