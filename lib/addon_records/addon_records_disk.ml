open Result.Syntax
let io operation path error = `Io_error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error))
let close descriptor = try Unix.close descriptor with Unix.Unix_error _ -> ()

let using path flags permissions ~missing use =
  match Unix.openfile path (Unix.O_CLOEXEC :: flags) permissions with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> missing ()
  | exception Unix.Unix_error (error, _, _) -> Error (io "open" path error)
  | descriptor ->
    Fun.protect ~finally:(fun () -> close descriptor) (fun () ->
      match use descriptor with
      | result -> result
      | exception Unix.Unix_error (error, call, _) -> Error (io call path error))

let fsync_directory ~fsync path =
  using path [ Unix.O_RDONLY ] 0 ~missing:(fun () -> Error (io "open" path Unix.ENOENT)) (fun descriptor ->
    Ok (fsync descriptor))

let rec sync_folders ~fsync = function
  | [] -> Ok ()
  | folder :: above ->
    let* () = fsync_directory ~fsync folder in
    sync_folders ~fsync above

let sync_entry ~fsync directory = sync_folders ~fsync [ directory; Filename.dirname directory ]

let is_directory path =
  match Unix.stat path with
  | stats -> stats.Unix.st_kind = Unix.S_DIR
  | exception Unix.Unix_error _ -> false

let rec make_directory ~fsync path =
  if is_directory path then Ok ()
  else begin
    let parent = Filename.dirname path in
    let* () = make_directory ~fsync parent in
    match Unix.mkdir path 0o700 with
    | () -> fsync_directory ~fsync parent
    | exception Unix.Unix_error (error, _, _) -> Error (io "mkdir" path error)
  end


let rec read_some descriptor bytes at length =
  match Unix.read descriptor bytes at length with
  | count -> count
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_some descriptor bytes at length

let read_at descriptor offset length =
  let size = (Unix.fstat descriptor).Unix.st_size in
  let length = max 0 (min length (size - offset)) in
  if length > Sys.max_string_length then raise (Unix.Unix_error (Unix.EFBIG, "read", ""));
  ignore (Unix.lseek descriptor offset Unix.SEEK_SET : int);
  let bytes = Bytes.create length in
  let rec loop filled =
    if filled >= length then filled
    else
      match read_some descriptor bytes filled (length - filled) with
      | 0 -> filled
      | count -> loop (filled + count) in
  let filled = loop 0 in
  (* No alias to [bytes] escapes this read. A file shortened during the
     read must not expose the unfilled tail. *)
  if filled = length then Bytes.unsafe_to_string bytes else Bytes.sub_string bytes 0 filled

let write_all descriptor text =
  let rec loop at =
    if at < String.length text then
      match Unix.single_write_substring descriptor text at (String.length text - at) with
      | 0 -> raise (Unix.Unix_error (Unix.EIO, "write", ""))
      | written -> loop (at + written)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop at in
  loop 0

let write_file ~fsync path text =
  using path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
    ~missing:(fun () -> Error (io "open" path Unix.ENOENT))
    (fun descriptor -> write_all descriptor text; Ok (fsync descriptor))

let rename temporary path =
  match Unix.rename temporary path with
  | () -> Ok ()
  | exception Unix.Unix_error (error, _, _) -> Error (io "rename" temporary error)

let replace ~fsync ~temporary path text =
  let* () = write_file ~fsync temporary text in
  let* () = rename temporary path in
  sync_entry ~fsync (Filename.dirname path)

(* An editor has no reserved staging name. The open channel owns this
   exclusively created file until it is closed, before publication. *)
let stage ~fsync ~check ~commit path text =
  let directory = Filename.dirname path in
  match Filename.open_temp_file ~mode:[ Open_binary ] ~perms:0o600 ~temp_dir:directory ".addon-" ".tmp" with
  | exception Sys_error why -> Error (`Io_error why)
  | temporary, channel ->
    let published = ref false in
    let clean () =
      close_out_noerr channel;
      if not !published then
        try Unix.unlink temporary with Unix.Unix_error (Unix.ENOENT, _, _) -> () in
    let publish () =
      output_string channel text;
      flush channel;
      fsync (Unix.descr_of_out_channel channel);
      close_out channel;
      let* () = check () in
      commit (fun () ->
        let* () = rename temporary path in
        published := true;
        sync_entry ~fsync directory) in
    match Fun.protect ~finally:clean publish with
    | result -> result
    | exception Sys_error why -> Error (`Io_error why)
    | exception Unix.Unix_error (error, call, _) -> Error (io call temporary error)
    | exception Fun.Finally_raised (Unix.Unix_error (error, call, _)) -> Error (io call temporary error)

let replace_checked ~fsync ~check path text =
  stage ~fsync ~check ~commit:(fun publish -> publish ()) path text

let publish_checked writes ~check ~verify path text =
  let commit publish =
    Addon_records_writes.perform writes (fun ~fsync:_ ->
      let* () = publish () in
      verify ()) in
  stage ~fsync:(Addon_records_writes.sync_staged writes) ~check ~commit path text
