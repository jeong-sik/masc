module Native = Native_file_change
module Path = Server_verification_path
module Inputs = Rocq_inputs

(* A directory's mtime changes on unrelated build output. Its input
   roster records only bindings that can change the reader's decision. *)
type roster = (Inputs.entry * int * int * Unix.file_kind * int) list
type check =
  | Content
  | Guard of (string * Path.t) list
  | Roster of string * Inputs.directory * roster
type t = (Native.target * check) list

let equal (left : t) right = left = right
let identity (target : Native.target) = target.device, target.inode

let targets plan =
  List.map fst plan
  |> List.sort_uniq (fun a b -> Stdlib.compare (identity a) (identity b))
;;

let read f =
  match f () with
  | value -> Ok value
  | exception Unix.Unix_error (error, _, _) -> Error error
  | exception Sys_error _ -> Error Unix.EIO
;;

let existing stat path =
  match stat path with
  | info -> Some info
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None
;;

let members root directory =
  match Inputs.members ~root directory with
  | Ok entries -> entries
  | Error _ -> raise (Unix.Unix_error (Unix.EIO, "input directory", Inputs.relative directory))
;;

let roster entries =
  List.map (fun (entry, (stat : Unix.stats)) ->
    entry, stat.st_dev, stat.st_ino, stat.st_kind, stat.st_perm) entries
  |> List.sort Stdlib.compare
;;

let scan () = read @@ fun () ->
  let root = Dashboard_rocq.source_root () in
  let absolute = Filename.concat root in
  let bindings = ref [] in
  let add kind path (stat : Unix.stats) check =
    let target = {Native.path; kind; device = stat.st_dev; inode = stat.st_ino} in
    bindings := (target, check) :: !bindings
  in
  let guard directory info paths =
    let guards = List.map (fun path -> path, Path.observe path) (directory :: paths) in
    add Native.Directory directory info (Guard guards)
  in
  (* The launch parent can use system aliases such as /var. At the
     checkout itself, use lstat and stop at any missing or wrong kind. *)
  let ancestor ~guards path =
    match existing Unix.stat path with
    | Some info when info.st_kind = Unix.S_DIR ->
      add Native.Directory (Unix.realpath path) info (Guard ((path, Path.observe path) :: guards))
    | None | Some _ -> ()
  in
  let parent = Filename.dirname root in
  Path.protect ~add:ancestor parent;
  ancestor ~guards:[root, Path.observe root] parent;
  let rec leaf directory info = function
    | [] -> false
    | path :: rest ->
      guard directory info [path];
      match existing Unix.lstat path, rest with
      | Some stat, [] when stat.st_kind = Unix.S_REG ->
        add Native.File path stat Content;
        true
      | Some stat, _ :: _ when stat.st_kind = Unix.S_DIR -> leaf path stat rest
      | None, _ | Some _, _ -> false
  in
  let rec visit dir info =
    let path = absolute (Inputs.relative dir) in
    let entries = members root dir in
    guard path info [];
    add Native.Directory path info (Roster (root, dir, roster entries));
    List.iter (fun (entry, stat) ->
      match entry with
      | Inputs.Folder child -> visit child stat
      | Source name -> add Native.File (absolute name) stat Content
      | Blocker _ -> ()) entries
  in
  (match existing Unix.lstat root with
   | Some info when info.st_kind = Unix.S_DIR ->
     let observe path =
       match Fs_compat.owned_directory_paths ~ownership_root:root path with
       | Ok paths -> leaf root info paths
       | Error _ -> raise (Unix.Unix_error (Unix.EINVAL, "source path", path))
     in
     let registry = observe (absolute Rocq_registry.registry_path) in
     let report = observe (Dashboard_rocq.report_path ~root) in
     if registry && report then begin
       (* The reader opens control files by their fixed paths. On a
          case-insensitive filesystem readdir can spell them differently. *)
       List.iter (fun name ->
         if not (String.equal name Rocq_registry.registry_path)
         then ignore (observe (absolute name))) Rocq_registry.control_files;
       List.iter (fun dir ->
         let path = absolute (Inputs.relative dir) in
         guard root info [path];
         match existing Unix.lstat path with
         | Some stat when stat.st_kind = Unix.S_DIR -> visit dir stat
         | None | Some _ -> ()) Inputs.roots
     end
   | None | Some _ -> ());
  List.sort_uniq Stdlib.compare !bindings
;;

let drift plan changed = read @@ fun () ->
  let affected = List.map identity changed in
  List.exists (fun (target, check) ->
    List.mem (identity target) affected &&
    match check with
    | Content -> false
    | Guard guards -> Path.changed guards
    | Roster (root, directory, before) -> roster (members root directory) <> before)
    plan
;;
