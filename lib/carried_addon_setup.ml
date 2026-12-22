open Result.Syntax

type scope = Every_carried | Declared

type host_packages = Write_host_packages | Skip_host_packages

type image_outcome = Built | Already_built

type image = { image : string; image_outcome : image_outcome }

type installed = {
  manifest_path : string;
  folder : Lane_addon_carried.folder_outcome;
  image : image option;
}

type failure =
  | Folder of Lane_addon_carried.install_error
  | Manifest_unloadable of { path : string; reason : string }
  | Image_not_built of { image : string; reason : string }

type report = { package : Lane_addon_carried.id; result : (installed, failure) result }

type outcome = {
  reports : report list;
  not_requested : Lane_addon_carried.id list;
  unread : Lane_addon_config.issue list;
  pruned : string list;
}

type error =
  | Base_path_not_absolute of string

let io_detail = function
  | Unix.Unix_error (error, call, arg) -> call ^ " " ^ arg ^ ": " ^ Unix.error_message error
  | Sys_error message -> message
  | exn -> raise exn

let status_detail = function
  | Unix.WEXITED code -> Printf.sprintf "exited with %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "was killed by signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "was stopped by signal %d" signal

(* [docker image inspect] prints the labels as a JSON object, or null for an
   image without labels. Anything but this label with [digest] means build:
   an absent image, an engine that does not answer, another label. The
   build that follows reports what is wrong. *)
let holds_label ~docker ~image digest =
  match
    With_process.with_process_args_in docker
      [| docker; "image"; "inspect"; "--format"; "{{json .Config.Labels}}"; image |]
      In_channel.input_all
  with
  | raw, Unix.WEXITED 0 ->
    (match Lane_addon_engine.image_label_of_inspect ~name:Lane_addon_carried.image_label raw with
     | Ok (Some value) -> String.equal value digest
     | Ok None | Error _ -> false)
  | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> false
  | exception (Unix.Unix_error _ | Sys_error _) -> false

let write_context context files =
  List.iter (fun (file : Lane_addon_carried.file) ->
      Out_channel.with_open_bin (Filename.concat context file.path)
        (fun channel -> Out_channel.output_string channel file.contents))
    files

(* The context holds the image inputs and nothing else, laid out as the
   Dockerfile reads them, so the label names everything the image is built
   from. [--quiet] leaves the terminal to docker's errors. *)
let build ~docker ~image (inputs : Lane_addon_carried.image) =
  let digest = inputs.Lane_addon_carried.image_digest in
  if holds_label ~docker ~image digest then Ok Already_built
  else
    match Filename.temp_dir "masc-exact-image-" "" with
    | exception Sys_error reason -> Error (Image_not_built { image; reason })
    | context ->
      let result =
        match
          write_context context inputs.Lane_addon_carried.inputs;
          With_process.with_process_args_in docker
            [| docker; "build"; "--quiet"; "--label"; Lane_addon_carried.image_label ^ "=" ^ digest;
               "--tag"; image; context |]
            In_channel.input_all
        with
        | _, Unix.WEXITED 0 -> Ok Built
        | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ as status) ->
          Error (Image_not_built { image; reason = "docker build " ^ status_detail status })
        | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
          Error (Image_not_built { image; reason = io_detail exn })
      in
      (* The context is in the system's temporary directory and holds only
         carried files. One that cannot be removed is left to the system. *)
      (match Fs_compat.remove_tree context with
       | () -> ()
       | exception (Unix.Unix_error _ | Sys_error _) -> ());
      result

let install ~docker ~packages id =
  let* manifest_path, folder = Lane_addon_carried.install ~packages id
    |> Result.map_error (fun error -> Folder error) in
  let* observed = Lane_addon_carried.observe_manifest ~packages id
    |> Result.map_error (fun (failure : Lane_addon_manifest.refusal) ->
        Manifest_unloadable { path = manifest_path; reason = Lane_addon_manifest.error_to_string failure.error }) in
  let+ image = match observed.package.execution with
    | Lane_addon_types.Host_process _ -> Ok None
    | Lane_addon_types.Container container ->
      let image = container.Lane_addon_types.image in
      let+ image_outcome = match container.Lane_addon_types.runtime, Lane_addon_carried.image id with
        | Lane_addon_types.Docker, Some inputs -> build ~docker ~image inputs
        | Lane_addon_types.Docker, None ->
          Error (Image_not_built { image; reason = "the package carries no Dockerfile" })
        | Lane_addon_types.Apple_container, (Some _ | None) ->
          Error (Image_not_built { image; reason = "the package runs on Apple container; this setup builds Docker images" }) in
      Some ({ image; image_outcome } : image) in
  { manifest_path; folder; image }

(* RFC server-carries-its-machine-addon-packages 3.4: a package that runs on
   the host is written only by an install that put its worker beside MASC, so
   an install without the worker never pairs a new package with an older
   worker. masc-addon-worker is always installed with masc, so its packages
   are written without the request (Lane_addon_carried.needs_host_packages).
   A manifest that does not read is installed, and the install reports why. *)
let not_requested ~host_packages id =
  match host_packages with
  | Skip_host_packages -> Lane_addon_carried.needs_host_packages id
  | Write_host_packages -> false

(* The packages an install writes whether or not a declaration names them
   yet, so the Dashboard's first webhook or signal module finds its folder.
   Their worker, masc-addon-worker, is installed with every masc from the
   same build (add-on OCaml RFC #60623 §3), so writing them never pairs a new
   package with an older worker, which RFC
   server-carries-its-machine-addon-packages 3.4 guards against. *)
let written_by_every_install id =
  not (Lane_addon_carried.needs_host_packages id)
  && match Lane_addon_carried.runs_on_host id with
     | Ok false -> false
     | Ok true | Error _ -> true (* let installation report an invalid manifest *)

let selected (references : Lane_addon_config.package_references) = function
  | Every_carried -> Lane_addon_carried.all, []
  | Declared ->
      List.filter (fun id -> written_by_every_install id || List.mem id references.carried)
        Lane_addon_carried.all, references.unread

let binding_directory = function
  | `Assoc fields ->
      let* () = Lane_addon_json.unique fields in
      let* phase = List.assoc_opt "phase" fields |> Option.to_result ~none:"missing binding phase" in
      let* phase = Lane_addon_types.phase_of_json phase in
      (match phase with
       | Detached -> Ok None
       | Attached | Observing | Failed _ | Detaching ->
           match List.assoc_opt "package" fields with
           | Some (`Assoc package) ->
               let* () = Lane_addon_json.unique package in
               (match List.assoc_opt "directory" package with
                | Some (`String path) when not (Filename.is_relative path) -> Ok (Some path)
                | _ -> Error "missing absolute package directory")
           | _ -> Error "missing binding package")
  | _ -> Error "expected binding object"

let bound_directories ~base_path =
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let store = Lane_addon_store.create ~root:(Lane_addon_store.directory ~masc_dir) in
  let* records = Lane_addon_store.bindings store in
  let+ paths = Lane_addon_json.traverse binding_directory records in
  List.filter_map Fun.id paths

(* A reference uses every directory on the way to its target. For example,
   [link/../lane.toml] needs the link target even though its final parent
   is elsewhere. Follow the filesystem's interpretation of each component.
   A missing or unreadable target cannot authorize pruning. *)
let referenced_directories ~manifests ~bindings =
  let paths = Hashtbl.create 16 and protected = Hashtbl.create 16 in
  let rec visit path =
    if not (Hashtbl.mem paths path) then (
      Hashtbl.add paths path ();
      let stat = Unix.stat path in
      if stat.st_kind = Unix.S_DIR then Hashtbl.replace protected (stat.st_dev,stat.st_ino) ();
      let parent = Filename.dirname path in
      if not (String.equal parent path) then visit parent;
      if (Unix.lstat path).st_kind = Unix.S_LNK then (
        let target = Unix.readlink path in
        visit (if Filename.is_relative target then Filename.concat parent target else target)))
  in
  let add kind path =
    if (Unix.stat path).st_kind <> kind then raise End_of_file;
    visit path in
  List.iter (add Unix.S_REG) manifests;
  List.iter (add Unix.S_DIR) bindings;
  fun (stat : Unix.stats) -> Hashtbl.mem protected (stat.st_dev,stat.st_ino)

let rec validate_removable_subtree ~expected_uid path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> false
  | stat when stat.Unix.st_uid <> expected_uid -> false
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_REG -> true
     | Unix.S_DIR ->
       (match Sys.readdir path with
        | exception (Sys_error _ | Unix.Unix_error _) -> false
        | entries ->
          Array.for_all
            (fun name -> validate_removable_subtree ~expected_uid (Filename.concat path name))
            entries)
     | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> false)

let rec remove_validated_tree ~expected_uid path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | exception Unix.Unix_error _ -> false
  | stat when stat.Unix.st_uid <> expected_uid -> false
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_REG ->
       (match Unix.unlink path with
        | () -> true
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
        | exception Unix.Unix_error _ -> false)
     | Unix.S_DIR ->
       let writable = stat.Unix.st_perm lor 0o700 in
       let chmod_ok =
         if stat.Unix.st_perm = writable then true
         else
           (try Unix.chmod path writable; true
            with Unix.Unix_error _ -> false)
       in
       if not chmod_ok then false
       else
         (match Sys.readdir path with
          | exception (Sys_error _ | Unix.Unix_error _) -> false
          | entries ->
            let children_ok =
              Array.for_all
                (fun name -> remove_validated_tree ~expected_uid (Filename.concat path name))
                entries
            in
            if not children_ok then false
            else
              (match Unix.rmdir path with
               | () -> true
               | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
               | exception Unix.Unix_error _ -> false))
     | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> false)

let prune_superseded_carried_packages ~base_path ~packages
    ~(references : Lane_addon_config.package_references) reports =
  let installed = List.filter_map (fun (report : report) ->
    match report.result with
    | Error _ -> None
    | Ok release -> Some (report.package, Filename.dirname release.manifest_path)) reports in
  let previous entry =
    Option.bind (Lane_addon_carried.package_of_folder entry) (fun id ->
      match List.assoc_opt id installed with
      | Some current when not (String.equal entry (Filename.basename current)) ->
          Some (Filename.concat packages entry)
      | Some _ | None -> None)
  in
  try
    if (Unix.lstat packages).st_kind <> Unix.S_DIR then []
    else match Sys.readdir packages |> Array.to_list |> List.filter_map previous with
    | [] -> []
    | candidates ->
        match bound_directories ~base_path with
        | Error _ -> []
        | Ok bindings ->
            let protected = referenced_directories ~manifests:references.manifests ~bindings in
            let expected_uid = Unix.geteuid () in
            List.filter (fun path ->
              let stat = Unix.lstat path in
              stat.st_kind = Unix.S_DIR && stat.st_uid = expected_uid
              && not (protected stat)
              && validate_removable_subtree ~expected_uid path
              && references.current ()
              && bound_directories ~base_path = Ok bindings
              && remove_validated_tree ~expected_uid path) candidates
            |> List.sort String.compare
  with Unix.Unix_error _ | Sys_error _ | End_of_file -> []

let run ~base_path ~docker ~scope ~host_packages =
  if Filename.is_relative base_path then Error (Base_path_not_absolute base_path)
  else
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    let references = Lane_addon_config.package_references
        ~directory:(Lane_addon_config.directory ~config_root) in
    let chosen, unread = selected references scope in
    let skipped, written = List.partition (not_requested ~host_packages) chosen in
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let reports = List.map (fun id -> { package = id; result = install ~docker ~packages id }) written in
    let pruned = prune_superseded_carried_packages ~base_path ~packages ~references reports in
    Ok { reports; not_requested = skipped; unread; pruned }

let error_message = function
  | Base_path_not_absolute path -> "the base path is not absolute: " ^ path

(* The two installers share this command. Only the account's own installed
   executable can opt a workspace in. Do not discover commands in a
   checkout, a Lane declaration, the invoking environment or PATH. *)
let refresh_operator_addons ~home ~executable ~base_path =
  let uid = Unix.geteuid () in
  let local = Filename.concat home ".local" in
  let bin = Filename.concat local "bin" in
  let program = Filename.concat bin "masc-operator-addon-setup" in
  let selection = program ^ ".workspace" in
  let trusted_directory path =
    let st = Unix.lstat path in
    st.st_kind = Unix.S_DIR && st.st_uid = uid && st.st_perm land 0o022 = 0
  in
  let trusted_file path mode =
    let st = Unix.lstat path in
    st.st_kind = Unix.S_REG && st.st_uid = uid && st.st_nlink = 1 && st.st_perm = mode
  in
  let current = Filename.concat bin "masc" in
  let releases = Filename.concat bin ".masc-releases" in
  let active_installation () =
    let actual = Unix.realpath executable in
    let release = Filename.dirname actual in
    if String.equal actual current then Some actual
    else if String.equal (Filename.dirname release) releases &&
            String.equal (Filename.basename actual) "masc" then
      (match Unix.realpath current with
       | path -> if String.equal actual path then Some actual else None
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None)
    else None
  in
  let trusted_installation actual =
    let release = Filename.dirname actual in
    let file = Unix.lstat actual in
    let regular = file.st_kind = Unix.S_REG && file.st_uid = uid && file.st_perm land 0o022 = 0 in
    regular &&
    (String.equal current actual ||
     (* release-dashboard-bundle.py publishes the active copy through a
        link. The directory name identifies the release receipt. *)
     (trusted_directory releases && trusted_directory release &&
      let receipt = Filename.concat release "release.json" in
      let info = Unix.lstat receipt in
      info.st_kind = Unix.S_REG && info.st_uid = uid && info.st_perm land 0o022 = 0 &&
      String.equal (Filename.basename release)
        (In_channel.with_open_bin receipt In_channel.input_all
         |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex)))
  in
  let rec wait pid =
    match Unix.waitpid [] pid with
    | _, Unix.WEXITED 0 -> Ok ()
    | _, ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status) ->
      Error (program ^ " " ^ status_detail status)
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait pid
  in
  try
    if Filename.is_relative home || Filename.is_relative base_path
    then Ok ()
    else
      match active_installation () with
      | None -> Ok ()
      | Some actual ->
        match Unix.lstat selection with
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
        | _ ->
          if not (List.for_all trusted_directory [home; local; bin] && trusted_file selection 0o600)
          then Error "the operator Add-on registration is not private to the installing account"
          else
            let workspace = Unix.realpath base_path in
            let requested = In_channel.with_open_bin selection In_channel.input_all in
            if not (String.equal requested (workspace ^ "\n")) then Ok ()
            else if not (trusted_installation actual)
            then Error "the active MASC binary or its release receipt failed verification"
            else if not (trusted_file program 0o700)
            then Error "the registered operator Add-on setup must be an owner-only executable"
            else
              let argv = [| program; "--base-path"; workspace |] in
              let env = [| "HOME=" ^ home; "PATH=/usr/bin:/bin"; "LANG=en_US.UTF-8" |] in
              let input = Unix.openfile "/dev/null" [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
              let pid = Fun.protect ~finally:(fun () -> Unix.close input) (fun () ->
                Unix.create_process_env program argv env input Unix.stdout Unix.stderr) in
              wait pid
  with (Unix.Unix_error _ | Sys_error _) as exn -> Error (io_detail exn)

let folder_word = function
  | Lane_addon_carried.Written -> "written"
  | Lane_addon_carried.Already_installed -> "already installed"

let image_word = function Built -> "built" | Already_built -> "already built"

let failure_message id = function
  | Folder error -> Lane_addon_carried.install_error_to_string id error
  | Manifest_unloadable { path; reason } -> Printf.sprintf "%s does not load: %s" path reason
  | Image_not_built { image; reason } -> Printf.sprintf "image %s was not built: %s" image reason

let report_line { package; result } =
  let name = Lane_addon_carried.name package in
  match result with
  | Ok { manifest_path; folder; image = Some { image; image_outcome } } ->
    Printf.sprintf "%s: %s %s, image %s %s" name (Filename.dirname manifest_path)
      (folder_word folder) image (image_word image_outcome)
  | Ok { manifest_path; folder; image = None } ->
    Printf.sprintf "%s: %s %s, runs on the host" name (Filename.dirname manifest_path)
      (folder_word folder)
  | Error failure -> Printf.sprintf "%s: %s" name (failure_message package failure)

let not_requested_line id =
  Printf.sprintf "%s: not written; it runs on the host, and --host-packages writes it from an \
                  install that puts its worker beside masc" (Lane_addon_carried.name id)

let unread_line (issue : Lane_addon_config.issue) =
  Printf.sprintf "%s was not read: %s" issue.source_path issue.message

let pruned_line path =
  Printf.sprintf "pruned superseded carried package: %s" path
