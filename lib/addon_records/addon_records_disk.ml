let ( let* ) = Result.bind
let io operation path error = `Io_error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error))
let close descriptor = try Unix.close descriptor with Unix.Unix_error _ -> ()

let fsync_directory path =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (error, _, _) -> Error (io "open" path error)
  | descriptor ->
    let synced = match Unix.fsync descriptor with
      | () -> Ok ()
      | exception Unix.Unix_error (error, _, _) -> Error (io "fsync" path error) in
    close descriptor;
    synced

let is_directory path =
  match Unix.stat path with
  | stats -> stats.Unix.st_kind = Unix.S_DIR
  | exception Unix.Unix_error _ -> false

let rec make_directory path =
  if is_directory path then Ok ()
  else begin
    let parent = Filename.dirname path in
    let* () = make_directory parent in
    match Unix.mkdir path 0o777 with
    | () -> fsync_directory parent
    | exception Unix.Unix_error (error, _, _) -> Error (io "mkdir" path error)
  end

let chunk = 65536

let read_from descriptor offset =
  ignore (Unix.lseek descriptor offset Unix.SEEK_SET : int);
  let buffer = Buffer.create chunk and bytes = Bytes.create chunk in
  let rec loop () =
    match Unix.read descriptor bytes 0 chunk with
    | 0 -> Buffer.contents buffer
    | count -> Buffer.add_subbytes buffer bytes 0 count; loop () in
  loop ()

let read_at descriptor offset length =
  ignore (Unix.lseek descriptor offset Unix.SEEK_SET : int);
  let bytes = Bytes.create length in
  let rec loop filled =
    if filled >= length then filled
    else
      match Unix.read descriptor bytes filled (length - filled) with
      | 0 -> filled
      | count -> loop (filled + count) in
  Bytes.sub_string bytes 0 (loop 0)
