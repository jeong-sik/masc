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

let physical_parents parents =
  List.map (fun (name, stat) -> name, identity stat) parents

let during_resolution read path =
  match read path with
  | value -> value
  | exception Unix.Unix_error ((Unix.EINVAL | Unix.ELOOP | Unix.ENOTDIR | Unix.ENOENT), _, _) ->
      raise End_of_file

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
      let stack = path :: stack in
      let acc = observe stack parent resolved_parent acc in
      (* Dot components navigate the resolved parent, including after a
         link. They cannot themselves be links. *)
      match Filename.basename path with
      | "." -> if String.equal target resolved_parent then acc else raise End_of_file
      | ".." ->
          if not (String.equal target (Filename.dirname resolved_parent)) then raise End_of_file;
          (* The final file walk will not visit the directory we just
             left. Its identity can disagree with another input even
             when both destinations are still the same files. *)
          let parents = during_resolution Chain.directory_chain resolved_parent in
          List.rev_append (physical_parents parents) acc
      | leaf ->
          let name = Filename.concat resolved_parent leaf in
          if String.equal name target then acc
          else if not (String.equal (Unix.realpath name) target) then raise End_of_file
          else
            (* A second pathname walk could follow a replacement link
               above this leaf. Require the same physical directories as
               every other input, and a link in the held parent. *)
            let parents, destination = during_resolution Chain.read_link name in
            let next = if Filename.is_relative destination then
              Filename.concat resolved_parent destination else destination in
            let acc = List.rev_append (physical_parents parents) ((name, Resolves_to target) :: acc) in
            observe stack next target acc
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
        let parents = List.rev_append aliases (physical_parents parents) in
        { path; resolved = Some source; version; parents }, bytes
    | None | Some _ -> raise End_of_file)

(* Reuse one stat per physical path for the duration of the check. A
   manifest can be observed both by the installer and the schema reader.
   Both must match the same observation, even during a rapid swap. *)
let memo read =
  let results = Hashtbl.create 16 in
  fun path ->
    match Hashtbl.find_opt results path with
    | Some result -> result
    | None ->
        let result = read path in
        Hashtbl.add results path result;
        result

let current files =
  let stat = memo Unix.lstat and resolve = memo Unix.realpath in
  let seen = Hashtbl.create 16 in
  let matches (path, id) =
    (* A shared name cannot be a physical directory for one input and
       a symbolic link for another. Bind the kind as well as its value. *)
    match Hashtbl.find_opt seen path with
    | Some expected -> expected = id
    | None ->
        Hashtbl.add seen path id;
        match id with
        | Resolves_to target -> String.equal target (resolve path)
        | Directory _ ->
            let entry = stat path in
            entry.st_kind = Unix.S_DIR && identity entry = id
  in
  let check {path; resolved; version; parents} =
    let source = Option.value resolved ~default:path in
    Option.fold ~none:true ~some:(fun name -> String.equal name (resolve path)) resolved
    && Version.same_version version (Version.version_of_stats (stat source))
    && List.for_all matches parents
  in
  try List.for_all check files with Unix.Unix_error _ -> false

module Names = Map.Make (String)
type entry = Folder of entry Names.t | Contents of string

(* Build the expected tree, including directories. A directory with only an
   unrecognised child must never disappear from the comparison. *)
let tree files =
  let rec add entries (parts, bytes) =
    match parts with
    | [] -> invalid_arg "missing package path"
    | [name] ->
        if Names.mem name entries then invalid_arg "duplicate package path";
        Names.add name (Contents bytes) entries
    | name :: rest ->
        let children = match Names.find_opt name entries with
          | Some (Folder entries) -> entries
          | Some (Contents _) -> invalid_arg "file used as a package directory"
          | None -> Names.empty in
        Names.add name (Folder (add children (rest, bytes))) entries in
  List.fold_left (fun entries (name, bytes) ->
    add entries (String.split_on_char '/' name, bytes)) Names.empty files

type tree_error = Differs of string | Unreadable of string
exception Mismatch of string

let verify_tree ~path files =
  let use fd f = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd) in
  let version = Version.version_of_stats in
  let at name prefix = if prefix = "" then name else Filename.concat prefix name in
  let reject relative detail = raise (Mismatch (relative ^ " " ^ detail)) in
  let rec walk root dir relative expected tracked =
    let remaining = ref expected in
    let entries = Chain.names dir
      |> List.filter (fun name -> name <> "." && name <> "..")
      |> List.sort String.compare in
    let tracked = List.fold_left (fun acc name ->
      let child = at name relative in
      let entry = match Names.find_opt name !remaining with
        | None -> raise (Mismatch ("unexpected " ^ child))
        | Some entry -> entry in
      remaining := Names.remove name !remaining;
      let fd = match Chain.open_entry dir name with
        | fd -> fd
        | exception Unix.Unix_error ((Unix.EINVAL | Unix.ELOOP), _, _) ->
            reject child "is not a regular file or directory" in
      use fd (fun fd ->
        let stat = Unix.fstat fd in
        let input = {path = Filename.concat root child; resolved = None;
                     version = version stat; parents = []} in
        let acc = input :: acc in
        match entry with
        | Folder children ->
            if stat.st_kind <> Unix.S_DIR then reject child "is not a directory";
            walk root fd child children acc
        | Contents expected ->
            if stat.st_kind <> Unix.S_REG then reject child "is not a regular file";
            if stat.st_size <> String.length expected then reject child "has other bytes";
            match Fd_read_exact.read fd ~length:stat.st_size with
            | Some bytes when Version.same_version input.version (version (Unix.fstat fd)) ->
                if not (String.equal bytes expected) then reject child "has other bytes";
                acc
            | Some _ | None -> raise End_of_file))
      tracked entries in
    match Names.min_binding_opt !remaining with
    | None -> tracked
    | Some (name, _) -> raise (Mismatch ("missing " ^ at name relative))
  in
  try
    let resolved = Unix.realpath path in
    let root = alias ~path ~resolved in
    let expected = tree files in
    use (Chain.open_root path) (fun fd ->
      let stat = Unix.fstat fd in
      if not (Version.same_version root.version (version stat)) then raise End_of_file;
      let held = {path; resolved = None; version = version stat;
                  parents = [resolved, identity stat]} in
      let tracked = walk resolved fd "" expected [root; held] in
      Ok tracked)
  with
  | Mismatch detail -> Error (Differs detail)
  | End_of_file -> Error (Unreadable "package changed while reading")
  | Sys_error detail | Invalid_argument detail -> Error (Unreadable detail)
  | Unix.Unix_error (error, call, arg) ->
      Error (Unreadable (call ^ " " ^ arg ^ ": " ^ Unix.error_message error))
