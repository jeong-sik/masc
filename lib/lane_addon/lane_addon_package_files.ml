module Version = File_version_cache.Strict

type t = {
  path : string;
  resolved : string option;
  version : Version.version;
}

let directory path =
  { path; resolved = None; version = Version.version_of_stats (Unix.stat path) }

let read ?resolved path =
  let source = Option.value resolved ~default:path in
  let fd = Unix.openfile source [Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    let before = Unix.fstat fd in
    if before.st_kind <> Unix.S_REG then raise (Sys_error "expected a regular file");
    let version = Version.version_of_stats before in
    match Fd_read_exact.read fd ~length:before.st_size with
    | Some bytes when Version.same_version version (Version.version_of_stats (Unix.fstat fd)) ->
        { path; resolved; version }, bytes
    | None | Some _ -> raise End_of_file)

let current {path; resolved; version} =
  try
    let source = Option.value resolved ~default:path in
    Option.fold ~none:true ~some:(fun name -> String.equal name (Unix.realpath path)) resolved
    && Version.same_version version (Version.version_of_stats (Unix.stat source))
  with Unix.Unix_error _ -> false
