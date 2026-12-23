let same_file a b =
  a.Unix.st_dev = b.Unix.st_dev && a.st_ino = b.st_ino && a.st_kind = b.st_kind
  && a.st_uid = b.st_uid && a.st_perm = b.st_perm && a.st_size = b.st_size
  && a.st_mtime = b.st_mtime && a.st_ctime = b.st_ctime

let buffer_size = 65536

let digest path =
  try
    let before = Unix.lstat path in
    if before.Unix.st_kind <> Unix.S_REG || before.st_uid <> Unix.geteuid () || before.st_perm land 0o077 <> 0
    then None
    else In_channel.with_open_bin path (fun input ->
      let opened = Unix.fstat (Unix.descr_of_in_channel input) in
      if not (same_file before opened) then None else
      let buffer = Bytes.create buffer_size in
      let rec read hash = match In_channel.input input buffer 0 (Bytes.length buffer) with
        | 0 ->
          if not (same_file opened (Unix.fstat (Unix.descr_of_in_channel input)))
             || not (same_file opened (Unix.lstat path)) then None
          else Some (Agent_core_sha256.(to_hex (get hash)), opened.st_size)
        | count -> read (Agent_core_sha256.feed_string hash (Bytes.sub_string buffer 0 count)) in
      read Agent_core_sha256.empty)
  with Sys_error _ | Unix.Unix_error _ -> None

type mismatch =
  | Unreadable
  | Other_bytes

let verify ~path ~sha256 ~size =
  match digest path with
  | None -> Error Unreadable
  | Some (actual, actual_size) ->
    if String.equal actual sha256 && Int.equal actual_size size then Ok () else Error Other_bytes

let copy ~source output ~size =
  In_channel.with_open_bin source (fun input ->
    let buffer = Bytes.create buffer_size in
    let rec copy remaining =
      let count = In_channel.input input buffer 0 (min (Bytes.length buffer) remaining) in
      if count <> 0 then begin
        output_bytes output (Bytes.sub buffer 0 count);
        copy (remaining - count)
      end in
    copy size;
    if In_channel.input_char input <> None then raise (Sys_error "installer exceeds declared size"))

(* macOS's root-owned sticky system directory is intentional. Inherited TMPDIR
   can be owned by the invoking user and must not contain this copy. *)
let root_staging_directory () = if Unix.geteuid () <> 0 then None else Some "/private/tmp"
