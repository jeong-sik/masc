external file_size_limit : unit -> int = "masc_fresh_file_size_limit"

(* SIGXFSZ may be delivered to another thread. Check the actual file position
   before issuing the write. As with the other process limits, the host must
   not lower RLIMIT_FSIZE concurrently with an active write. *)
let check_limit limit ~position ~length =
  if length < 0 then invalid_arg "Fresh_file_write.check_extent";
  if limit <> max_int && position > Int64.of_int (limit - length) then
    raise (Unix.Unix_error (Unix.EFBIG, "write", ""))

let check_extent ~position ~length = check_limit (file_size_limit ()) ~position ~length

let write_bytes ~position fd ~length bytes =
  if length < 0 || length > Bytes.length bytes then invalid_arg "Fresh_file_write.write_prefix";
  let module Write = Fs_compat_internal.Fd_write_all in
  let write ~offset ~length =
    let limit = file_size_limit () in
    if limit <> max_int then check_limit limit ~position:(position fd) ~length;
    Unix.single_write fd bytes offset length
  in
  match Write.run ~length ~write with
  | Ok () -> ()
  | Error (Write.No_progress _) -> raise (Unix.Unix_error (Unix.EIO, "write", ""))
  | Error (Write.Unix_error { error; function_name; argument; _ }) ->
    raise (Unix.Unix_error (error, function_name, argument))
  | Error (Write.Operation_failed { exception_; backtrace; _ }) ->
    Printexc.raise_with_backtrace exception_ backtrace

let write_prefix fd ~length bytes =
  write_bytes ~position:(fun fd -> Unix.LargeFile.lseek fd 0L Unix.SEEK_CUR) fd ~length bytes

let append_string fd content =
  write_bytes ~position:(fun fd -> (Unix.LargeFile.fstat fd).st_size)
    fd ~length:(String.length content) (Bytes.unsafe_of_string content)

let write_string fd content =
  write_prefix fd ~length:(String.length content) (Bytes.unsafe_of_string content)
