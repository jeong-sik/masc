module Native = Native_file_change
type error =
  | Native of Native.error
  | Inventory of Dashboard_tla_specs.scan_error
  | Filesystem of Unix.error
let error_detail = function
  | Native error -> Native.error_to_string error
  | Inventory { error; path = _ } -> "source inventory: " ^ Unix.error_message error
  | Filesystem error -> "source watch topology: " ^ Unix.error_message error
;;

module Worker = Server_verification_watch.Make (struct
  type t = error
  let native error = Native error
  let describe = error_detail
end)
include Worker

type topic = Sse_event.Types.dashboard_observation_topic
type access = Metadata_only | Readable_directory | Access_denied of Unix.error
type path_binding =
  | Absent
  | Symbolic_link of (int * int) * int * string
  | Bound of (int * int) * Unix.file_kind * int * access
(* Spec directories discover names; result log paths already come from the
   inventory. Ancestors retain coverage for rebinding, not roster discovery. *)
type directory_role = Path_guard | Spec_roster
type binding = {
  target : Native.target;
  topics : topic list;
  role : directory_role;
  guards : (string * path_binding) list;
}
type plan = binding list

let both : topic list = [ `Verification_specs; `Tlc_results ]

let path_binding path =
  match Unix.lstat path with
  | status when status.Unix.st_kind = Unix.S_LNK ->
    Symbolic_link ((status.st_dev, status.st_ino), status.st_perm, Unix.readlink path)
  | status ->
    let access =
      if status.Unix.st_kind <> Unix.S_DIR then Metadata_only
      else match Unix.access path [Unix.R_OK; Unix.X_OK] with
        | () -> Readable_directory
        | exception Unix.Unix_error (error, _, _) -> Access_denied error in
    Bound ((status.st_dev, status.st_ino), status.st_kind, status.st_perm, access)
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Absent
;;

let guards_changed bindings =
  match List.exists (fun binding ->
    List.exists (fun (path, before) -> path_binding path <> before) binding.guards) bindings with
  | changed -> Ok changed
  | exception Unix.Unix_error (error, _, _) -> Error (Filesystem error)
  | exception Sys_error _ -> Error (Filesystem Unix.EIO)
;;

let build_plan
    (inventory : unit -> (Dashboard_tla_specs.source_inventory, Dashboard_tla_specs.scan_error) result)
    : (plan, error) result =
  match inventory () with
  | Error error -> Error (Inventory error)
  | Ok inventory ->
    match
      let bindings = Hashtbl.create 32 in
      let stat path =
        match Unix.stat path with
        | status -> Some status
        | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None
      in
      let add ?(role = Path_guard) ?(guards = []) ~kind ~topics path =
        match stat path with
        | None -> ()
        | Some status when kind = Native.Directory && status.Unix.st_kind <> Unix.S_DIR -> ()
        | Some _ ->
          let guards = if kind = Native.Directory
            then (path, path_binding path) :: guards else guards in
          let path = Unix.realpath path in
          let status = Unix.stat path in
          let identity = status.st_dev, status.st_ino in
          let target = { Native.path; kind; device = status.st_dev; inode = status.st_ino } in
          (match Hashtbl.find_opt bindings identity with
           | None -> Hashtbl.add bindings identity
               { target; topics; role; guards = List.sort_uniq Stdlib.compare guards }
           | Some previous ->
             let target =
               if kind = Native.Directory then { target with kind = Native.Directory }
               else previous.target in
             let role = match role, previous.role with
               | Spec_roster, (Path_guard | Spec_roster)
               | Path_guard, Spec_roster -> Spec_roster
               | Path_guard, Path_guard -> Path_guard in
             Hashtbl.replace bindings identity
               { target; topics = List.sort_uniq Stdlib.compare (previous.topics @ topics);
                 role;
                 guards = List.sort_uniq Stdlib.compare (previous.guards @ guards) })
      in
      let rec guard seen_links path =
        let parent = Filename.dirname path in
        if not (String.equal parent path) then begin
          guard seen_links parent;
          add ~kind:Native.Directory ~topics:[]
            ~guards:[path, path_binding path] parent
        end;
        match Unix.lstat path with
        | status when status.st_kind = Unix.S_LNK ->
          let identity = status.st_dev, status.st_ino in
          if List.mem identity seen_links then raise (Unix.Unix_error (Unix.ELOOP, "watch path", path));
          let destination = Unix.readlink path in
          let destination = if Filename.is_relative destination then Filename.concat parent destination else destination in
          guard (identity :: seen_links) destination
        | status when status.st_kind = Unix.S_DIR -> add ~kind:Native.Directory ~topics:[] path
        | _ -> ()
        | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
      in
      let root path =
        let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
        guard [] path
      in
      root inventory.specs_directory;
      root inventory.results_directory;
      add ~kind:Native.Directory ~topics:[] ~role:Spec_roster inventory.specs_directory;
      List.iter root (inventory.spec_directories @ inventory.spec_files
                      @ inventory.cfg_files @ inventory.expected_log_files);
      List.iter (add ~kind:Native.Directory ~topics:[] ~role:Spec_roster) inventory.spec_directories;
      List.iter (add ~kind:Native.File ~topics:both) (inventory.spec_files @ inventory.cfg_files);
      List.iter (add ~kind:Native.File ~topics:[ `Tlc_results ]) inventory.expected_log_files;
      Ok (Hashtbl.fold (fun _ binding acc -> binding :: acc) bindings []
          |> List.sort (fun left right -> String.compare left.target.path right.target.path))
    with
    | result -> result
    | exception Unix.Unix_error (error, _, _) -> Error (Filesystem error)
    | exception Sys_error _ -> Error (Filesystem Unix.EIO)
;;

let start_with_inventory ~inventory ~after_directory_batch ~sw ~mono_clock ~report =
  let scan () = build_plan inventory in
  let inspect plan changed =
    let bindings = List.filter (fun binding -> List.mem binding.target changed) plan in
    let topics =
      List.concat_map (fun binding -> binding.topics) bindings
      |> List.sort_uniq Stdlib.compare in
    let directories = List.filter (fun binding -> binding.target.Native.kind = Native.Directory)
        bindings in
    let needs_inventory binding = match binding.role with
      | Spec_roster -> true
      | Path_guard -> false in
    match directories with
    | [] -> Ok (topics, false)
    | _ :: _ ->
      let drift = Eio_unix.run_in_systhread (fun () ->
        if List.exists needs_inventory directories
        then Result.map (fun after -> after <> plan) (scan ())
        else guards_changed directories) in
      after_directory_batch (List.map (fun binding -> binding.target) directories);
      Result.map (fun changed -> topics, changed) drift
  in
  Worker.start ~sw ~mono_clock ~report ~all:both ~scan ~equal:( = )
    ~targets:(List.map (fun binding -> binding.target)) ~inspect
;;

let start ~sw ~mono_clock ~report =
  start_with_inventory ~inventory:Dashboard_tla_specs.observation_source_inventory
    ~after_directory_batch:(fun _ -> ()) ~sw ~mono_clock ~report
;;

module For_testing = struct
  let start ~inventory ~after_directory_batch ~sw ~mono_clock ~report =
    start_with_inventory ~inventory ~after_directory_batch ~sw ~mono_clock ~report
end
