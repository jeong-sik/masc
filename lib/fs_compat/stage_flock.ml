external try_lock_exclusive_fd : Unix.file_descr -> bool
  = "caml_masc_stage_flock_try_lock_ex"

external lock_exclusive_fd : Unix.file_descr -> path:string -> unit
  = "caml_masc_stage_flock_lock_ex"

external is_path_flocked : string -> bool
  = "caml_masc_stage_flock_is_held"

external open_no_follow : Unix.file_descr -> Capability_leaf.t -> Unix.file_descr
  = "caml_masc_owned_entry_open"

external unlink_at : Unix.file_descr -> Capability_leaf.t -> bool
  = "caml_masc_retention_unlink_entry"

let reclaim_sibling ~directory ~leaf =
  let with_file f =
    let fd = open_no_follow directory leaf in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd (Unix.fstat fd))
  in
  let candidate (stat : Unix.stats) =
    stat.st_kind = Unix.S_REG && stat.st_nlink = 1 && stat.st_uid = Unix.geteuid ()
  in
  try
    with_file (fun fd held ->
      candidate held && try_lock_exclusive_fd fd &&
      with_file (fun _ current ->
        candidate current && current.st_dev = held.st_dev && current.st_ino = held.st_ino
        && unlink_at directory leaf))
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | Unix.Unix_error ((Unix.EINVAL | Unix.ELOOP | Unix.EACCES), _, _) -> false
;;
