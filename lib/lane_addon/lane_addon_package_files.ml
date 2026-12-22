module Version = File_version_cache.Strict
module Chain = Fs_compat_internal.Directory_descriptor

type parent = Directory of int * int | Resolves_to of string

type t = {
  path : string;
  resolved : string option;
  version : Version.version;
  parents : (string * parent) list;
}

let identity (stat : Unix.stats) = Directory (stat.st_dev, stat.st_ino)

let directory path =
  let stat = Unix.stat path in
  { path; resolved = None; version = Version.version_of_stats stat;
    parents = [path, identity stat] }

(* Two files can share a link such as [schemas/current] but have
   completely different real parents. Retain the resolution of each
   shared prefix too. [realpath] owns resolution, including [..] after
   links. A different result while reconstructing a prefix means the
   original walk can no longer be confirmed. *)
let aliases path resolved =
  let rec observe stack path target acc =
    if String.equal path target then acc
    else if List.mem path stack then raise End_of_file
    else
      let parent = Filename.dirname path in
      let resolved_parent = Unix.realpath parent in
      let name = Filename.concat resolved_parent (Filename.basename path) in
      let stack = path :: stack in
      let acc = observe stack parent resolved_parent acc in
      if String.equal name target then acc
      else if not (String.equal (Unix.realpath name) target) then raise End_of_file
      else
        let acc = (name, Resolves_to target) :: acc in
        match Unix.readlink name with
        | destination ->
            let next = if Filename.is_relative destination then
              Filename.concat resolved_parent destination else destination in
            observe stack next target acc
        | exception Unix.Unix_error (Unix.EINVAL, _, _) -> acc
  in
  let absolute = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  observe [] absolute resolved []

let alias ~path ~resolved =
  {path; resolved = Some resolved; parents = aliases path resolved;
   version = Version.version_of_stats (Unix.stat resolved)}

let read ?resolved path =
  let source = match resolved with Some name -> name | None -> Unix.realpath path in
  let aliases = aliases path source in
  Chain.with_regular_file source (fun ~parents fd before ->
    let version = Version.version_of_stats before in
    match Fd_read_exact.read fd ~length:before.st_size with
    | Some bytes when Version.same_version version (Version.version_of_stats (Unix.fstat fd)) ->
        let parents = List.rev_append aliases
            (List.map (fun (name, stat) -> name, identity stat) parents) in
        { path; resolved = Some source; version; parents }, bytes
    | None | Some _ -> raise End_of_file)

let current_entry {path; resolved; version; _} =
  let source = Option.value resolved ~default:path in
  Option.fold ~none:true ~some:(fun name -> String.equal name (Unix.realpath path)) resolved
  && Version.same_version version (Version.version_of_stats (Unix.stat source))

(* Even an unchanged file can move together with a subtree. Do not reuse
   its former ancestry alongside a freshly read declaration. Check each
   distinct parent once and compare subsequent observations against it. *)
let current files =
  let seen = Hashtbl.create 16 in
  let matches (path, id) =
    match Hashtbl.find_opt seen path with
    | Some before -> before = id
    | None ->
        Hashtbl.add seen path id;
        match id with
        | Resolves_to target -> String.equal target (Unix.realpath path)
        | Directory _ -> identity (Unix.lstat path) = id
  in
  try List.for_all (fun file ->
    current_entry file && List.for_all matches file.parents) files
  with Unix.Unix_error _ -> false
