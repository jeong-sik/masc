let ( let* ) = Result.bind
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

let sync_entry ~fsync directory =
  let* () = fsync_directory ~fsync directory in
  fsync_directory ~fsync (Filename.dirname directory)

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

let chunk = 65536

let rec read_some descriptor bytes at length =
  match Unix.read descriptor bytes at length with
  | count -> count
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_some descriptor bytes at length

let read_from descriptor offset =
  ignore (Unix.lseek descriptor offset Unix.SEEK_SET : int);
  let buffer = Buffer.create chunk and bytes = Bytes.create chunk in
  let rec loop () =
    match read_some descriptor bytes 0 chunk with
    | 0 -> Buffer.contents buffer
    | count -> Buffer.add_subbytes buffer bytes 0 count; loop () in
  loop ()

let read_at descriptor offset length =
  let size = (Unix.fstat descriptor).Unix.st_size in
  let length = max 0 (min length (size - offset)) in
  ignore (Unix.lseek descriptor offset Unix.SEEK_SET : int);
  let bytes = Bytes.create length in
  let rec loop filled =
    if filled >= length then filled
    else
      match read_some descriptor bytes filled (length - filled) with
      | 0 -> filled
      | count -> loop (filled + count) in
  Bytes.sub_string bytes 0 (loop 0)

let write_all descriptor text =
  let rec loop at =
    if at < String.length text then
      match Unix.single_write_substring descriptor text at (String.length text - at) with
      | 0 -> raise (Unix.Unix_error (Unix.EIO, "write", ""))
      | written -> loop (at + written)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop at in
  loop 0
