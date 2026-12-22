module Version = File_version_cache.Strict
module Chain = Fs_compat_internal.Directory_descriptor

type t = {
  path : string;
  resolved : string option;
  version : Version.version;
  parents : (string * (int * int)) list;
}

let identity (stat : Unix.stats) = stat.st_dev, stat.st_ino

let directory path =
  let stat = Unix.stat path in
  { path; resolved = None; version = Version.version_of_stats stat;
    parents = [path, identity stat] }

let read ?resolved path =
  let source = match resolved with Some name -> name | None -> Unix.realpath path in
  Chain.with_regular_file source (fun ~parents fd before ->
    let version = Version.version_of_stats before in
    match Fd_read_exact.read fd ~length:before.st_size with
    | Some bytes when Version.same_version version (Version.version_of_stats (Unix.fstat fd)) ->
        let parents = List.map (fun (name, stat) -> name, identity stat) parents in
        { path; resolved = Some source; version; parents }, bytes
    | None | Some _ -> raise End_of_file)

(* A directory moved away and back can pass every subsequent [stat].
   Compare identities from the actual walks that reached each file. *)
let same_tree files =
  let seen = Hashtbl.create 16 in
  let matches (path, id) =
    match Hashtbl.find_opt seen path with
    | None -> Hashtbl.add seen path id; true
    | Some before -> before = id
  in
  List.for_all (fun file -> List.for_all matches file.parents) files

let current {path; resolved; version; _} =
  try
    let source = Option.value resolved ~default:path in
    Option.fold ~none:true ~some:(fun name -> String.equal name (Unix.realpath path)) resolved
    && Version.same_version version (Version.version_of_stats (Unix.stat source))
  with Unix.Unix_error _ -> false
