module Version = File_version_cache.Strict
module Chain = Fs_compat_internal.Directory_descriptor

type parent = Directory of Unix.stats | Link of string | Spelling of string

type physical = {
  path : string;
  resolved : string option;
  version : Version.version;
  parents : (string * parent) list;
}

type t =
  | Observed of physical
  | Resolution of string * string option
  | Absent of string
  | Listing of string * string option * string list
  | Component of (string * parent)

let resolve_target path =
  match Unix.realpath path with
  | target -> Some target
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None

let resolve path =
  let target = resolve_target path in
  target, Resolution (path, target)

let identity (stat : Unix.stats) = stat.st_dev, stat.st_ino

let directory path =
  let stat = Unix.stat path in
  Observed {path; resolved = None; version = Version.version_of_stats stat;
    parents = [path, Directory stat] }

let physical_parents parents =
  List.map (fun (name, stat) -> name, Directory stat) parents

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
               above this leaf. Check both links and alternate spellings
               of the same entry through a held physical parent. *)
            let parents, alias = during_resolution (Chain.read_alias ~resolved:target) name in
            let acc = List.rev_append (physical_parents parents) acc in
            match alias with
            | Chain.Same_entry -> (name, Spelling target) :: acc
            | Chain.Link { name = stored; destination } ->
                let key = Filename.concat resolved_parent stored in
                let acc = (key, Link target) :: acc in
                let next = if Filename.is_relative destination then
                  Filename.concat resolved_parent destination else destination in
                observe stack next target acc
  in
  let absolute = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  observe [] absolute resolved []

let names fd =
  Chain.names fd |> List.filter (fun name -> name <> "." && name <> "..")

(* [ENOENT] can come from a dangling link several components above the
   requested name. Confirm the first missing child through the actual
   parent, then check that the parent is still the one the name reaches. *)
let missing path =
  let rec confirm child =
    let parent = Filename.dirname child in
    if String.equal parent child then raise End_of_file;
    match Unix.lstat parent with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> confirm parent
    | _ ->
        let dir = Unix.realpath parent in
        let leaf = Filename.concat dir (Filename.basename child) in
        match Chain.absent leaf with
        | Some held when String.equal dir (Unix.realpath parent)
                         && identity held = identity (Unix.stat parent) ->
            [Absent leaf; Resolution (parent, Some dir);
             Observed {path = dir; resolved = None; version = Version.version_of_stats held;
                       parents = [dir, Directory held]}]
        | Some _ | None -> raise End_of_file
  in
  confirm path

let select suffix entries =
  match suffix with
  | None -> entries
  | Some suffix -> List.filter (fun name -> Filename.check_suffix name suffix) entries

let sorted_names fd = List.sort String.compare (names fd)

let list_directory ?suffix path =
  try
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        ignore (missing path);
        Ok None
    | _ ->
        let resolved = Unix.realpath path in
        let parents = aliases path resolved in
        let fd = Chain.open_root resolved in
        Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
          let stat = Unix.fstat fd in
          let input = {path; resolved = Some resolved; version = Version.version_of_stats stat;
                       parents = (resolved, Directory stat) :: parents} in
          let entries = select suffix (sorted_names fd) in
          Ok (Some ([Observed input; Listing (resolved, suffix, entries)], entries)))
  with
  | End_of_file -> Error "directory changed while reading"
  | (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)

let physical_alias ~path ~resolved =
  {path; resolved = Some resolved; parents = aliases path resolved;
   version = Version.version_of_stats (Unix.stat resolved)}

let alias ~path ~resolved = Observed (physical_alias ~path ~resolved)

let non_regular path =
  let stat = Unix.lstat path in
  if stat.st_kind = Unix.S_REG then raise End_of_file;
  Observed {path; resolved = None; version = Version.version_of_stats stat; parents = []}

let read ?resolved path =
  let source = match resolved with Some name -> name | None -> Unix.realpath path in
  let aliases = aliases path source in
  Chain.with_regular_file source (fun ~parents fd before ->
    let version = Version.version_of_stats before in
    match Fd_read_exact.read fd ~length:before.st_size with
    | Some bytes when Version.same_version version (Version.version_of_stats (Unix.fstat fd)) ->
        let parents = List.rev_append aliases (physical_parents parents) in
        (* For an absolute canonical spelling, the no-follow descriptor walk
           already recorded every component. Only an alias needs realpath
           again. The leaf version and all physical parents are still checked. *)
        let resolved = if String.equal path source then None else Some source in
        Observed {path; resolved; version; parents}, bytes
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

type use = Complete | Combining_inputs

(* The same lookup may also acquire a different stored spelling during
   a swap. Check the immediate directory of each alias against every
   traversal of it, including canonical paths read before the alias.
   Keep identity-only checks on unrelated ancestors: a sibling change
   elsewhere, e.g. in the system temporary directory, is not an input. *)
let parent_checks ~use ~(stat : string -> Unix.stats) ~resolves =
  let memberships = lazy (Hashtbl.create 4) in
  let alias path target =
    let dir = stat (Filename.dirname path) in
    Hashtbl.replace (Lazy.force memberships) (identity dir) (Version.version_of_stats dir);
    resolves path target
  in
  let matches (path, parent) =
    let entry = stat path in
    match parent with
    | Directory held ->
        entry.st_kind = Unix.S_DIR &&
        (match use with
         | Complete -> held.st_dev = entry.st_dev && held.st_ino = entry.st_ino
         | Combining_inputs ->
             Version.same_version (Version.version_of_stats entry) (Version.version_of_stats held))
    | Link target -> entry.st_kind = Unix.S_LNK && alias path target
    | Spelling target -> entry.st_kind <> Unix.S_LNK && alias path target
  in
  let agrees = function
    | _, Directory held ->
        (match Hashtbl.find_opt (Lazy.force memberships) (identity held) with
         | None -> true
         | Some expected -> Version.same_version expected (Version.version_of_stats held))
    | _, (Link _ | Spelling _) -> true
  in
  matches, (fun parents -> not (Lazy.is_val memberships) || List.for_all agrees parents)

let validate use files =
  let stat = memo (fun path ->
      match Unix.lstat path with
      | value -> Some value
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None)
  and resolve = memo resolve_target in
  let at path = match stat path with Some value -> value | None -> raise End_of_file in
  let listings = lazy (memo (fun path ->
      let fd = Chain.open_root path in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
        let entries = sorted_names fd in
        if not (Version.same_version (Version.version_of_stats (at path))
                  (Version.version_of_stats (Unix.fstat fd))) then raise End_of_file;
        entries))) in
  let matches, agrees =
    parent_checks ~use ~stat:at ~resolves:(fun path target -> Option.exists (String.equal target) (resolve path)) in
  let check = function
    | Component entry -> matches entry
    | Absent path -> Option.is_none (stat path)
    | Listing (path, suffix, entries) ->
        List.equal String.equal entries (select suffix (Lazy.force listings path))
    | Resolution (path, target) -> Option.equal String.equal target (resolve path)
    | Observed {path; resolved; version; parents} ->
        let source = Option.value resolved ~default:path in
        (Option.is_none resolved || Option.equal String.equal resolved (resolve path))
        && Version.same_version version (Version.version_of_stats (at source))
        && List.for_all matches parents
  in
  let check_membership = function
    | Observed {parents; _} -> agrees parents
    | Component entry -> agrees [entry]
    | Absent _ | Resolution _ | Listing _ -> true
  in
  try List.for_all check files && List.for_all check_membership files
  with Unix.Unix_error _ | End_of_file -> false

let current = validate Complete

(* The final target alone can hide a directory required to reach it.
   In [link/../lane.toml], removing the directory at [link] breaks the
   reference even though the manifest sits outside that directory. *)
let referenced_directories ~manifests ~bindings =
  let paths = Hashtbl.create 16 and protected = Hashtbl.create 16 in
  let inputs = ref [] in
  let remember input = inputs := input :: !inputs in
  let rec visit path =
    (* A trailing separator dereferences the last link even for lstat.
       Keep [..] intact until its preceding link has been followed. *)
    let parent = Filename.dirname path in
    let path =
      if String.ends_with ~suffix:Filename.dir_sep path && not (String.equal parent path)
      then Filename.concat parent (Filename.basename path) else path in
    if not (Hashtbl.mem paths path) then (
      Hashtbl.add paths path ();
      let resolved = Unix.realpath path in
      let leaf = Unix.lstat path in
      if not (String.equal parent path) then visit parent;
      if not (String.equal resolved path) then (
        remember (Resolution (path, Some resolved));
        visit resolved);
      match leaf.st_kind with
      | Unix.S_LNK ->
          remember (non_regular path);
          let target = Unix.readlink path in
          visit (if Filename.is_relative target then Filename.concat parent target else target)
      | Unix.S_DIR ->
          let id = identity leaf in
          Hashtbl.replace protected id ();
          remember (Component (path, Directory leaf))
      | Unix.S_REG ->
          remember (Observed {path; resolved = None; version = Version.version_of_stats leaf; parents = []})
      | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> raise End_of_file)
  in
  let add kind path =
    if (Unix.stat path).st_kind <> kind then raise End_of_file;
    visit path in
  List.iter (add Unix.S_REG) manifests;
  List.iter (add Unix.S_DIR) bindings;
  let observed = !inputs in
  fun stat -> Hashtbl.mem protected (identity stat) || not (current observed)

module Cache = struct
  module Entries = Ephemeron.K1.Make (String)
  type 'a cache = {
    entries : (string list * t list * 'a) Entries.t;
    mutex : Stdlib.Mutex.t;
  }

  let create () = {entries = Entries.create 0; mutex = Stdlib.Mutex.create ()}

  let lookup use cache owner ~scope =
    match Stdlib.Mutex.protect cache.mutex (fun () -> Entries.find_opt cache.entries owner) with
    | Some (expected, inputs, value)
      when List.equal String.equal scope expected && validate use inputs -> Some (inputs, value)
    | Some _ | None -> None

  (* A declaration or manifest can be current on its own but carry
     observations too old for a link introduced by a later input.
     Treat it as a cache miss before composing the two reads. *)
  let find cache owner ?(scope=[]) () = lookup Combining_inputs cache owner ~scope
  let find_value cache owner ?(scope=[]) () =
    Option.map snd (lookup Complete cache owner ~scope)

  let remember cache owner ?(scope=[]) ~inputs value =
    Stdlib.Mutex.protect cache.mutex (fun () ->
      Entries.replace cache.entries owner (scope, inputs, value))
end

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

type tree_error = Missing | Differs of string | Unreadable of string
exception Mismatch of string

let use fd f = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)

let observe_entry path stat =
  {path; resolved = None; version = Version.version_of_stats stat; parents = []}

let observe_listing inputs path dir =
  let entries = sorted_names dir in
  inputs := Listing (path, None, entries) :: !inputs;
  entries

let verify_tree ~path files =
  let version = Version.version_of_stats in
  let at name prefix = if prefix = "" then name else Filename.concat prefix name in
  let reject relative detail = raise (Mismatch (relative ^ " " ^ detail)) in
  let inputs = ref [] in
  let rec walk root dir relative expected =
    let remaining = ref expected in
    let folder = if relative = "" then root else Filename.concat root relative in
    let entries = observe_listing inputs folder dir in
    List.iter (fun name ->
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
        let input = observe_entry (Filename.concat root child) stat in
        inputs := Observed input :: !inputs;
        match entry with
        | Folder children ->
            if stat.st_kind <> Unix.S_DIR then reject child "is not a directory";
            walk root fd child children
        | Contents expected ->
            if stat.st_kind <> Unix.S_REG then reject child "is not a regular file";
            if stat.st_size <> String.length expected then reject child "has other bytes";
            match Fd_read_exact.read fd ~length:stat.st_size with
            | Some bytes when Version.same_version input.version (version (Unix.fstat fd)) ->
                if not (String.equal bytes expected) then reject child "has other bytes"
            | Some _ | None -> raise End_of_file))
      entries;
    match Names.min_binding_opt !remaining with
    | None -> ()
    | Some (name, _) -> raise (Mismatch ("missing " ^ at name relative))
  in
  let inspect () =
    let resolved = Unix.realpath path in
    let root = physical_alias ~path ~resolved in
    let expected = tree files in
    use (Chain.open_root path) (fun fd ->
      let stat = Unix.fstat fd in
      if not (Version.same_version root.version (version stat)) then raise End_of_file;
      let held = {path; resolved = None; version = version stat;
                  parents = [resolved, Directory stat]} in
      inputs := [Observed root; Observed held];
      walk resolved fd "" expected;
      Ok !inputs)
  in
  let reject why = Error (why, !inputs) in
  try
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        inputs := missing path;
        reject Missing
    | stat when stat.st_kind <> Unix.S_DIR ->
        inputs := [Observed {path; resolved = None; version = version stat; parents = []}];
        reject (Differs (path ^ " is not a directory"))
    | _ -> inspect ()
  with
  | Mismatch detail -> reject (Differs detail)
  | End_of_file -> reject (Unreadable "package changed while reading")
  | Sys_error detail | Invalid_argument detail -> reject (Unreadable detail)
  | Unix.Unix_error (error, call, arg) ->
      reject (Unreadable (call ^ " " ^ arg ^ ": " ^ Unix.error_message error))

module Cleanup = Fs_compat_internal.Owned_tree_cleanup

let cleanup_directory path (stat : Unix.stats) : Cleanup.directory =
  { path; device = stat.st_dev; inode = stat.st_ino;
    owner_uid = stat.st_uid; permissions = stat.st_perm }

(* Moving the root changes its ctime. The contents are comparable by name
   and version across that move, including directories and empty folders. *)
let inventory ~parent ~on_directory folder =
  let rec visit entries relative fd =
    let stat = Unix.fstat fd in
    if stat.st_uid <> Unix.geteuid () || stat.st_dev <> parent.Unix.st_dev
    then raise End_of_file;
    let entries =
      if relative = "" then entries
      else (relative, Version.version_of_stats stat) :: entries in
    match stat.st_kind with
    | Unix.S_DIR ->
        on_directory fd stat.st_perm;
        List.fold_left (fun entries child ->
          let relative = if relative = "" then child else Filename.concat relative child in
          use (Chain.open_entry fd child) (visit entries relative))
          entries (sorted_names fd)
    | Unix.S_REG -> entries
    | Unix.S_LNK | Unix.S_FIFO | Unix.S_CHR | Unix.S_BLK | Unix.S_SOCK -> raise End_of_file
  in
  visit [] "" folder

let same_inventory = List.equal (fun (name, before) (other, after) ->
  String.equal name other && Version.same_version before after)

(* Only the held directories from the original inspection receive write
   permission. Even a successful cleanup does not prove that every opened
   directory was unlinked, so restore any surviving handles on every exit. *)
let with_writable_directories f =
  let held = ref [] in
  let remember fd permissions =
    if permissions land 0o700 <> 0o700 then
      held := (Unix.dup ~cloexec:true fd, permissions) :: !held in
  let close () = List.iter (fun (fd, _) -> Unix.close fd) !held in
  let write work =
    let changed = ref [] in
    let restore () = List.iter (fun (fd, permissions) ->
      try Unix.fchmod fd permissions with Unix.Unix_error _ -> ()) !changed in
    Fun.protect ~finally:restore (fun () ->
      List.iter (fun ((fd, permissions) as item) ->
        Unix.fchmod fd (permissions lor 0o700);
        changed := item :: !changed) !held;
      work ())
  in
  Fun.protect ~finally:close (fun () -> f ~remember ~write)

let matches path expected =
  match Unix.lstat path with
  | stat -> stat.st_kind = Unix.S_DIR && identity stat = identity expected
  | exception Unix.Unix_error _ -> false

let with_root path f =
  use (Chain.open_root path) @@ fun parent ->
  let original = Unix.fstat parent in
  f ~current:(fun () -> matches path original)

let retire ~packages ~name ~eligible =
  let run () =
    let root = Unix.realpath packages in
    use (Chain.open_root root) @@ fun parent ->
    let parent_stat = Unix.fstat parent in
    let owned stat =
      stat.Unix.st_uid = Unix.getuid () && stat.st_uid = Unix.geteuid ()
      && stat.st_perm land 0o022 = 0 in
    if not (owned parent_stat) then raise End_of_file;
    use (Chain.open_child parent name) @@ fun folder ->
    let original = Unix.fstat folder in
    if not (owned original) then raise End_of_file;
    with_writable_directories @@ fun ~remember ~write ->
    let inspect on_directory = inventory ~parent:parent_stat ~on_directory folder in
    let before = inspect (fun fd permissions ->
      if fd <> folder then remember fd permissions) in
    if not (eligible original && matches root parent_stat
            && matches (Filename.concat root name) original) then false
    else
      (* Moving a 0555 directory to a different parent can require
         permission to update its [..] entry. A same-parent rename can
         isolate it before the first permission change. *)
      let capture = ".retiring-" ^ Random_id.uuid_v7 () in
      let captured = Filename.concat root capture in
      Chain.rename_noreplace parent name parent capture;
      let deleting = ref false in
      let restore () =
        if not !deleting then
          if matches root parent_stat && matches captured original then
            try Chain.rename_noreplace parent capture parent name
            with Unix.Unix_error _ ->
              Log.Misc.warn "package name unavailable while restoring %s from %s" name captured
          else Log.Misc.warn "package capture changed while restoring %s from %s" name captured in
      Fun.protect ~finally:restore (fun () ->
        if not (matches root parent_stat && matches captured original) then false
        else (
          Unix.fchmod folder 0o700;
          Fun.protect ~finally:(fun () ->
            try Unix.fchmod folder original.st_perm with Unix.Unix_error _ -> ())
            (fun () ->
              if not (eligible original && matches root parent_stat && matches captured original
                      && same_inventory before (inspect (fun _ _ -> ()))) then false
              else write (fun () ->
                let chain = [cleanup_directory root parent_stat;
                             cleanup_directory captured (Unix.fstat folder)] in
                deleting := true;
                match Cleanup.remove_observed chain with
                | Ok Removed -> true
                | Ok Already_absent -> false
                | Error detail ->
                    Log.Misc.warn "unfinished retirement of %s at %s: %s" name captured detail;
                    false))))
  in
  try Fs_compat_internal.Capability_leaf.is_valid name && run ()
  with Unix.Unix_error _ | Sys_error _ | End_of_file -> false
