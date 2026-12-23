open Alcotest
open Masc
module Setup = Carried_addon_setup
module Carried = Lane_addon_carried

let write path bytes = Out_channel.with_open_bin path (fun channel -> output_string channel bytes)
let read path = In_channel.with_open_bin path In_channel.input_all
let state_variable = "MASC_TEST_DOCKER_STATE"

(* A Docker stand-in. [build] records the label it was given, under the
   tag, and the names of the files in its context; [image inspect] answers
   that label as Docker prints labels, or fails as for an absent image. Every
   call is logged. *)
let fake_docker = Printf.sprintf {|#!/bin/sh
state="$%s"
printf '%%s\n' "$1" >> "$state/calls"
key() { printf '%%s' "$1" | tr '/:' '__'; }
case "$1" in
  image)
    file="$state/$(key "$5")"
    [ -f "$file" ] || exit 1
    pair="$(cat "$file")"
    printf '{"%%s":"%%s"}\n' "${pair%%%%=*}" "${pair#*=}"
    ;;
  build)
    file="$state/$(key "$6")"
    printf '%%s' "$4" > "$file"
    ls "$7" > "$file.context"
    ;;
  *) exit 2 ;;
esac
|} state_variable

let state_key image = String.map (function '/' | ':' -> '_' | c -> c) image

let with_workspace f =
  let root = Filename.temp_dir "carried-addon-setup-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let state = Filename.concat root "docker-state" in
    Unix.mkdir state 0o700;
    let docker = Filename.concat root "docker" in
    write docker fake_docker;
    Unix.chmod docker 0o755;
    Unix.putenv state_variable state;
    f ~base_path:root ~docker ~state)

let reports ?(host_packages = Setup.Skip_host_packages) ~base_path ~docker () =
  match Setup.run ~base_path ~docker ~scope:Setup.Every_carried ~host_packages with
  | Ok outcome -> outcome.Setup.reports
  | Error error -> fail (Setup.error_message error)

let on_request = List.filter Carried.needs_host_packages Carried.all

let installed (report : Setup.report) =
  match report.result with
  | Ok installed -> installed
  | Error _ -> fail (Setup.report_line report)

let builds state =
  read (Filename.concat state "calls") |> String.split_on_char '\n'
  |> List.filter (String.equal "build") |> List.length

let installs_every_package_once () = with_workspace (fun ~base_path ~docker ~state ->
  let host_packages = Setup.Write_host_packages in
  let first = reports ~host_packages ~base_path ~docker () in
  check (list string) "one report per carried package, in order"
    (List.map Carried.name Carried.all) (List.map (fun (r : Setup.report) -> Carried.name r.package) first);
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let with_image = List.filter (fun id -> Carried.image id <> None) Carried.all in
  List.iter (fun (report : Setup.report) ->
      let name = Carried.name report.package in
      let done_ = installed report in
      check bool (name ^ " folder is written") true (done_.folder = Carried.Written);
      check bool (name ^ " is the folder a declaration reads") true
        (Carried.installed_manifest ~packages report.package = Ok done_.manifest_path);
      match done_.image, Carried.image report.package with
      | Some { image; image_outcome }, Some inputs ->
          check bool (name ^ " image is built") true (image_outcome = Carried_image_build.Built);
          let recorded = Filename.concat state (state_key image) in
          check string (name ^ " image is labelled with its inputs")
            (Carried.image_label ^ "=" ^ inputs.Carried.image_digest) (read recorded);
          check (list string) (name ^ " context holds exactly the image inputs")
            (List.map (fun (file : Carried.file) -> file.path) inputs.Carried.inputs)
            (read (recorded ^ ".context") |> String.split_on_char '\n' |> List.filter (( <> ) ""))
      | None, None ->
          check bool (name ^ " runs on the host") true (Carried.runs_on_host report.package = Ok true)
      | Some _, None | None, Some _ -> failf "%s: the image disagrees with its inputs" name)
    first;
  check int "every package with an image was built once" (List.length with_image) (builds state);
  List.iter (fun (report : Setup.report) ->
      let name = Carried.name report.package in
      let done_ = installed report in
      check bool (name ^ " folder is already installed") true (done_.folder = Carried.Already_installed);
      check bool (name ^ " image is already built, if it has one") true
        (match done_.image with
         | Some { image_outcome; image = _ } -> image_outcome = Carried_image_build.Already_built
         | None -> true))
    (reports ~host_packages ~base_path ~docker ());
  check int "a second run builds nothing" (List.length with_image) (builds state))

(* RFC server-carries-its-machine-addon-packages 3.4: a package that runs on
   the host is written only when the install says its worker is beside masc. *)
let host_packages_are_written_only_when_asked () = with_workspace (fun ~base_path ~docker ~state ->
  let packages = Config_dir_resolver.packages_dir ~base_path in
  check (list string) "DOS and MSX wait for the request" ["dos-machine-host"; "msx-machine-host"]
    (List.map Carried.name on_request);
  let with_masc = List.filter (fun id ->
      Carried.runs_on_host id = Ok true && not (Carried.needs_host_packages id)) Carried.all in
  check (list string) "masc-addon-worker runs these on the host"
    ["webhook"; "camera"; "operator-quiz"; "signal-triggers"; "trpg-table"]
    (List.map Carried.name with_masc);
  (match Setup.run ~base_path ~docker ~scope:Setup.Every_carried ~host_packages:Setup.Skip_host_packages with
   | Error error -> fail (Setup.error_message error)
   | Ok outcome ->
       check (list string) "without the request they are left out" (List.map Carried.name on_request)
         (List.map Carried.name outcome.Setup.not_requested);
       check bool "and get no report" true
         (List.for_all (fun (r : Setup.report) -> not (List.mem r.package on_request)) outcome.Setup.reports);
       (* Their worker comes with every masc, so it never meets an older one. *)
       List.iter (fun id ->
           check bool (Carried.name id ^ " is written without the request") true
             (List.exists (fun (r : Setup.report) -> r.package = id && Result.is_ok r.result)
                outcome.Setup.reports))
         with_masc);
  List.iter (fun id ->
      check bool (Carried.name id ^ " folder is not written") true
        (match Carried.installed_manifest ~packages id with
         | Error (Carried.Not_installed _) -> true
         | Ok _ | Error (Carried.Differs _ | Carried.Unverified _ | Carried.Carried_package_invalid _) -> false))
    on_request;
  let builds_before = builds state in
  let written = reports ~host_packages:Setup.Write_host_packages ~base_path ~docker () in
  List.iter (fun id ->
      let name = Carried.name id in
      match List.find_opt (fun (r : Setup.report) -> r.package = id) written with
      | None -> failf "%s was not reported" name
      | Some report ->
          let done_ = installed report in
          check bool (name ^ " folder is written when asked") true (done_.folder = Carried.Written);
          check bool (name ^ " has no image") true (done_.image = None);
          check bool (name ^ " is the folder a declaration reads") true
            (Carried.installed_manifest ~packages id = Ok done_.manifest_path))
    on_request;
  check int "a host package builds no image" builds_before (builds state))

let a_changed_folder_is_left_as_it_is () = with_workspace (fun ~base_path ~docker ~state:_ ->
  ignore (reports ~base_path ~docker ());
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let folder = match Carried.folder ~packages Carried.Candle_appraiser with
    | Ok folder -> folder | Error message -> fail message in
  let server = Filename.concat folder "server.py" in
  let changed = "# another worker\n" in
  write server changed;
  List.iter (fun (report : Setup.report) ->
      match report.package, report.result with
      | Carried.Candle_appraiser, Error (Setup.Folder (Carried.Folder_differs { detail; _ })) ->
          check string "the difference is named" "server.py has other bytes" detail
      | Carried.Candle_appraiser, (Ok _ | Error _) -> fail (Setup.report_line report)
      (* A changed folder stops only its own package. *)
      | ( Carried.Dos_machine_host | Carried.Msx_machine_host | Carried.Webhook | Carried.Camera
        | Carried.Operator_quiz | Carried.Signal_triggers | Carried.Trpg_table ), _ ->
          ignore (installed report))
    (reports ~host_packages:Setup.Write_host_packages ~base_path ~docker ());
  check string "the folder is not rewritten" changed (read server))

let without_docker_the_folders_are_still_written () = with_workspace (fun ~base_path ~docker:_ ~state:_ ->
  let packages = Config_dir_resolver.packages_dir ~base_path in
  List.iter (fun (report : Setup.report) ->
      let name = Carried.name report.package in
      (match report.result, Carried.image report.package with
       | Error (Setup.Image_not_built _), Some _ -> ()
       (* A host package has no image, so Docker does not matter to it. *)
       | Ok { image = None; _ }, None -> ()
       | (Ok _ | Error (Setup.Image_not_built _ | Setup.Folder _ | Setup.Manifest_unloadable _)), (Some _ | None) ->
           fail (Setup.report_line report));
      check bool (name ^ " folder is written") true
        (Result.is_ok (Carried.installed_manifest ~packages report.package)))
    (reports ~base_path ~docker:(Filename.concat base_path "no-docker-here") ()))

(* The packages masc-addon-worker runs, which every install writes. *)
let every_install = ["webhook"; "camera"; "operator-quiz"; "signal-triggers"; "trpg-table"]

let declared_installs_what_the_declarations_name () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let directory = Lane_addon_config.directory ~config_root in
  Fs_compat.mkdir_p directory;
  (* The config root reads as present once it holds keepers/, prompts/ or
     runtime.toml; the declarations folder alone does not make it one. *)
  Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  let declare file keys =
    write (Filename.concat directory file)
      (Printf.sprintf "id = %S\nrun_id = \"memory\"\n%s[binding]\nsources = []\n" file keys) in
  declare "appraiser.toml" "package = \"candle-appraiser\"\n";
  declare "placed.toml" "manifest_path = \"../elsewhere/lane.toml\"\n";
  declare "broken.toml" "package = 1\n";
  match Setup.run ~base_path ~docker ~scope:Setup.Declared ~host_packages:Setup.Skip_host_packages with
  | Error error -> fail (Setup.error_message error)
  | Ok { Setup.reports; unread; not_requested = _; pruned = _ } ->
      check (list string) "the container package a declaration names, and the five every install writes"
        (Carried.name Carried.Candle_appraiser :: every_install)
        (List.map (fun (report : Setup.report) -> Carried.name report.package) reports);
      List.iter (fun report -> ignore (installed report)) reports;
      check (list string) "a declaration whose package choice does not read is named"
        [Filename.concat directory "broken.toml"]
        (List.map (fun (issue : Lane_addon_config.issue) -> issue.source_path) unread))

(* A release install runs --declared before any module exists. The
   Dashboard's first webhook or signal module names a carried package, so its
   folder is written already; the container and DOS/MSX packages are not. *)
let declared_writes_the_worker_packages_with_no_declaration () =
  with_workspace (fun ~base_path ~docker ~state ->
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let written () =
    match Setup.run ~base_path ~docker ~scope:Setup.Declared ~host_packages:Setup.Skip_host_packages with
    | Error error -> fail (Setup.error_message error)
    | Ok { Setup.reports; unread; not_requested; pruned = _ } ->
        check int "nothing is unread" 0 (List.length unread);
        check (list string) "no DOS or MSX package is selected" [] (List.map Carried.name not_requested);
        List.iter (fun report -> ignore (installed report)) reports;
        List.map (fun (report : Setup.report) -> Carried.name report.package) reports in
  (* No config root at all. *)
  check (list string) "the five are written without a config root" every_install (written ());
  (* A config root whose declarations folder is empty. *)
  Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  Fs_compat.mkdir_p
    (Lane_addon_config.directory
       ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path));
  check (list string) "and with an empty declarations folder" every_install (written ());
  List.iter (fun id ->
      check bool (Carried.name id ^ " is found where a declaration looks") true
        (Result.is_ok (Carried.installed_manifest ~packages id)))
    (List.filter (fun id -> List.mem (Carried.name id) every_install) Carried.all);
  check bool "no image is built" false (Sys.file_exists (Filename.concat state "calls")))

let a_relative_base_path_is_refused () =
  match Setup.run ~base_path:"relative/workspace" ~docker:"docker" ~scope:Setup.Every_carried
          ~host_packages:Setup.Skip_host_packages with
  | Error (Setup.Base_path_not_absolute _) -> ()
  | Error (Setup.Setup_unavailable _) | Ok _ -> fail "a relative base path was used"

let operator_registration () = with_workspace (fun ~base_path ~docker:_ ~state ->
  let home = Unix.realpath base_path in
  let local = Filename.concat home ".local" in
  let bin = Filename.concat local "bin" in
  List.iter (fun path -> Unix.mkdir path 0o700) [local; bin];
  let executable = Filename.concat bin "masc" in
  let command = Filename.concat bin "masc-operator-addon-setup" in
  let selection = command ^ ".workspace" in
  let wanted = Filename.concat home "target space" in
  let receipt = Filename.concat wanted "registered" in
  Unix.mkdir wanted 0o700;
  write executable "";
  Unix.chmod executable 0o755;
  let run executable base_path =
    Setup.refresh_operator_addons ~home ~executable ~base_path
  in
  let ok = function Ok () -> () | Error message -> fail message in
  let refused = function Error _ -> () | Ok () -> fail "untrusted registration accepted" in
  write command
    "#!/bin/sh\nset -eu\ntest \"$1\" = --base-path\ntest -z \"${MASC_TEST_DOCKER_STATE:-}\"\nprintf %s \"$2\" > \"$2/registered\"\n";
  Unix.chmod command 0o700;
  ok (run executable wanted);
  check bool "without registration" false (Sys.file_exists receipt);
  write selection (Unix.realpath wanted ^ "\n");
  Unix.chmod selection 0o600;
  ok (run executable state);
  ok (run command wanted);
  check bool "other workspace" false (Sys.file_exists (Filename.concat state "registered"));
  check bool "other prefix" false (Sys.file_exists receipt);
  Unix.chmod command 0o755;
  refused (run executable wanted);
  Unix.chmod command 0o700;
  Unix.chmod selection 0o644;
  refused (run executable wanted);
  ok (run command wanted);
  Unix.unlink executable;
  ok (run command wanted);
  write executable "";
  Unix.chmod executable 0o755;
  Unix.chmod selection 0o600;
  Unix.chmod executable 0o775;
  refused (run executable wanted);
  Unix.chmod executable 0o755;
  check bool "no handoff on permission error" false (Sys.file_exists receipt);
  ok (run executable wanted);
  check string "one argument, selected workspace" (Unix.realpath wanted) (read receipt);
  Unix.unlink receipt;
  let releases = Filename.concat bin ".masc-releases" in
  Unix.mkdir releases 0o700;
  let release body =
    let dir = Filename.concat releases (Agent_core_sha256.hex body) in
    Unix.mkdir dir 0o700;
    let manifest = Filename.concat dir "release.json" in
    write manifest body;
    Unix.chmod manifest 0o600;
    let path = Filename.concat dir "masc" in
    write path "";
    Unix.chmod path 0o755;
    path
  in
  let last = release "old" in
  let current = release "current" in
  Unix.unlink executable;
  Unix.chmod selection 0o644;
  ok (run current wanted);
  Unix.symlink last executable;
  ok (run current wanted);
  Unix.chmod selection 0o600;
  Unix.unlink executable;
  Unix.symlink current executable;
  ok (run last wanted);
  check bool "inactive release cannot refresh" false (Sys.file_exists receipt);
  ok (run executable wanted);
  check string "current release symlink" (Unix.realpath wanted) (read receipt);
  Unix.unlink receipt;
  let manifest = Filename.concat (Filename.dirname current) "release.json" in
  Unix.chmod manifest 0o664;
  refused (run current wanted);
  Unix.chmod manifest 0o600;
  write manifest "changed";
  refused (run current wanted);
  ok (run current state);
  check bool "wrong release receipt" false (Sys.file_exists receipt);
  write manifest "current";
  write command "#!/bin/sh\nexit 42\n";
  refused (run executable wanted);
  Unix.unlink command;
  Unix.symlink executable command;
  refused (run executable wanted))

let nested_dirs_and_files_keep_readable_permissions_under_restrictive_umask () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
  let prev_umask = Unix.umask 0o077 in
  Fun.protect
    ~finally:(fun () -> ignore (Unix.umask prev_umask : int))
    (fun () ->
       let packages = Config_dir_resolver.packages_dir ~base_path in
       match Carried.install ~packages Carried.Operator_quiz with
       | Error err -> fail (Carried.install_error_to_string Carried.Operator_quiz err)
       | Ok (manifest_path, _) ->
         let folder = Filename.dirname manifest_path in
         let schemas_dir = Filename.concat folder "schemas" in
         check int "package folder is 0o755" 0o755 (Unix.lstat folder).Unix.st_perm;
         check int "nested schemas dir is 0o755" 0o755 (Unix.lstat schemas_dir).Unix.st_perm;
         let rec check_tree dir =
           Array.iter (fun name ->
               let path = Filename.concat dir name in
               let stat = Unix.lstat path in
               match stat.Unix.st_kind with
               | Unix.S_DIR ->
                 check int ("dir mode 0o755: " ^ name) 0o755 stat.Unix.st_perm;
                 check_tree path
               | Unix.S_REG ->
                 check int ("file mode 0o644: " ^ name) 0o644 stat.Unix.st_perm
               | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
                 fail ("unexpected non-regular entry in carried package: " ^ path))
             (Sys.readdir dir)
         in
         check_tree folder))

(* Executed by the stand-in builder in a different process. The second
   writer makes exactly one nonblocking attempt while installation is live. *)
let () =
  match Sys.argv with
  | [| _; "--check-package-writer"; lock_path |] ->
      (match File_lock_eio.try_with_durable_lock_observed ~lock_path (fun () -> ()) with
       | Lock_held_elsewhere -> exit 0
       | Lock_attempted _ -> exit 1)
  | _ -> ()

let excludes_another_installer ~linked () =
  with_workspace (fun ~base_path ~docker ~state ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let shared_root =
      if linked then (
        let physical = Filename.concat base_path "other-installation" in
        let target = Config_dir_resolver.packages_dir ~base_path:physical in
        Fs_compat.mkdir_p target;
        Fs_compat.mkdir_p (Filename.dirname packages);
        Unix.symlink target packages;
        target)
      else packages in
    let lock_path = File_lock_eio.lock_file_path shared_root in
    let retained = Filename.concat shared_root "camera-0.2-abcdefabcdef" in
    if linked then Fs_compat.mkdir_p retained;
    let builder = Filename.concat base_path "builder" in
    let blocked = Filename.concat state "competing-writer-blocked" in
    let command = String.concat " " (List.map Filename.quote
        [Unix.realpath Sys.executable_name; "--check-package-writer"; lock_path]) in
    write builder (Printf.sprintf
      "#!/bin/sh\nif [ \"$1\" = build ]; then %s && touch %s; fi\nexec %s \"$@\"\n"
      command (Filename.quote blocked) (Filename.quote docker));
    Unix.chmod builder 0o755;
    let installed = reports ~base_path ~docker:builder () in
    check bool "a successful install could exercise the builder" true
      (List.for_all (fun (report : Setup.report) -> Result.is_ok report.result) installed);
    check bool "the other process cannot own the package root concurrently" true
      (Sys.file_exists blocked);
    if linked then check bool "the referring workspace cannot retire a shared package" true
        (Sys.file_exists retained);
    match File_lock_eio.try_with_durable_lock_observed ~lock_path (fun () -> ()) with
    | Lock_attempted (Body_completed {release_error = None; _}) -> ()
    | _ -> fail "the package root must be available after cleanup")
;;

let rejects_a_replaced_installation_root ~linked () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let first = Filename.concat base_path "original" in
    let next = Filename.concat base_path "next" in
    Fs_compat.mkdir_p (Filename.dirname packages);
    if linked then (
      Fs_compat.mkdir_p first;
      Fs_compat.mkdir_p next;
      Unix.symlink first packages)
    else Fs_compat.mkdir_p packages;
    let builder = Filename.concat base_path "builder" in
    let quote = Filename.quote in
    let change =
      if linked then Printf.sprintf "unlink %s && ln -s %s %s"
          (quote packages) (quote next) (quote packages)
      else Printf.sprintf "mv %s %s && mkdir %s"
          (quote packages) (quote first) (quote packages) in
    let mark = Filename.concat base_path "changed" in
    write builder (Printf.sprintf
      "#!/bin/sh
if [ \"$1\" = build ] && [ ! -f %s ]; then %s && touch %s || exit 1; fi
exec %s \"$@\"
"
      (quote mark) change (quote mark) (quote docker));
    Unix.chmod builder 0o755;
    let outcome = Setup.run ~base_path ~docker:builder ~scope:Setup.Every_carried
        ~host_packages:Setup.Skip_host_packages in
    check bool "builder changed the installation root" true (Sys.file_exists mark);
    check bool "the installation did not complete for this workspace" true
      (match outcome with Error (Setup_unavailable _) -> true | _ -> false);
    check int "no releases admitted into the replacement root" 0 (Array.length (Sys.readdir packages)))
;;

let refuses_a_dangling_package_root () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let missing = Filename.concat base_path "unmounted" in
    Fs_compat.mkdir_p (Filename.dirname packages);
    Unix.symlink missing packages;
    let result = Setup.run ~base_path ~docker ~scope:Setup.Declared
        ~host_packages:Setup.Skip_host_packages in
    check bool "no writer can be established for the link" true (Result.is_error result);
    check bool "the target is not synthesized" false (Sys.file_exists missing))
;;

let refuses_setup_without_the_writer () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    Fs_compat.mkdir_p (File_lock_eio.lock_file_path packages);
    let result = Setup.run ~base_path ~docker ~scope:Setup.Declared
        ~host_packages:Setup.Skip_host_packages in
    check bool "setup refused" true (Result.is_error result);
    check bool "no unlocked publication" false (Sys.file_exists packages))
;;

let retired_tree_replacement ~nested () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let name = "camera-previous-222222222222" in
    let parent = Filename.concat packages name in
    let changing = if nested then Filename.concat parent "schemas" else parent in
    Fs_compat.mkdir_p changing;
    let old = Filename.concat changing "input.json" in
    write old "original";
    let saved = Filename.concat packages "saved" in
    let eligible _ =
      Unix.rename changing saved;
      Unix.mkdir changing 0o755;
      write old "replacement";
      true in
    let removed = Lane_addon_package_files.retire ~packages ~name ~eligible in
    check bool "a change after inspection cancels removal" false removed;
    check string "replacement survives" "replacement" (read old);
    check string "the displaced package is intact" "original" (read (Filename.concat saved "input.json")))
;;

let retained_package_after_capture ~reoccupied () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let name = "camera-previous-222222222222" in
    let parent = Filename.concat packages name in
    let file dir = Filename.concat dir "input.json" in
    Fs_compat.mkdir_p parent;
    Unix.chmod parent 0o755;
    write (file parent) "original";
    let original = (Unix.stat parent).st_ino in
    let isolated = ref None in
    let eligible stat =
      if Sys.file_exists parent then true
      else (
        let held = Sys.readdir packages |> Array.to_list
          |> List.find_map (fun entry ->
               let candidate = Filename.concat packages entry in
               if Sys.file_exists candidate && (Unix.stat candidate).st_ino = stat.Unix.st_ino
               then Some candidate else None) in
        Option.iter (fun path ->
          check int "access is limited while held" 0o700 (Unix.stat path).st_perm) held;
        isolated := held;
        if reoccupied then (
          Unix.mkdir parent 0o755;
          write (file parent) "new occupant");
        false) in
    check bool "a new reference cancels retirement" false
      (Lane_addon_package_files.retire ~packages ~name ~eligible);
    let held = match !isolated with Some path -> path | None -> fail "expected a private capture" in
    if reoccupied then (
      check string "preserve new occupant" "new occupant" (read (file parent));
      check string "retain original for inspection" "original" (read (file held));
      check int "captured source identity" original (Unix.stat held).st_ino;
      check int "the retained release recovers its mode" 0o755 (Unix.stat held).st_perm)
    else (
      check int "return the inspected directory" original (Unix.stat parent).st_ino;
      check string "original contents survive" "original" (read (file parent));
      check int "no empty staging area" 1 (Array.length (Sys.readdir packages))))
;;

let refuse_a_substituted_capture () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let name = "camera-previous-222222222222" in
    let original = Filename.concat packages name in
    let moved = Filename.concat base_path "relocated" in
    let contents path = Filename.concat path "item" in
    Fs_compat.mkdir_p original;
    write (contents original) "original";
    Unix.chmod original 0o755;
    let replaced = ref None in
    let eligible _ =
      if Sys.file_exists original then true
      else (
        let path = Filename.concat packages (Sys.readdir packages).(0) in
        Unix.rename path moved;
        Unix.mkdir path 0o755;
        write (contents path) "replacement";
        replaced := Some path;
        false) in
    check bool "retirement declined" false
      (Lane_addon_package_files.retire ~packages ~name ~eligible);
    check string "preserve the original package" "original" (read (contents moved));
    check int "restore the original mode" 0o755 (Unix.stat moved).st_perm;
    check bool "never publish a different package on rollback" false (Sys.file_exists original);
    check string "never move the substitute" "replacement" (read (contents (Option.get !replaced))))
;;

let preserve_a_replacement_after_capture () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let name = "camera-previous-222222222222" in
    let folder = Filename.concat packages name in
    let file = Filename.concat folder "input.json" in
    Fs_compat.mkdir_p folder;
    write file "previous";
    let eligible _ =
      if not (Sys.file_exists folder) then (
        Unix.mkdir folder 0o755;
        write file "new");
      true in
    check bool "remove only the observed release" true
      (Lane_addon_package_files.retire ~packages ~name ~eligible);
    check string "new release survives" "new" (read file))
;;

let retained_tree_keeps_permissions () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let name = "camera-previous-222222222222" in
    let parent = Filename.concat packages name in
    let folder = Filename.concat parent "schemas" in
    Fs_compat.mkdir_p folder;
    write (Filename.concat folder "input.json") "original";
    Unix.chmod folder 0o555;
    Fun.protect ~finally:(fun () -> Unix.chmod folder 0o755) (fun () ->
      let retire eligible = Lane_addon_package_files.retire ~packages ~name ~eligible in
      check bool "no removal when a reference appeared" false (retire (fun _ -> false));
      Unix.symlink base_path (Filename.concat parent "link");
      check bool "a linked child refuses the entire tree" false (retire (fun _ -> true));
      check int "unchanged permissions" 0o555 (Unix.stat folder).st_perm;
      check string "unchanged contents" "original" (read (Filename.concat folder "input.json"))))
;;

let referenced_link ~moved () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    let declarations = Lane_addon_config.directory ~config_root in
    let old = Filename.concat packages "camera-link-222222222222" in
    let target = Filename.concat old "nested" in
    let other = Filename.concat base_path "elsewhere" in
    List.iter Fs_compat.mkdir_p [target; declarations; other];
    List.iter (fun dir -> write (Filename.concat dir "lane.toml") "id = \"camera\"\n") [target; other];
    let alias = Filename.concat base_path "alias" in
    let bridge = Filename.concat declarations "bridge" in
    Unix.symlink (if moved then other else target) alias;
    Unix.symlink (alias ^ "/") bridge;
    let manifest = Filename.concat bridge "lane.toml" in
    write (Filename.concat declarations "camera.toml")
      "manifest_path = \"bridge/lane.toml\"\n";
    if moved then (
      let protected = Lane_addon_package_files.referenced_directories ~manifests:[manifest] ~bindings:[] in
      let candidate = Unix.stat old in
      check bool "no reference yet" false (protected candidate);
      Unix.unlink alias;
      Unix.symlink target alias;
      check bool "the same declaration now traverses this package" true (protected candidate))
    else (
      let result = Setup.run ~base_path ~docker ~scope:Setup.Declared
          ~host_packages:Setup.Skip_host_packages |> Result.get_ok in
      check (list string) "a nested target protects all package ancestors" [] result.pruned;
      check bool "linked manifest still resolves" true (Sys.file_exists manifest)))
;;

let retains_unreplaced_families () =
  with_workspace (fun ~base_path ~docker:_ ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let old name = Filename.concat packages (name ^ "-0.2-abcdefabcdef") in
    let skipped = old (Carried.name Carried.Dos_machine_host) in
    let failed = old (Carried.name Carried.Candle_appraiser) in
    let replaced = old (Carried.name Carried.Operator_quiz) in
    List.iter Fs_compat.mkdir_p [skipped; failed; replaced];
    let outcome = Setup.run ~base_path ~docker:(Filename.concat base_path "missing-docker")
      ~scope:Setup.Every_carried ~host_packages:Setup.Skip_host_packages |> Result.get_ok in
    check bool "the replacement image failed" true
      (List.exists (fun (report : Setup.report) ->
          report.package = Carried.Candle_appraiser && Result.is_error report.result) outcome.reports);
    check (list string) "only successful replacements supersede a family"
      [replaced] outcome.pruned;
    check bool "skipped worker remains available" true (Sys.file_exists skipped);
    check bool "failed deployment keeps its previous package" true (Sys.file_exists failed))
;;

let retains_package_when_protection_is_uncertain condition () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
    let packages = Config_dir_resolver.packages_dir ~base_path in
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    let declarations = Lane_addon_config.directory ~config_root in
    let old = Filename.concat packages "camera-0.1.0-222222222222" in
    Fs_compat.mkdir_p (Filename.concat old "schemas");
    Fs_compat.mkdir_p declarations;
    Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
    let write_declaration source = write (Filename.concat declarations "camera.toml") source in
    let binding fields =
      let masc_dir = Common.masc_dir_from_base_path ~base_path in
      let store = Lane_addon_store.create ~root:(Lane_addon_store.directory ~masc_dir) in
      let json = `Assoc (("instance_id", `String "camera-inst") :: ("observation_seq", `Int 0) :: fields) in
      Lane_addon_store.save_binding store ~instance_id:"camera-inst" json |> Result.get_ok in
    let attached = "phase", Lane_addon_types.phase_to_json Attached in
    let package dir = "package", `Assoc ["directory", `String dir] in
    (match condition with
     | `Unknown -> write_declaration "package = \"from-newer-binary\"\n"
     | `Both -> write_declaration "package = \"camera\"\nmanifest_path = \"another/lane.toml\"\n"
     | `Absent -> write_declaration "enabled = true\n"
     | `Incomplete ->
         Unix.symlink (Filename.concat old "schemas") (Filename.concat declarations "link");
         write_declaration "manifest_path = \"link/../pending/lane.toml\"\n"
     | `Phase -> binding ["phase", Lane_addon_types.phase_to_json Detached; attached; package old]
     | `Package -> binding [attached; package base_path; package old]
     | `Directory ->
         binding [attached; "package", `Assoc ["directory", `String base_path; "directory", `String old]]
     | `Relative -> binding [attached; package (Filename.basename old)]);
    let result = Setup.run ~base_path ~docker ~scope:Setup.Declared
        ~host_packages:Setup.Skip_host_packages |> Result.get_ok in
    check (list string) "no destructive action without complete evidence" [] result.pruned;
    check bool "the previous installation remains available" true (Sys.file_exists old))
;;

let prunes_superseded_carried_folders_and_fails_closed () =
  with_workspace (fun ~base_path ~docker ~state:_ ->
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let decl_dir = Lane_addon_config.directory ~config_root in
  Fs_compat.mkdir_p packages;
  Fs_compat.mkdir_p decl_dir;
  Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  let old_quiz = Filename.concat packages "operator-quiz-0.3.1-8cc7dba8005c" in
  let old_quiz_schemas = Filename.concat old_quiz "schemas" in
  let old_quiz_schema = Filename.concat old_quiz_schemas "request.json" in
  let old_quiz_manifest = Filename.concat old_quiz "lane.toml" in
  let non_carried = Filename.concat packages "custom-addon-0.1.0-0123456789ab" in
  let staged = Filename.concat packages ".operator-quiz-0.3.1-8cc7dba8005c.deadbeef.staged" in
  let pinned_webhook = Filename.concat packages "webhook-0.1.0-111111111111" in
  let active_camera = Filename.concat packages "camera-0.1.0-222222222222" in
  let current_dos =
    match Carried.folder ~packages Carried.Dos_machine_host with
    | Ok path -> path
    | Error detail -> fail detail
  in
  let current_quiz =
    match Carried.folder ~packages Carried.Operator_quiz with
    | Ok path -> path
    | Error detail -> fail detail
  in
  List.iter Fs_compat.mkdir_p
    [ old_quiz_schemas; non_carried; staged; pinned_webhook; active_camera; current_dos ];
  write old_quiz_manifest "id = \"operator-quiz\"\n";
  write old_quiz_schema "{}";
  write (Filename.concat pinned_webhook "lane.toml") "id = \"webhook\"\n";
  write (Filename.concat decl_dir "pinned.toml")
    "id = \"pinned\"\nrun_id = \"r\"\nmanifest_path = \"../../packages/webhook-0.1.0-111111111111/lane.toml\"\n[binding]\nsources = []\n";
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let store = Lane_addon_store.create ~root:(Lane_addon_store.directory ~masc_dir) in
  let save_camera_binding phase =
    let binding =
      `Assoc
        [ "instance_id", `String "camera-inst"
        ; "observation_seq", `Int 0
        ; "phase", Lane_addon_types.phase_to_json phase
        ; "package", `Assoc [ "directory", `String active_camera ]
        ]
    in
    match Lane_addon_store.save_binding store ~instance_id:"camera-inst" binding with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  save_camera_binding Lane_addon_types.Attached;
  Unix.chmod old_quiz_manifest 0o444;
  Unix.chmod old_quiz_schema 0o444;
  Unix.chmod old_quiz_schemas 0o555;
  Unix.chmod old_quiz 0o555;
  Fun.protect
    ~finally:(fun () ->
      List.iter (fun path -> if Sys.file_exists path then Unix.chmod path 0o755)
        [ old_quiz; old_quiz_schemas ])
    (fun () ->
       let run_declared () =
         match Setup.run ~base_path ~docker ~scope:Setup.Declared ~host_packages:Setup.Skip_host_packages with
         | Ok outcome -> outcome
         | Error error -> fail (Setup.error_message error)
       in
       let first = run_declared () in
       check (list string) "only superseded read-only operator-quiz is pruned" [ old_quiz ] first.Setup.pruned;
       check bool "old read-only operator-quiz removed" false (Sys.file_exists old_quiz);
       check bool "current operator-quiz kept" true (Sys.file_exists current_quiz);
       check bool "current dos-machine-host kept even when skipped" true (Sys.file_exists current_dos);
       check bool "non-carried folder kept" true (Sys.file_exists non_carried);
       check bool "staged dir kept" true (Sys.file_exists staged);
       check bool "manifest_path-referenced superseded folder kept" true (Sys.file_exists pinned_webhook);
       check bool "active binding superseded folder kept" true (Sys.file_exists active_camera);
       save_camera_binding Lane_addon_types.Detached;
       let second = run_declared () in
       check (list string) "detached binding superseded folder is pruned" [ active_camera ] second.Setup.pruned;
       check bool "detached camera folder removed" false (Sys.file_exists active_camera);
       check bool "manifest_path-referenced folder still kept" true (Sys.file_exists pinned_webhook);
       check bool "non-carried folder still kept" true (Sys.file_exists non_carried);
       let pending_signal = Filename.concat packages "signal-triggers-0.1.0-333333333333" in
       Fs_compat.mkdir_p pending_signal;
       let bindings_dir =
         Filename.concat (Lane_addon_store.directory ~masc_dir) Lane_addon_store.bindings_directory
       in
       Fs_compat.mkdir_p bindings_dir;
       let corrupt_binding = Filename.concat bindings_dir "corrupt.json" in
       write corrupt_binding "{not-json";
       let corrupt_binding_run = run_declared () in
       check (list string) "corrupt binding fails closed" [] corrupt_binding_run.Setup.pruned;
       check bool "signal folder preserved on corrupt binding" true (Sys.file_exists pending_signal);
       Sys.remove corrupt_binding;
       let corrupt_toml = Filename.concat decl_dir "corrupt.toml" in
       write corrupt_toml "[[[ invalid";
       let corrupt_toml_run = run_declared () in
       check (list string) "broken TOML declaration fails closed" [] corrupt_toml_run.Setup.pruned;
       check bool "signal folder preserved on broken TOML" true (Sys.file_exists pending_signal);
       Sys.remove corrupt_toml;
       let repaired_run = run_declared () in
       check (list string) "repaired metadata allows pruning superseded signal folder"
         [ pending_signal ] repaired_run.Setup.pruned;
       check bool "signal folder removed after repair" false (Sys.file_exists pending_signal)))
let () =
  run "Carried_addon_setup"
    [ ( "setup",
        [ test_case "installs every package once" `Quick installs_every_package_once;
          test_case "host packages are written only when asked" `Quick
            host_packages_are_written_only_when_asked;
          test_case "a changed folder is left as it is" `Quick a_changed_folder_is_left_as_it_is;
          test_case "without docker the folders are still written" `Quick
            without_docker_the_folders_are_still_written;
          test_case "declared installs what the declarations name" `Quick
            declared_installs_what_the_declarations_name;
          test_case "declared writes the worker packages with no declaration" `Quick
            declared_writes_the_worker_packages_with_no_declaration;
          test_case "nested dirs and files keep readable permissions under restrictive umask" `Quick
            nested_dirs_and_files_keep_readable_permissions_under_restrictive_umask;
          test_case "prunes superseded carried folders and fails closed" `Quick
            prunes_superseded_carried_folders_and_fails_closed;
          test_case "retain a replacement package" `Quick (retired_tree_replacement ~nested:false);
          test_case "retain a replaced subdirectory" `Quick (retired_tree_replacement ~nested:true);
          test_case "validate the full tree before changing permissions" `Quick retained_tree_keeps_permissions;
          test_case "restore the same release on a late refusal" `Quick
            (retained_package_after_capture ~reoccupied:false);
          test_case "preserve both releases on a conflicting restore" `Quick
            (retained_package_after_capture ~reoccupied:true);
          test_case "a substituted capture cannot become an installed package" `Quick
            refuse_a_substituted_capture;
          test_case "stop on a retargeted package link" `Quick
            (rejects_a_replaced_installation_root ~linked:true);
          test_case "stop on a replaced package root" `Quick
            (rejects_a_replaced_installation_root ~linked:false);
          test_case "isolate the released name during retirement" `Quick preserve_a_replacement_after_capture;
          test_case "exclude a second process during setup" `Quick
            (excludes_another_installer ~linked:false);
          test_case "a package root alias shares its physical writer" `Quick
            (excludes_another_installer ~linked:true);
          test_case "a dangling package root cannot acquire a writer" `Quick refuses_a_dangling_package_root;
          test_case "an inaccessible writer prevents installation" `Quick refuses_setup_without_the_writer;
          test_case "protect a package through a trailing separator link" `Quick (referenced_link ~moved:false);
          test_case "recheck a changed external link before removal" `Quick (referenced_link ~moved:true);
          test_case "retire only a replaced package family" `Quick retains_unreplaced_families;
          test_case "retain on a binding without an absolute package path" `Quick
            (retains_package_when_protection_is_uncertain `Relative);
          test_case "retain on conflicting binding directories" `Quick
            (retains_package_when_protection_is_uncertain `Directory);
          test_case "retain on conflicting binding packages" `Quick
            (retains_package_when_protection_is_uncertain `Package);
          test_case "retain on conflicting binding phases" `Quick
            (retains_package_when_protection_is_uncertain `Phase);
          test_case "retain on a missing manifest through an ancestor alias" `Quick
            (retains_package_when_protection_is_uncertain `Incomplete);
          test_case "retain on a declaration missing a package choice" `Quick
            (retains_package_when_protection_is_uncertain `Absent);
          test_case "retain on two package choices" `Quick
            (retains_package_when_protection_is_uncertain `Both);
          test_case "retain on a package this binary does not recognize" `Quick
            (retains_package_when_protection_is_uncertain `Unknown);
          test_case "a relative base path is refused" `Quick a_relative_base_path_is_refused;
          test_case "the installed binary refreshes its private registered workspace" `Quick
            operator_registration ] ) ]
