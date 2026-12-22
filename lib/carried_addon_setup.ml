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
let written_by_every_install = function
  | Lane_addon_carried.Webhook -> true (* masc-addon-worker webhook *)
  | Lane_addon_carried.Camera -> true (* masc-addon-worker camera *)
  | Lane_addon_carried.Operator_quiz -> true (* masc-addon-worker operator-quiz *)
  | Lane_addon_carried.Signal_triggers -> true (* masc-addon-worker signal-triggers *)
  (* A container package costs a Docker image build. *)
  | Lane_addon_carried.Candle_appraiser -> false
  (* Their workers are installed only on request (--host-packages). *)
  | Lane_addon_carried.Dos_machine_host -> false
  | Lane_addon_carried.Msx_machine_host -> false

(* The declarations are read where the server reads them. [Declared] adds
   the packages every install writes, in Lane_addon_carried.all order. *)
let selected ~base_path = function
  | Every_carried -> (Lane_addon_carried.all, [])
  | Declared ->
    let resolution = Config_dir_resolver.resolve_for_base_path ~base_path in
    let declared, unread =
      match resolution.Config_dir_resolver.status with
      | Config_dir_resolver.Missing_status -> ([], [])
      | Config_dir_resolver.Ready | Config_dir_resolver.Warn ->
        Lane_addon_config.declared_carried
          ~directory:(Lane_addon_config.directory ~config_root:resolution.config_root.path) in
    (List.filter (fun id -> written_by_every_install id || List.mem id declared) Lane_addon_carried.all,
     unread)

let normalize_dir path =
  if String.length path > 1 && Filename.check_suffix path Filename.dir_sep
  then String.sub path 0 (String.length path - 1)
  else path

let collapse_lexical path =
  let is_abs = String.length path > 0 && path.[0] = '/' in
  let parts = String.split_on_char '/' path in
  let stack =
    List.fold_left
      (fun acc seg ->
         match seg with
         | "" | "." -> acc
         | ".." ->
           (match acc with
            | top :: rest when not (String.equal top "..") -> rest
            | [] | _ :: _ -> if is_abs then acc else ".." :: acc)
         | seg -> seg :: acc)
      []
      parts
    |> List.rev
  in
  if is_abs then "/" ^ String.concat "/" stack
  else if stack = [] then "."
  else String.concat "/" stack

let realpath_opt path =
  match Unix.realpath path with
  | resolved -> Some (normalize_dir resolved)
  | exception Unix.Unix_error _ -> None

let with_realpath path =
  let p = normalize_dir path in
  match realpath_opt p with
  | None -> [ p ]
  | Some r -> if String.equal r p then [ p ] else [ p; r ]

let path_is_equal_or_prefix ~dir path =
  String.equal path dir || String.starts_with ~prefix:(dir ^ Filename.dir_sep) path

let is_hex12 s =
  String.length s = 12
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) s

let is_carried_package_folder_name entry =
  entry <> "" && entry.[0] <> '.'
  && not (String.contains entry '/')
  && List.exists
       (fun id ->
          let prefix = Lane_addon_carried.name id ^ "-" in
          if not (String.starts_with ~prefix entry) then false
          else
            let plen = String.length prefix in
            let rest = String.sub entry plen (String.length entry - plen) in
            match String.rindex_opt rest '-' with
            | None -> false
            | Some idx ->
              let rev = String.sub rest 0 idx in
              let hex = String.sub rest (idx + 1) (String.length rest - idx - 1) in
              rev <> "" && is_hex12 hex)
       Lane_addon_carried.all

let read_toml_file_nofollow path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> None
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_REG ->
       (try
          let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 in
          let channel = Unix.in_channel_of_descr fd in
          Fun.protect
            ~finally:(fun () -> close_in_noerr channel)
            (fun () ->
               let fstat = Unix.fstat fd in
               if fstat.Unix.st_kind <> Unix.S_REG
                  || fstat.Unix.st_dev <> stat.Unix.st_dev
                  || fstat.Unix.st_ino <> stat.Unix.st_ino
               then None
               else Some (In_channel.input_all channel))
        with
        | Unix.Unix_error _ | Sys_error _ | End_of_file -> None)
     | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> None)

let parse_toml_table bytes =
  match Otoml.Parser.from_string_result bytes with
  | Ok (Otoml.TomlTable fields) -> Some fields
  | Ok
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
      | Otoml.TomlTableArray _ ) -> None
  | Error _ -> None
  | exception Otoml.Duplicate_key _ -> None

let collect_current_folders ~packages =
  let rec loop acc = function
    | [] -> Some acc
    | id :: rest ->
      (match Lane_addon_carried.folder ~packages id with
       | Error _ -> None
       | Ok folder -> loop (with_realpath folder @ acc) rest)
  in
  loop [] Lane_addon_carried.all

let collect_manifest_protected ~base_path =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let decl_dir = Lane_addon_config.directory ~config_root in
  match Unix.lstat decl_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some ([], [])
  | exception Unix.Unix_error _ -> None
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_DIR ->
       (match Sys.readdir decl_dir with
        | exception (Sys_error _ | Unix.Unix_error _) -> None
        | entries ->
          let rec loop dirs prefixes = function
            | [] -> Some (dirs, prefixes)
            | name :: rest ->
              if not (Filename.check_suffix name ".toml") then loop dirs prefixes rest
              else
                let path = Filename.concat decl_dir name in
                (match read_toml_file_nofollow path with
                 | None -> None
                 | Some bytes ->
                   (match parse_toml_table bytes with
                    | None -> None
                    | Some fields ->
                      (match List.assoc_opt "manifest_path" fields with
                       | None -> loop dirs prefixes rest
                       | Some (Otoml.TomlString raw_path) ->
                         if String.trim raw_path = "" then None
                         else (
                           let resolved =
                             if Filename.is_relative raw_path
                             then Filename.concat decl_dir raw_path
                             else raw_path
                           in
                           let collapsed = collapse_lexical resolved in
                           let real_dir =
                             match realpath_opt resolved with
                             | Some r -> [ Filename.dirname r ]
                             | None -> []
                           in
                           let dirs =
                             with_realpath (Filename.dirname resolved)
                             @ with_realpath (Filename.dirname collapsed)
                             @ real_dir @ dirs
                           in
                           let prefixes =
                             with_realpath resolved @ with_realpath collapsed @ prefixes
                           in
                           loop dirs prefixes rest)
                       | Some
                           ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
                           | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
                           | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
                           | Otoml.TomlTable _ | Otoml.TomlInlineTable _
                           | Otoml.TomlTableArray _ ) -> None)))
          in
          loop [] [] (Array.to_list entries))
     | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> None)

let collect_binding_protected ~base_path =
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let store = Lane_addon_store.create ~root:(Lane_addon_store.directory ~masc_dir) in
  match Lane_addon_store.bindings store with
  | Error _ -> None
  | Ok records ->
    let rec loop acc = function
      | [] -> Some acc
      | record :: rest ->
        (match record with
         | `Assoc fields ->
           (match List.assoc_opt "phase" fields with
            | None -> None
            | Some phase_json ->
              (match Lane_addon_types.phase_of_json phase_json with
               | Error _ -> None
               | Ok Lane_addon_types.Detached -> loop acc rest
               | Ok
                   ( Lane_addon_types.Attached
                   | Lane_addon_types.Observing
                   | Lane_addon_types.Failed _
                   | Lane_addon_types.Detaching ) ->
                 (match List.assoc_opt "package" fields with
                  | Some (`Assoc pkg_fields) ->
                    (match List.assoc_opt "directory" pkg_fields with
                     | Some (`String dir) when String.trim dir <> "" ->
                       loop (with_realpath dir @ with_realpath (collapse_lexical dir) @ acc) rest
                     | None
                     | Some
                         ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
                         | `String _ | `Assoc _ | `List _ ) -> None)
                  | None
                  | Some
                      ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
                      | `String _ | `List _ ) -> None)))
         | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None)
    in
    loop [] records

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

let prune_superseded_carried_packages ~base_path ~packages =
  let packages = normalize_dir packages in
  match Unix.lstat packages with
  | exception Unix.Unix_error _ -> []
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_DIR ->
       (match
          collect_current_folders ~packages,
          collect_manifest_protected ~base_path,
          collect_binding_protected ~base_path
        with
        | Some current_dirs, Some (manifest_dirs, manifest_paths), Some binding_dirs ->
          let protected_dirs = current_dirs @ manifest_dirs in
          let protected_prefixes = manifest_paths @ binding_dirs in
          (match Sys.readdir packages with
           | exception (Sys_error _ | Unix.Unix_error _) -> []
           | entries ->
             let expected_uid = Unix.geteuid () in
             Array.fold_left
               (fun removed entry ->
                  if not (is_carried_package_folder_name entry) then removed
                  else
                    let cand_path = Filename.concat packages entry in
                    match Unix.lstat cand_path with
                    | exception Unix.Unix_error _ -> removed
                    | cstat ->
                      (match cstat.Unix.st_kind with
                       | Unix.S_DIR when cstat.Unix.st_uid = expected_uid ->
                         let cand_variants = with_realpath cand_path in
                         let protected =
                           List.exists
                             (fun cv -> List.exists (String.equal cv) protected_dirs)
                             cand_variants
                           || List.exists
                                (fun cv ->
                                   List.exists
                                     (fun target -> path_is_equal_or_prefix ~dir:cv target)
                                     protected_prefixes)
                                cand_variants
                         in
                         if protected then removed
                         else if validate_removable_subtree ~expected_uid cand_path
                                 && remove_validated_tree ~expected_uid cand_path
                         then cand_path :: removed
                         else removed
                       | Unix.S_DIR | Unix.S_REG | Unix.S_LNK | Unix.S_CHR
                       | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> removed))
               []
               entries
             |> List.sort String.compare)
        | None, _, _ | _, None, _ | _, _, None -> [])
     | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> [])

let run ~base_path ~docker ~scope ~host_packages =
  if Filename.is_relative base_path then Error (Base_path_not_absolute base_path)
  else
    let chosen, unread = selected ~base_path scope in
    let skipped, written = List.partition (not_requested ~host_packages) chosen in
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let reports = List.map (fun id -> { package = id; result = install ~docker ~packages id }) written in
    let pruned = prune_superseded_carried_packages ~base_path ~packages in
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
