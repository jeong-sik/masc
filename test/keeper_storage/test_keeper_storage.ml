module Storage = Masc.Keeper_storage
module Name = Keeper_id.Keeper_name
module Uid = Keeper_id.Uid

let grant name access =
  Storage.{ keeper = Result.get_ok (Name.of_string name); uid = Uid.generate (); access }
;;

let ok = function
  | Ok value -> value
  | Error reason -> Alcotest.fail (Storage.error_message reason)
;;

let expect_error label expected result =
  let error = Alcotest.testable
      (fun fmt e -> Format.pp_print_string fmt (Storage.error_message e)) ( = ) in
  match result with
  | Ok _ -> Alcotest.fail (label ^ " succeeded")
  | Error actual -> Alcotest.check error label expected actual
;;

let with_workspace fs f () =
  let base_path = Unix.realpath (Filename.temp_dir "masc-storage-" "") in
  Fun.protect ~finally:(fun () -> Eio.Path.rmtree Eio.Path.(fs / base_path)) @@ fun () ->
  let root = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir root 0o700;
  let path = Filename.concat base_path "팀 드라이브" in
  Unix.mkdir path 0o755;
  f ~base_path ~root ~path
;;

let test_grants ~base_path ~root ~path =
  let a = grant "writer" Read_write and b = grant "reader" Read in
  let name = "team" in
  let visible (g : Storage.grant) =
    Storage.visible ~base_path ~keeper:(Name.to_string g.keeper) ~uid:(Some g.uid) |> ok
  in
  let resolve uid = Storage.resolve ~base_path ~name ~keeper:"writer" ~uid in
  let set grants = Storage.set ~base_path ~name ~path ~grants in
  let check = Alcotest.(check bool) in
  check "starts empty" true (visible a = []);
  check "no registration from reading" false (Sys.file_exists (Filename.concat root "storage"));
  ok (set [a; b]);
  Alcotest.(check (list string)) "preserve the local folder path" [Unix.realpath path]
    (List.map (fun (folder : Storage.folder) -> folder.path) (ok (Storage.list ~base_path)));
  check "writer sees its permission" true (visible a = [name, Read_write]);
  check "reader sees its permission" true (visible b = [name, Read]);
  check "another lifetime is invisible" true (visible (grant "writer" Read_write) = []);
  expect_error "same name, new identity" Denied (resolve (Some (Uid.generate ())));
  expect_error "no identity" Denied (resolve None);
  expect_error "different name, same ID" Denied (resolve (Some b.uid));
  expect_error "conflicting permissions" Invalid_grants (set [a; {a with access = Read}]);
  check "rejected set kept original" true ((ok (resolve (Some a.uid))).access = Read_write);
  ok (set [b]);
  expect_error "change revokes previous writer" Denied (resolve (Some a.uid));
  let file = Filename.concat path "untouched" in
  Fs_compat.save_file file "host";
  ok (Storage.remove ~base_path ~name);
  check "registration gone" true (visible b = []);
  Alcotest.(check string) "host content preserved" "host" (Fs_compat.load_file file)
;;

let test_concurrent_revoke ~base_path ~root:_ ~path =
  let name = "team" and a = grant "writer" Read_write and b = grant "reader" Read in
  let read () =
    match ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false)) with
    | [folder] -> folder
    | _ -> Alcotest.fail "expected one registered folder"
  in
  let revoke expected_revision keeper () =
    Storage.change_grant ~base_path ~name ~expected_revision
      ~reads_keeper:(fun _ -> Alcotest.fail "revoking does not read private data")
      (Revoke (Name.to_string keeper))
  in
  ok (Storage.set ~base_path ~name ~path ~grants:[a; b]);
  let before = (read ()).revision in
  let results = Eio.Fiber.pair (revoke before a.keeper) (revoke before b.keeper) in
  let kept, conflict = match results with
    | Ok (), (Error _ as conflict) -> b, conflict
    | (Error _ as conflict), Ok () -> a, conflict
    | Ok (), Ok () | Error _, Error _ -> Alcotest.fail "expected one successful edit"
  in
  expect_error "stale grant edit" Registration_changed conflict;
  let after = read () in
  Alcotest.(check bool) "the losing operation's grant is intact" true
    (List.map fst after.checked_grants = [kept]);
  Unix.rename path (path ^ ".offline");
  ok (revoke after.revision kept.keeper ());
  let empty = read () in
  Alcotest.(check bool) "an offline registration survives its last revocation" true
    (empty.checked_grants = [] && not empty.directory_verified);
  ok (Storage.remove ~base_path ~name);
  expect_error "an old edit cannot recreate a registration" Registration_changed
    (revoke empty.revision kept.keeper ());
  Alcotest.(check bool) "removal stands" true (ok (Storage.list ~base_path) = [])
;;

let test_authority ~base_path ~root ~path =
  let a = grant "writer" Read_write in
  let name = "team" in
  let set name path = Storage.set ~base_path ~name ~path ~grants:[a] in
  let resolve () = Storage.resolve ~base_path ~keeper:"writer" ~uid:(Some a.uid) ~name in
  let registry = Filename.concat root "storage" in
  Unix.mkdir registry 0o700;
  let lock = Filename.concat registry ".registrations.lock" in
  let target = Filename.concat path "external" in
  Unix.symlink target lock;
  expect_error "refuse a linked writer lock" Registry_unavailable (set name path);
  Alcotest.(check bool) "no external lock created" false (Sys.file_exists target);
  Unix.unlink lock;
  expect_error "invalid name" Invalid_name (set "../outside" path);
  expect_error "cannot share runtime" Folder_unavailable (set name root);
  expect_error "cannot share an ancestor of runtime" Folder_unavailable (set name base_path);
  expect_error "cannot share runtime stores" Folder_unavailable (set name (Filename.concat root "storage"));
  let ancestor = Filename.concat base_path "parent-alias" in
  Unix.symlink base_path ancestor;
  ok (set name (Filename.concat ancestor (Filename.basename path)));
  ignore (ok (resolve ()));
  Unix.rename path (path ^ ".old");
  Unix.symlink (path ^ ".old") path;
  expect_error "refuse a final symlink during registration" Folder_unavailable (set name path);
  expect_error "refuse a final symlink with trailing slash" Folder_unavailable (set name (path ^ "/"));
  expect_error "root symlink after registration" Folder_unavailable (resolve ());
  Unix.unlink path;
  Unix.mkdir path 0o700;
  expect_error "a new physical directory needs new grants" Folder_unavailable (resolve ());
  Unix.rmdir path;
  Unix.rename (path ^ ".old") path;
  ignore (ok (resolve ()));
  let declaration = Filename.concat (Filename.concat root "storage") "team.toml" in
  let saved = Fs_compat.load_file declaration in
  Fs_compat.save_file declaration (saved ^ "\nextra = true\n");
  expect_error "unknown setting cannot authorize access" Invalid_config (resolve ());
  Fs_compat.save_file declaration saved;
  let alias = Filename.concat path "alias" in
  Unix.link declaration alias;
  expect_error "hard-linked declaration" Registry_unavailable (resolve ());
  Unix.unlink alias;
  Unix.rename declaration alias;
  Unix.symlink alias declaration;
  expect_error "symlinked declaration" Registry_unavailable (resolve ())
;;

let test_registered_volume ~base_path ~root ~path =
  let a = grant "writer" Read_write and name = "team" in
  let resolve () = Storage.resolve ~base_path ~keeper:"writer" ~uid:(Some a.uid) ~name in
  let inode = (Unix.lstat path).st_ino and device = (Unix.lstat path).st_dev in
  let declaration = Filename.concat (Filename.concat root "storage") (name ^ ".toml") in
  let declare volume =
    Fs_compat.save_file declaration
      (Printf.sprintf
         "path = '%s'\n%s\ninode = %d\n[[grant]]\nkeeper = \"writer\"\nuid = %S\naccess = \"read_write\"\n"
         path volume inode (Uid.to_string a.uid))
  in
  let volume uuid = Printf.sprintf "volume = %S" uuid in
  let another = volume "5a70352f-d53e-4e8d-9b63-3fa006ce36cf" in
  let device_number number = Printf.sprintf "device = %d" number in
  ok (Storage.set ~base_path ~name ~path ~grants:[a]);
  declare (device_number device);
  Alcotest.(check bool) "a device number names an attached volume" true
    ((ok (resolve ())).access = Read_write);
  declare (device_number (device + 1));
  expect_error "another device" Folder_unavailable (resolve ());
  declare another;
  expect_error "the same path and inode on another volume" Folder_unavailable (resolve ());
  declare (volume "studio");
  expect_error "a volume named by no UUID" Invalid_config (resolve ());
  declare (another ^ "\n" ^ device_number device);
  expect_error "two names for one volume" Invalid_config (resolve ())
;;

let hdiutil = "/usr/bin/hdiutil"

(* A restart gives the disks of a Mac new device numbers. So does attaching
   them again in another order. *)
let test_reattached_volume ~base_path ~root:_ ~path:_ =
  let a = grant "writer" Read_write and name = "team" in
  let mount = Filename.concat base_path "drive" in
  let elsewhere = Filename.concat base_path "elsewhere" in
  let folder = Filename.concat mount "shared" in
  let run args =
    let command = Filename.quote_command hdiutil args in
    if Sys.command command <> 0 then Alcotest.fail ("failed: " ^ command)
  in
  let create volume =
    let image = Filename.concat base_path (volume ^ ".dmg") in
    run ["create"; "-quiet"; "-size"; "12m"; "-fs"; "APFS"; "-volname"; volume; image];
    image
  in
  let detach directory = run ["detach"; "-quiet"; directory] in
  let with_attached image directory f =
    run ["attach"; "-quiet"; "-nobrowse"; "-mountpoint"; directory; image];
    Fun.protect f ~finally:(fun () -> detach directory)
  in
  let resolve () = Storage.resolve ~base_path ~keeper:"writer" ~uid:(Some a.uid) ~name in
  List.iter (fun directory -> Unix.mkdir directory 0o700) [mount; elsewhere];
  let registered = create "masc-registered" and other = create "masc-other" in
  let device =
    with_attached registered mount (fun () ->
      Unix.mkdir folder 0o700;
      ok (Storage.set ~base_path ~name ~path:folder ~grants:[a]);
      (Unix.lstat folder).st_dev)
  in
  expect_error "the drive is detached" Folder_unavailable (resolve ());
  with_attached other elsewhere (fun () ->
    with_attached registered mount (fun () ->
      Alcotest.(check bool) "the drive has another device number" true
        ((Unix.lstat folder).st_dev <> device);
      Alcotest.(check bool) "its folder is still the registered one" true
        ((ok (resolve ())).access = Read_write)));
  with_attached other mount (fun () ->
    Unix.mkdir folder 0o700;
    expect_error "another drive at the same path" Folder_unavailable (resolve ()))
;;

let test_config_mount ~base_path ~root ~path =
  let a = grant "writer" Read_write and name = "team" in
  let set () = Storage.set ~base_path ~name ~path ~grants:[a] in
  let resolve () = Storage.resolve ~base_path ~keeper:"writer" ~uid:(Some a.uid) ~name in
  (* The workspace config root, <base>/.masc/config. A symlink there moves
     the config directory the server reads. *)
  let config = Filename.concat root "config" in
  let with_config_at target f =
    Unix.symlink target config;
    Fun.protect f ~finally:(fun () -> Unix.unlink config)
  in
  ok (set ());
  let subtree = Filename.concat path "configuration" in
  Unix.mkdir subtree 0o700;
  with_config_at subtree (fun () ->
    expect_error "cannot share a parent of mounted config" Folder_unavailable (set ());
    expect_error "config moved after registration" Folder_unavailable (resolve ()));
  with_config_at (Filename.concat root "storage") (fun () ->
    expect_error "mounted registry cannot store a grant" Registry_unavailable (set ());
    expect_error "mounted registry cannot provide a grant" Registry_unavailable (resolve ()));
  ignore (ok (resolve ()))
;;

module Exchange = Masc.Keeper_host_exchange
module Recovery = Fs_compat_test_support.Publication_recovery_for_testing

let transferred = function
  | Ok result -> result
  | Error reason -> Alcotest.fail (Exchange.error_message reason)
;;

let share ~base_path ~directory (g : Storage.grant) =
  Exchange.select ~base_path ~keeper:(Name.to_string g.keeper) ~uid:(Some g.uid)
    ~access:g.access (Shared {storage = "team"; directory}) |> transferred
;;

let test_lane_grants ~base_path ~root ~path =
  let check = Alcotest.(check bool) and name = "team" in
  let keeper = grant "publisher" Read in
  let lane = Storage.{installation_id="publisher";
    worker_revision=Agent_core_sha256.digest_string "first worker"} in
  let other = {lane with installation_id="listener"} in
  let changed = {lane with worker_revision=Agent_core_sha256.digest_string "second worker"} in
  let set () = ok (Storage.set ~base_path ~name ~path ~grants:[keeper]) in
  let snapshot () =
    match ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false)) with
    | [folder] -> folder
    | _ -> Alcotest.fail "expected one shared folder"
  in
  let visible lane = ok (Storage.visible_to_lane ~base_path ~lane) in
  let allow lane permission = Storage.Allow_lane {lane; permission} in
  let edit change = Storage.change_lane ~base_path ~name ~expected_revision:(snapshot ()).revision change in
  let open_lane lane access = Exchange.select_lane ~base_path ~lane ~storage:name ~directory:[] ~access in
  set ();
  let initial = snapshot () in
  check "a matching Keeper name grants nothing to a Lane" true (visible lane = []);
  expect_error "incomplete installation" Invalid_grants
    (edit (allow {lane with installation_id=" "} Read));
  ok (edit (allow lane Read_write));
  let declaration = Filename.concat (Filename.concat root "storage") (name ^ ".toml") in
  let saved = Fs_compat.load_file declaration in
  Fs_compat.save_file declaration
    (saved ^ "\n[[lane]]\naccess = \"read\"\ninstallation = \"listener\"\nrevision = \"bad\"\n");
  expect_error "a stored worker named by no digest" Invalid_grants
    (Storage.visible_to_lane ~base_path ~lane);
  Fs_compat.save_file declaration saved;
  expect_error "stale operator edit" Registration_changed
    (Storage.change_lane ~base_path ~name ~expected_revision:initial.revision (allow other Read));
  ok (edit (allow other Read));
  check "a changed worker has no inherited folders" true (visible changed = []);
  expect_error "no silent replacement" Registration_changed (edit (allow changed Read));
  check "an unassigned revision cannot resolve a known name" true
    (open_lane changed Read = Error (Exchange.Storage_error Denied));
  let writer = transferred (open_lane lane Read_write) in
  let reader = transferred (open_lane other Read) in
  let file = "data.bin" and content = "\000\255" in
  ignore (transferred (Exchange.send writer ~name:file ~content));
  let read folder = Exchange.receive folder ~name:file ~max_bytes:8 |> transferred in
  Alcotest.(check string) "Lane sees bytes" content (read reader);
  Alcotest.(check string) "Keeper still sees bytes" content
    (read (share ~base_path ~directory:[] keeper));
  check "read-only handle cannot add" true
    (Exchange.send reader ~name:"another" ~content = Error (Exchange.Storage_error Denied));
  ok (edit (allow lane Read));
  check "downgrade takes effect on next request" true
    (open_lane lane Read_write = Error (Exchange.Storage_error Denied));
  ok (Storage.change_grant ~base_path ~name ~expected_revision:(snapshot ()).revision
      ~reads_keeper:(Fun.const false) (Revoke (Name.to_string keeper.keeper)));
  check "Keeper revocation preserves both Lanes" true (List.length (snapshot ()).lane_grants = 2);
  ok (edit (Revoke_lane lane.installation_id));
  ok (edit (allow changed Read_write));
  check "only the explicitly reassigned worker can use it" true
    (visible lane = [] && visible changed = [name, Read_write]);
  Unix.rename path (path ^ ".old");
  Unix.mkdir path 0o700;
  expect_error "replaced directory" Folder_unavailable (edit (allow changed Read));
  ok (edit (Revoke_lane changed.installation_id));
  check "offline revoke only affects its target" true
    (visible changed = [] && visible other = [name, Read]);
  set ();
  check "re-registration clears Lane grants" true (visible other = [])
;;

let test_transfer ~base_path ~root ~path =
  let a = grant "editor" Read_write and b = grant "reviewer" Read in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[a; b]);
  let subdir = "첫 앨범" in
  Unix.mkdir (Filename.concat path subdir) 0o755;
  let dir = share ~base_path ~directory:[] b in
  let listing = transferred (Exchange.incoming dir ~max_bytes:4) in
  Alcotest.(check (list string)) "existing subfolder" [subdir] listing.directories;
  let open_folder = share ~base_path ~directory:[subdir] in
  let writer = open_folder a and reader = open_folder b in
  let name = "1번.bin" and content = "a\000\255b" in
  let send content = Exchange.send writer ~name ~content in
  let delivered = transferred (send content) in
  let retry = transferred (send content) in
  Alcotest.(check string) "same-content retry" delivered.sha256 retry.sha256;
  Alcotest.(check bool) "conflict" true (send "zzzz" = Error Exchange.Different_file);
  let listed = transferred (Exchange.incoming reader ~max_bytes:4) in
  Alcotest.(check (list (pair string int))) "file and size" [name, 4] listed.files;
  Alcotest.(check (list string)) "no staging state in shared folder" [] listed.directories;
  let receive max_bytes = Exchange.receive reader ~name ~max_bytes in
  Alcotest.(check string) "another Keeper gets original bytes" content (transferred (receive 4));
  Alcotest.(check bool) "limit is enforced" true (receive 3 = Error Exchange.Too_large);
  Alcotest.(check bool) "read-only grant" true
    (Exchange.send reader ~name:"refused" ~content = Error (Storage_error Denied));
  let send_empty = Exchange.send writer ~name:"empty" ~content:"" in
  ignore (transferred send_empty);
  Alcotest.(check string) "empty file" "" (transferred (Exchange.receive reader ~name:"empty" ~max_bytes:4));
  Alcotest.(check bool) "private exchange not provisioned" false
    (Sys.file_exists (Filename.concat root "keeper-exchange"))
;;

let recovery_lock_path registry =
  let stat = Unix.stat registry in
  Filename.concat Filename.dir_sep
    (Printf.sprintf "keeper-exchange-recovery:%d:%d" stat.st_dev stat.st_ino)
;;

(* Pause the first recovery record between exclusive creation and writing
   its contents. A second writer must not inspect that empty record. *)
let overlap_publications ~fs ~registry first second =
  let lock_path = recovery_lock_path registry in
  let started, signal = Eio.Promise.create () in
  let resume, release = Eio.Promise.create () in
  let writing name =
    if not (Eio.Promise.is_resolved started)
       && Option.is_some (Uuidm.of_string (Filename.basename name))
    then (
      Eio.Promise.resolve signal ();
      Eio.Promise.await resume)
  in
  Fun.protect ~finally:(fun () -> Fs_compat.set_fs fs) @@ fun () ->
  Fs_compat.set_fs (Backend_store_fixture.observe_fs ~writing fs);
  Eio.Switch.run @@ fun sw ->
  let left = Eio.Fiber.fork_promise ~sw first in
  let right =
    Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) @@ fun () ->
    Eio.Fiber.first
      (fun () -> Eio.Promise.await started)
      (fun () ->
        ignore (transferred (Eio.Promise.await_exn left));
        Alcotest.fail "first writer never opened a recovery record");
    let right = Eio.Fiber.fork_promise ~sw second in
    while not (Eio.Promise.is_resolved right)
          && File_lock_eio.For_testing.holders_and_waiters ~lock_path < 2 do
      Eio.Fiber.yield ()
    done;
    right
  in
  ignore (transferred (Eio.Promise.await_exn left));
  ignore (transferred (Eio.Promise.await_exn right))
;;

let check_recovery ~fs path =
  Eio.Switch.run @@ fun sw ->
  Eio.Path.with_open_dir Eio.Path.(fs / path) @@ fun registry_root ->
  let registry = match Recovery.open_registry ~sw ~fs ~registry_root with
    | Ok registry -> registry
    | Error _ -> Alcotest.fail "could not reopen storage recovery"
  in
  let check recovery =
    List.iter (fun area ->
      match Recovery.record_names recovery ~area with
      | Ok names -> Alcotest.(check (list string)) "no recovery residue" [] names
      | Error _ -> Alcotest.fail "could not inspect the exchange records")
      Recovery.[Active; Owned; Forensic]
  in
  match Recovery.with_lane ~registry ~owner:"exchange" check with
  | Ok (Lane_released ()) -> ()
  | Ok (Lane_release_failed _) | Error _ -> Alcotest.fail "could not settle storage recovery"
;;

let test_concurrent fs ~base_path ~root ~path =
  let a = grant "alpha" Read_write and b = grant "beta" Read_write in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[a; b]);
  let writer g = share ~base_path ~directory:[] g in
  let first = writer a and second = writer b in
  let put which name content () = Exchange.send which ~name ~content in
  let both f g =
    let left, right = Eio.Fiber.pair f g in
    ignore (transferred left);
    ignore (transferred right)
  in
  Unix.mkdir (Filename.concat path "nested") 0o700;
  let nested = share ~base_path ~directory:["nested"] b in
  let registry = Filename.concat root Storage.registry_dirname in
  overlap_publications ~fs ~registry (put first "track" "top") (put nested "track" "nested");
  let receive which = transferred (Exchange.receive which ~name:"track" ~max_bytes:64) in
  Alcotest.(check string) "top-level payload" "top" (receive first);
  Alcotest.(check string) "nested payload" "nested" (receive nested);
  check_recovery ~fs registry;
  both (put first "left" "first") (put second "right" "second");
  both (put first "same" "same") (put second "same" "same");
  let name = "competing" in
  let a, b = Eio.Fiber.pair (put first name "first") (put second name "second") in
  let winner content reason =
    if reason = Exchange.Different_file then content else Alcotest.fail (Exchange.error_message reason)
  in
  let expected = match a, b with
    | Ok _, Error reason -> winner "first" reason
    | Error reason, Ok _ -> winner "second" reason
    | Ok _, Ok _ -> Alcotest.fail "two different writes both succeeded"
    | Error left, Error right ->
        Alcotest.failf "both writes failed: %s / %s" (Exchange.error_message left) (Exchange.error_message right)
  in
  Alcotest.(check string) "one complete winner" expected (Fs_compat.load_file (Filename.concat path name))
;;

let test_storage_requests () =
  let decode fields = Masc.Keeper_peer_artifact_request.of_json (`Assoc fields) in
  let storage = "storage", `String "team" and path = "path", `String "notes/a.txt" in
  let get = "action", `String "from_storage" in
  let rejected why fields = Alcotest.(check bool) why true (Result.is_error (decode fields)) in
  rejected "storage name missing" [get; path];
  rejected "duplicate storage selector" [get; path; storage; storage];
  rejected "no implicit downgrade to private exchange" ["action", `String "to_host"; path; storage];
  rejected "no caller-selected Keeper" ["action", `String "storage_list"; "keeper", `String "other"];
  rejected "no absolute sandbox path" [get; storage; "path", `String "/absolute"];
  rejected "no traversal in filename" [get; storage; path; "name", `String "../a"];
  rejected "invalid digest" [get; storage; path; "sha256", `String "bad"];
  List.iter (fun value ->
    rejected "invalid shared subfolder" [get; path; storage; "directory", `String value])
    ["/absolute"; "a/../b"; "a//b"; "."; ""; "a\\b"; "a\000b"]
;;

let test_hidden_stage ~base_path ~root:_ ~path =
  let writer = grant "writer" Read_write in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[writer]);
  let folder = share ~base_path ~directory:[] writer in
  let stage = Recovery.stage_name Uuidm.nil in
  let dir = Filename.concat path stage in
  Unix.mkdir dir 0o700;
  Fs_compat.save_file (Filename.concat dir "payload") "unpublished";
  let visible = stage ^ ".txt" in
  Fs_compat.save_file (Filename.concat path visible) "ordinary";
  let listing = transferred (Exchange.incoming folder ~max_bytes:32) in
  Alcotest.(check (list string)) "hides stage names" [] (listing.directories @ listing.unavailable);
  Alcotest.(check (list string)) "keeps ordinary names" [visible] (List.map fst listing.files);
  List.iter (fun name ->
    let open_stage = Exchange.select ~base_path ~keeper:"writer" ~uid:(Some writer.uid)
        ~access:Read_write (Shared {storage = "team"; directory = [name]}) in
    Alcotest.(check bool) "stage payload cannot be addressed" true (open_stage = Error Exchange.Invalid_name))
    [stage; String.uppercase_ascii stage]
;;

let check_moving_parent ~base_path ~sub ~lock_path folder =
  let send () = Exchange.send folder ~name:"take" ~content:"new" in
  let move outside = Unix.rename sub outside; Unix.mkdir sub 0o700 in
  Eio.Switch.run @@ fun sw ->
  let outside = Filename.concat base_path "moved" in
  let pending = File_lock_eio.with_mutex_canonical lock_path @@ fun () ->
    let pending = Eio.Fiber.fork_promise ~sw send in
    while File_lock_eio.For_testing.holders_and_waiters ~lock_path < 2 do
      if Eio.Promise.is_resolved pending then Alcotest.fail "a competing writer did not queue";
      Eio.Fiber.yield ()
    done;
    move outside;
    pending
  in
  Alcotest.(check bool) "refuse the stale parent" true
    (Eio.Promise.await_exn pending = Error Exchange.Unavailable);
  List.iter (fun dir ->
    Alcotest.(check bool) "neither directory received the file" false
      (Sys.file_exists (Filename.concat dir "take"))) [sub; outside];
  let before_sync () = move (Filename.concat base_path "moved-after") in
  let fault = Recovery.before_parent_sync_dispatch ~before_sync in
  let outcome = Recovery.with_replace_dispatch_fault fault send in
  Alcotest.(check bool) "a detached publication is not success" true
    (outcome = Error Exchange.Publication_uncertain)
;;

let test_moving_parent ~base_path ~root:_ ~path =
  let writer = grant "writer" Read_write in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[writer]);
  let sub = Filename.concat path "sub" in
  Unix.mkdir sub 0o700;
  let st = Unix.stat sub in
  let lock_path = Filename.concat Filename.dir_sep
      (Printf.sprintf "keeper-storage:%d:%d" st.st_dev st.st_ino) in
  check_moving_parent ~base_path ~sub ~lock_path (share ~base_path ~directory:["sub"] writer)
;;

let test_moving_private_outbox ~base_path ~root ~path:_ =
  let keeper = "writer" in
  let folder = transferred
      (Exchange.select ~base_path ~keeper ~uid:None ~access:Read_write Private) in
  let room = Filename.concat (Filename.concat root Exchange.dirname) keeper in
  let sub = Filename.concat room "from-keeper" in
  check_moving_parent ~base_path ~sub ~lock_path:(recovery_lock_path room) folder
;;

let test_failed_sync ~base_path ~root:_ ~path =
  let writer = grant "writer" Read_write in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[writer]);
  let folder = share ~base_path ~directory:[] writer in
  let fault = Recovery.before_parent_sync_dispatch
      ~before_sync:(fun () -> raise (Unix.Unix_error (Unix.EIO, "fsync", "parent"))) in
  let outcome = Recovery.with_replace_dispatch_fault fault (fun () ->
    Exchange.send folder ~name:"take" ~content:"new") in
  Alcotest.(check string) "the file was created" "new" (Fs_compat.load_file (Filename.concat path "take"));
  Alcotest.(check bool) "sync failure cannot be a successful retry" true
    (outcome = Error Exchange.Publication_incomplete)
;;

let test_no_escape ~base_path ~root ~path =
  let a = grant "writer" Read_write in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[a]);
  let file = Filename.concat root "private" in
  Fs_compat.save_file file "secret";
  let child name = Filename.concat path name in
  Unix.symlink root (child "link");
  Unix.symlink file (child "symbolic");
  Unix.link file (child "hard");
  Unix.mkfifo (child "pipe") 0o600;
  let folder = share ~base_path ~directory:[] a in
  let refused label r = Alcotest.(check bool) label true (Result.is_error r) in
  let list folder = Exchange.incoming folder ~max_bytes:32 in
  let listing = transferred (list folder) in
  Alcotest.(check (list string)) "only regular files and directories are usable"
    ["hard"; "link"; "pipe"; "symbolic"] (List.sort String.compare listing.unavailable);
  List.iter (fun name ->
    refused "unsafe read" (Exchange.receive folder ~name ~max_bytes:32);
    refused "unsafe write" (Exchange.send folder ~name ~content:"new"))
    ["symbolic"; "hard"; "pipe"; "../private"; "/absolute"; "a/b"; "a\\b"; ".."; "."];
  let link = share ~base_path ~directory:["link"] a in
  refused "symlinked directory listing" (list link);
  refused "symlinked directory read" (Exchange.receive link ~name:"private" ~max_bytes:32);
  refused "symlinked directory write" (Exchange.send link ~name:"escape" ~content:"no");
  Alcotest.(check bool) "no outside write" false (Sys.file_exists (Filename.concat root "escape"));
  Alcotest.(check string) "original preserved" "secret" (Fs_compat.load_file file);
  Unix.rename path (path ^ ".old");
  Unix.mkdir path 0o700;
  Fs_compat.save_file (child "other") "unrelated";
  refused "swap after authorization (list)" (list folder);
  refused "swap after authorization (read)" (Exchange.receive folder ~name:"other" ~max_bytes:32);
  refused "swap after authorization (write)" (Exchange.send folder ~name:"new" ~content:"no")
;;

(* Git started in a folder runs the programs that the settings of its
   repository name. A Keeper's file must not decide which settings those are. *)
let test_git_settings_stay_the_hosts ~base_path ~root:_ ~path =
  let writer = grant "writer" Read_write in
  ok (Storage.set ~base_path ~name:"team" ~path ~grants:[writer]);
  let team directory = share ~base_path ~directory writer in
  let own = Exchange.select ~base_path ~keeper:"writer" ~uid:(Some writer.uid)
      ~access:Read_write Private |> transferred in
  let send folder name = Exchange.send folder ~name ~content:"text" in
  let refused folder name =
    Alcotest.(check bool) ("refuse " ^ String.escaped name) true
      (send folder name = Error Exchange.Invalid_name)
  in
  let sent folder name = ignore (transferred (send folder name)) in
  List.iter (fun folder ->
    List.iter (refused folder) [".git"; ".GIT"; ".g\u{200c}it"; "HEAD"; "Head"; "\u{feff}HEAD"];
    List.iter (sent folder) [".gitignore"; "git"; "HEAD.txt"; "요약.git"; "HEAD한글"]) [team []; own];
  let make_folder components =
    ignore (List.fold_left (fun parent name ->
      let dir = Filename.concat parent name in
      if not (Sys.file_exists dir) then Unix.mkdir dir 0o700;
      dir) path components)
  in
  List.iter make_folder
    [["project"; ".git"; "hooks"]; ["mirror"]; ["character"; "Head"]];
  List.iter (fun git ->
    Fs_compat.save_file (Filename.concat path (git ^ "/HEAD")) "ref: refs/heads/main\n")
    ["project/.git"; "mirror"];
  List.iter (fun directory -> refused (team directory) "commondir")
    [["project"; ".git"]; ["project"; ".git"; "hooks"]; ["mirror"]];
  List.iter (fun directory -> sent (team directory) "take") [["project"]; ["character"]];
  let own_directory =
    Exchange.host_directory (transferred (Exchange.prepare ~base_path ~keeper:"writer"))
  in
  Fs_compat.save_file (Filename.concat own_directory "from-keeper/HEAD") "ref: refs/heads/main\n";
  refused own "commondir";
  Alcotest.(check string) "the repository can still be read" "ref: refs/heads/main\n"
    (transferred (Exchange.receive (team ["mirror"]) ~name:"HEAD" ~max_bytes:32))
;;

let test_preset_order_while_waiting ~base_path ~root ~path:_ =
  let home_dir = Filename.concat base_path "accounts" in
  let add_drive account =
    Fs_compat.mkdir_p
      (Filename.concat home_dir ("Library/CloudStorage/GoogleDrive-" ^ account ^ "/My Drive"))
  in
  add_drive "team@example.com";
  let presets () = ok (Storage.presets ~home_dir ~external_roots:[] ~base_path ()) in
  let chosen =
    List.find (fun (p : Storage.preset) -> p.provider = Storage.Google_drive) (presets ())
  in
  let registry = Filename.concat root "storage" in
  Unix.mkdir registry 0o700;
  let lock_path = Filename.concat registry ".registrations.lock" in
  Eio.Switch.run @@ fun sw ->
  let pending = File_lock_eio.with_mutex lock_path @@ fun () ->
    let register () =
      Storage.register_preset ~home_dir ~external_roots:[] ~base_path ~preset_id:chosen.id ()
    in
    let pending = Eio.Fiber.fork_promise ~sw register in
    while File_lock_eio.For_testing.holders_and_waiters ~lock_path < 2 do
      if Eio.Promise.is_resolved pending then Alcotest.fail "registration did not wait for the writer";
      Eio.Fiber.yield ()
    done;
    add_drive "aaa@example.com";
    pending
  in
  Alcotest.(check bool) "registration completed" true (Eio.Promise.await_exn pending = Ok ());
  let fresh =
    List.find (fun (p : Storage.preset) -> String.equal p.id chosen.id) (presets ())
  in
  Alcotest.(check bool) "the same account changed position" true
    (not (String.equal chosen.default_name fresh.default_name));
  Alcotest.(check (option string)) "the writer used the current default for this account"
    (Some fresh.default_name) fresh.registered_name
;;

let test_presets_and_checked_remove ~base_path ~root ~path:_ =
  let check = Alcotest.(check bool) in
  let home_dir = Filename.concat base_path "fake-home" in
  let icloud_root =
    Filename.concat home_dir "Library/Mobile Documents/com~apple~CloudDocs"
  in
  let gdrive_my_drive =
    Filename.concat home_dir "Library/CloudStorage/GoogleDrive-team@example.com/My Drive"
  in
  let onedrive_root =
    Filename.concat home_dir "Library/CloudStorage/OneDrive-Work"
  in
  Fs_compat.mkdir_p icloud_root;
  Fs_compat.mkdir_p gdrive_my_drive;
  Fs_compat.mkdir_p onedrive_root;
  (* A symlinked cloud root must never be surfaced or registered. *)
  let outside = Filename.concat base_path "outside-secret" in
  Unix.mkdir outside 0o700;
  Unix.symlink outside (Filename.concat home_dir "Dropbox");
  let initial_presets = ok (Storage.presets ~home_dir ~external_roots:[] ~base_path ()) in
  check "preset discovery does not provision registry" false
    (Sys.file_exists (Filename.concat root "storage"));
  check "preset discovery does not create target dirs" false
    (Sys.file_exists (Filename.concat icloud_root "MASC"));
  Alcotest.(check (list string)) "discovered safe preset default names in order"
    ["icloud"; "gdrive"; "onedrive"; "shared"]
    (List.map (fun (p : Storage.preset) -> p.default_name) initial_presets);
  let gdrive =
    List.find (fun (p : Storage.preset) -> p.provider = Storage.Google_drive) initial_presets
  in
  Alcotest.(check (option string)) "google drive account label" (Some "team@example.com")
    gdrive.account_label;
  Alcotest.(check string) "google drive resolves My Drive/MASC"
    (Filename.concat gdrive_my_drive "MASC") gdrive.target_path;
  (* Mounting an earlier-sorting Google Drive account must not hijack gdrive.id. *)
  let earlier_gdrive =
    Filename.concat home_dir "Library/CloudStorage/GoogleDrive-aaa@example.com/My Drive"
  in
  Fs_compat.mkdir_p earlier_gdrive;
  let shifted_presets = ok (Storage.presets ~home_dir ~external_roots:[] ~base_path ()) in
  let gdrive_after_shift =
    List.find (fun (p : Storage.preset) -> String.equal p.id gdrive.id) shifted_presets
  in
  Alcotest.(check (option string)) "content-addressed id stays bound to same account"
    (Some "team@example.com") gdrive_after_shift.account_label;
  (* Removing the original account makes its preset_id fail closed instead of binding earlier account. *)
  Unix.rmdir gdrive_my_drive;
  Unix.rmdir (Filename.dirname gdrive_my_drive);
  check "vanished cloud account fails closed" true
    (Storage.register_preset ~home_dir ~external_roots:[] ~base_path ~preset_id:gdrive.id ()
     = Error Storage.Preset_unavailable);
  check "symlinked dropbox refused" true
    (Storage.register_preset ~home_dir ~external_roots:[] ~base_path ~preset_id:"dropbox-home" ()
     = Error Storage.Preset_unavailable);
  List.iter (fun bad ->
    check ("invalid subfolder rejected: " ^ bad) true
      (Storage.register_preset ~home_dir ~external_roots:[] ~subfolder:bad ~base_path ~preset_id:"icloud" ()
       = Error Storage.Invalid_subfolder))
    [""; "."; ".."; ".ssh"; "a/b"; "a\\b"; "a:b"; " studio"; "studio "];
  check "invalid attempts still leave registry uncreated" false
    (Sys.file_exists (Filename.concat root "storage"));
  (* Symlinked target inside a valid parent must be rejected without creating registry. *)
  Unix.symlink outside (Filename.concat home_dir "MASC-Shared");
  check "symlinked local target hidden from presets" false
    (List.exists (fun (p : Storage.preset) -> String.equal p.id "local")
       (ok (Storage.presets ~home_dir ~external_roots:[] ~base_path ())));
  check "registering symlinked target refused" true
    (Storage.register_preset ~home_dir ~external_roots:[] ~base_path ~preset_id:"local" ()
     = Error (Storage.Storage Storage.Folder_unavailable));
  check "rejected symlinked target still leaves registry uncreated" false
    (Sys.file_exists (Filename.concat root "storage"));
  Unix.unlink (Filename.concat home_dir "MASC-Shared");
  (* 1-touch iCloud registration creates MASC with 0700 and binds it. *)
  check "1-touch icloud registration" true
    (Storage.register_preset ~home_dir ~external_roots:[] ~base_path ~preset_id:"icloud" () = Ok ());
  let icloud_masc = Filename.concat icloud_root "MASC" in
  let st = Unix.lstat icloud_masc in
  check "created MASC dir is private" true
    (st.st_kind = Unix.S_DIR && st.st_perm land 0o077 = 0);
  check "duplicate registration refused without wiping grants" true
    (Storage.register_preset ~home_dir ~external_roots:[] ~base_path ~preset_id:"icloud" ()
     = Error Storage.Already_registered);
  let after_presets = ok (Storage.presets ~home_dir ~external_roots:[] ~base_path ()) in
  let icloud_preset =
    List.find (fun (p : Storage.preset) -> String.equal p.id "icloud") after_presets
  in
  Alcotest.(check (option string)) "registered_name tracked" (Some "icloud")
    icloud_preset.registered_name;
  check "directory_exists updated" true icloud_preset.directory_exists;
  check "default_name_taken updated" true icloud_preset.default_name_taken;
  (* Custom named UTF-8 subfolder under iCloud/MASC. *)
  check "named subfolder registration" true
    (Storage.register_preset ~home_dir ~external_roots:[] ~name:"studio" ~subfolder:"작업실"
       ~base_path ~preset_id:"icloud" () = Ok ());
  let studio_file = Filename.concat (Filename.concat icloud_masc "작업실") "keep.txt" in
  Fs_compat.save_file studio_file "preserved";
  let inspected = ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false)) in
  let studio_info =
    List.find (fun (f : Storage.inspection) -> String.equal f.name "studio") inspected
  in
  expect_error "stale revision refused" Registration_changed
    (Storage.remove_checked ~base_path ~name:"studio" ~expected_revision:(Agent_core_sha256.digest_string "an earlier registration"));
  (* Remove works even after the physical folder went offline. *)
  let studio_offline = Filename.concat icloud_masc "작업실.offline" in
  Unix.rename (Filename.concat icloud_masc "작업실") studio_offline;
  ok (Storage.remove_checked ~base_path ~name:"studio" ~expected_revision:studio_info.revision);
  expect_error "second remove sees registration gone" Registration_changed
    (Storage.remove_checked ~base_path ~name:"studio" ~expected_revision:studio_info.revision);
  Alcotest.(check string) "host file untouched after remove_checked" "preserved"
    (Fs_compat.load_file (Filename.concat studio_offline "keep.txt"))
;;

let test_external_drives_and_linux_fallbacks ~base_path ~root:_ ~path:_ =
  let check = Alcotest.(check bool) in
  let fake_volumes = Filename.concat base_path "fake-volumes" in
  let fake_linux_media = Filename.concat base_path "fake-media" in
  let ssd = Filename.concat fake_volumes "Studio SSD" in
  let ro_dmg = Filename.concat fake_volumes "ReadOnlyDMG" in
  let hidden = Filename.concat fake_volumes ".hidden-vol" in
  let linux_usb = Filename.concat fake_linux_media "BackupUSB" in
  let xdg_dir = Filename.concat base_path "xdg-data" in
  let missing_home = Filename.concat base_path "no-such-home" in
  Fs_compat.mkdir_p ssd;
  Fs_compat.mkdir_p ro_dmg;
  Fs_compat.mkdir_p hidden;
  Fs_compat.mkdir_p linux_usb;
  Fs_compat.mkdir_p xdg_dir;
  Unix.symlink "/" (Filename.concat fake_volumes "Macintosh HD");
  Unix.chmod ro_dmg 0o500;
  Fun.protect ~finally:(fun () ->
    try Unix.chmod ro_dmg 0o700 with Unix.Unix_error _ -> ())
  @@ fun () ->
  (* A writable parent cannot turn an ordinary file into a preset folder. *)
  let home_dir = Filename.concat base_path "home-collision" in
  Fs_compat.mkdir_p home_dir;
  let home_file = Filename.concat home_dir "MASC-Shared" in
  let xdg_file = Filename.concat xdg_dir "masc-shared" in
  let local_ids home_dir =
    ok (Storage.presets ~home_dir ~xdg_data_home:xdg_dir ~external_roots:[] ~base_path ())
    |> List.map (fun (p : Storage.preset) -> p.id)
  in
  Fs_compat.save_file home_file "existing home data";
  Alcotest.(check (list string)) "occupied HOME location falls back to XDG"
    ["local-xdg"] (local_ids home_dir);
  Fs_compat.save_file xdg_file "existing XDG data";
  Alcotest.(check (list string)) "occupied XDG location falls back to workspace"
    ["local-workspace"] (local_ids missing_home);
  Alcotest.(check string) "home data preserved" "existing home data" (Fs_compat.load_file home_file);
  Alcotest.(check string) "XDG data preserved" "existing XDG data" (Fs_compat.load_file xdg_file);
  Unix.unlink xdg_file;
  (* Missing HOME falls back to XDG_DATA_HOME, while external roots discover only writable owned drives. *)
  let discovered =
    ok (Storage.presets ~home_dir:missing_home ~xdg_data_home:xdg_dir
          ~external_roots:[fake_volumes; fake_linux_media] ~base_path ())
  in
  Alcotest.(check (list (option string))) "discovers writable external drives and XDG local fallback"
    [Some "Studio SSD"; Some "BackupUSB"; Some "XDG"]
    (List.map (fun (p : Storage.preset) -> p.account_label) discovered);
  let ssd_preset =
    List.find (fun (p : Storage.preset) -> p.account_label = Some "Studio SSD") discovered
  in
  check "external drive uses External_drive provider" true
    (ssd_preset.provider = Storage.External_drive);
  Alcotest.(check string) "external drive targets dedicated MASC subfolder"
    (Filename.concat ssd "MASC") ssd_preset.target_path;
  check "1-touch external drive registration" true
    (Storage.register_preset ~home_dir:missing_home ~xdg_data_home:xdg_dir
       ~external_roots:[fake_volumes; fake_linux_media]
       ~base_path ~preset_id:ssd_preset.id () = Ok ());
  check "external MASC subfolder created private" true
    ((Unix.lstat (Filename.concat ssd "MASC")).st_perm land 0o077 = 0);
  check "1-touch XDG local fallback registration" true
    (Storage.register_preset ~home_dir:missing_home ~xdg_data_home:xdg_dir
       ~external_roots:[] ~base_path ~preset_id:"local-xdg" () = Ok ());
  check "XDG masc-shared created" true
    (Sys.is_directory (Filename.concat xdg_dir "masc-shared"));
  (* Relative XDG_DATA_HOME must be ignored per XDG spec instead of resolving against CWD. *)
  let rel_xdg_presets =
    ok (Storage.presets ~home_dir:missing_home ~xdg_data_home:"."
          ~external_roots:[] ~base_path ())
  in
  Alcotest.(check (list string)) "relative XDG_DATA_HOME is ignored in favor of non-git workspace"
    ["local-workspace"]
    (List.map (fun (p : Storage.preset) -> p.id) rel_xdg_presets);
  (* When both HOME and XDG_DATA_HOME are absent, fall back to non-git workspace root only. *)
  let missing_xdg = Filename.concat base_path "no-such-xdg" in
  let ws_presets =
    ok (Storage.presets ~home_dir:missing_home ~xdg_data_home:missing_xdg
          ~external_roots:[] ~base_path ())
  in
  Alcotest.(check (list string)) "non-git workspace fallback preset" ["local-workspace"]
    (List.map (fun (p : Storage.preset) -> p.id) ws_presets);
  (* Adding a .git file (as in git worktrees) suppresses both root and nested workspace fallback. *)
  let git_marker = Filename.concat base_path ".git" in
  Fs_compat.save_file git_marker "gitdir: /tmp/fake-gitdir\n";
  let git_presets =
    ok (Storage.presets ~home_dir:missing_home ~xdg_data_home:missing_xdg
          ~external_roots:[] ~base_path ())
  in
  Alcotest.(check (list string)) "git worktree file refuses workspace fallback" []
    (List.map (fun (p : Storage.preset) -> p.id) git_presets);
  let nested_base = Filename.concat base_path "services/masc-sub" in
  Fs_compat.mkdir_p (Filename.concat nested_base ".masc");
  let nested_git_presets =
    ok (Storage.presets ~home_dir:missing_home ~xdg_data_home:missing_xdg
          ~external_roots:[] ~base_path:nested_base ())
  in
  Alcotest.(check (list string)) "nested subdirectory inside git repo refuses workspace fallback" []
    (List.map (fun (p : Storage.preset) -> p.id) nested_git_presets);
  check "registering local-workspace inside git repo fails closed" true
    (Storage.register_preset ~home_dir:missing_home ~xdg_data_home:missing_xdg
       ~external_roots:[] ~base_path ~preset_id:"local-workspace" ()
     = Error Storage.Preset_unavailable)
;;

let test_s3_bucket_lifecycle_and_exchange ~base_path ~root ~path:_ =
  let module S3_client = Masc.Keeper_s3_client in
  let module Exchange = Masc.Keeper_host_exchange in
  let check = Alcotest.(check bool) in
  let objects : (string, string) Hashtbl.t = Hashtbl.create 16 in
  let force_status : int option ref = ref None in
  let force_timeout = ref false in
  let refuse_host = ref false in
  let request_count = ref 0 in
  let fixed_now = Option.get (Ptime.of_date_time ((2026, 12, 14), ((5, 0, 0), 0))) in
  let xml_escape s =
    let buf = Buffer.create (String.length s) in
    String.iter (function
      | '&' -> Buffer.add_string buf "&amp;"
      | '<' -> Buffer.add_string buf "&lt;"
      | '>' -> Buffer.add_string buf "&gt;"
      | c -> Buffer.add_char buf c) s;
    Buffer.contents buf
  in
  let header_ci name headers =
    List.find_map
      (fun (k, v) -> if String.equal (String.lowercase_ascii k) name then Some v else None)
      headers
  in
  let render_list ~prefix ~delimiter =
    let items = Buffer.create 256 in
    let prefixes = Hashtbl.create 8 in
    Hashtbl.iter (fun key body ->
      if prefix = "" || String.starts_with ~prefix key then (
        let rest = String.sub key (String.length prefix) (String.length key - String.length prefix) in
        match delimiter with
        | Some "/" when String.contains rest '/' ->
            let idx = String.index rest '/' in
            let cp = prefix ^ String.sub rest 0 (idx + 1) in
            Hashtbl.replace prefixes cp ()
        | _ ->
            Printf.bprintf items "<Contents><Key>%s</Key><Size>%d</Size></Contents>"
              (xml_escape key) (String.length body))) objects;
    Hashtbl.iter (fun cp () ->
      Printf.bprintf items "<CommonPrefixes><Prefix>%s</Prefix></CommonPrefixes>" (xml_escape cp))
      prefixes;
    Printf.sprintf
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult><IsTruncated>false</IsTruncated>%s</ListBucketResult>"
      (Buffer.contents items)
  in
  let transport : S3_client.transport =
    { resolve =
        (fun _uri ->
          if !refuse_host then Error (Outbound_address.Refused_address Public_address.Private_network)
          else Ok [ Eio.Net.Ipaddr.of_raw "\001\001\001\001" ])
    ; now = (fun () -> Some fixed_now)
    ; send =
        (fun ~resolved_addresses:_ ~max_body_bytes (req : S3_sigv4.signed_request) ->
          incr request_count;
          (* Verify SigV4 headers are always present on every request. *)
          (match header_ci "authorization" req.headers, header_ci "x-amz-content-sha256" req.headers with
           | Some auth, Some _ when String.starts_with ~prefix:"AWS4-HMAC-SHA256 " auth -> ()
           | _ -> Alcotest.fail "missing AWS SigV4 headers on S3 request");
          if !force_timeout then
            Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Timed_out { after_seconds = 30.0 }))
          else
            match !force_status with
            | Some 403 ->
                Ok { status = 403; headers = []
                   ; body = "<Error><Code>AccessDenied</Code><Message>Access Denied</Message></Error>" }
            | Some 404 ->
                Ok { status = 404; headers = []
                   ; body = "<Error><Code>NoSuchBucket</Code><Message>Not Found</Message></Error>" }
            | Some code -> Ok { status = code; headers = []; body = "" }
            | None ->
                let uri = Uri.of_string req.url in
                let raw_path = Uri.path uri in
                let bucket_prefix = "/studio-assets" in
                let key =
                  if String.equal raw_path bucket_prefix then ""
                  else if String.starts_with ~prefix:(bucket_prefix ^ "/") raw_path then
                    Uri.pct_decode
                      (String.sub raw_path (String.length bucket_prefix + 1)
                         (String.length raw_path - String.length bucket_prefix - 1))
                  else ""
                in
                (match req.method_ with
                 | S3_sigv4.GET when key = "" ->
                     let prefix = Option.value ~default:"" (Uri.get_query_param uri "prefix") in
                     let delimiter = Uri.get_query_param uri "delimiter" in
                     Ok { status = 200; headers = []; body = render_list ~prefix ~delimiter }
                 | S3_sigv4.GET ->
                     (match Hashtbl.find_opt objects key with
                      | None ->
                          let body =
                            "<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message></Error>"
                          in
                          if String.length body > max_body_bytes then
                            Error
                              (Masc_http_client.Request_failed
                                 (Masc_http_client.Pool.Body_limit_exceeded { status = 404; limit = max_body_bytes }))
                          else Ok { status = 404; headers = []; body }
                      | Some body ->
                          if String.length body > max_body_bytes then
                            Error
                              (Masc_http_client.Request_failed
                                 (Masc_http_client.Pool.Body_limit_exceeded { status = 200; limit = max_body_bytes }))
                          else Ok { status = 200; headers = []; body })
                 | S3_sigv4.PUT ->
                     let exclusive = header_ci "if-none-match" req.headers = Some "*" in
                     if exclusive && Hashtbl.mem objects key then
                       Ok { status = 412; headers = []
                          ; body = "<Error><Code>PreconditionFailed</Code><Message>Exists</Message></Error>" }
                     else (
                       Hashtbl.replace objects key req.body;
                       Ok { status = 200; headers = []; body = "" })
                 | S3_sigv4.HEAD | S3_sigv4.DELETE ->
                     Ok { status = 405; headers = []; body = "" }))
    }
  in
  S3_client.with_transport transport @@ fun () ->
  let ak = "TESTKEYID00000000001" in
  let sk = "test-secret-access-key-masc-storage-0001" in
  let connect () =
    Storage.set_s3 ~base_path ~name:"r2-studio"
      ~provider:S3_sigv4.Cloudflare_r2
      ~endpoint:"https://acct123.r2.cloudflarestorage.com"
      ~region:"auto"
      ~bucket:"studio-assets"
      ~prefix:"team"
      ~access_key_id:ak
      ~secret_access_key:sk
      ()
  in
  (* Failed probes never provision registry or credential files. *)
  force_status := Some 403;
  check "auth failure refuses registration" true (connect () = Error (Storage.S3_probe S3_client.Auth_failed));
  force_status := Some 404;
  check "missing bucket refuses registration" true
    (connect () = Error (Storage.S3_probe S3_client.Bucket_not_found));
  force_status := None;
  refuse_host := true;
  (match connect () with
   | Error (Storage.S3_probe (S3_client.Endpoint_refused _)) -> ()
   | _ -> Alcotest.fail "expected Endpoint_refused for private network address");
  refuse_host := false;
  check "failed probes left registry uncreated" false
    (Sys.file_exists (Filename.concat root "storage"));

  (* Successful connect stores public TOML without secrets and 0600 credentials separately. *)
  check "connect R2 bucket succeeds" true (connect () = Ok ());
  check "duplicate R2 registration refused" true (connect () = Error Storage.S3_already_registered);
  let public_toml = Fs_compat.load_file (Filename.concat root "storage/r2-studio.toml") in
  let contains_substring ~needle haystack =
    let n_len = String.length needle and h_len = String.length haystack in
    let rec scan i =
      if i + n_len > h_len then false
      else if String.sub haystack i n_len = needle then true
      else scan (i + 1)
    in
    n_len = 0 || scan 0
  in
  check "public TOML does not contain secret key" false
    (contains_substring ~needle:sk public_toml);
  check "public TOML does not contain raw access key" false
    (contains_substring ~needle:ak public_toml);
  check "public TOML stores masked hint" true
    (contains_substring ~needle:"****0001" public_toml);
  let cred_path = Filename.concat root "storage/.credentials/r2-studio.toml" in
  let cred_st = Unix.lstat cred_path in
  check "credentials file has 0600 permissions" true (cred_st.st_perm land 0o077 = 0);

  (* Inspect verifies credentials offline with zero network calls. *)
  let reqs_before_inspect = !request_count in
  let inspected = ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false)) in
  Alcotest.(check int) "inspect makes no network calls" reqs_before_inspect !request_count;
  let r2_info = List.find (fun (i : Storage.inspection) -> String.equal i.name "r2-studio") inspected in
  check "R2 inspection verified" true r2_info.directory_verified;
  Alcotest.(check string) "R2 display path" "s3://studio-assets/team" r2_info.path;
  (match r2_info.backend with
   | Storage.S3_inspection s3 ->
       Alcotest.(check string) "masked hint in inspection" "****0001" s3.access_key_hint;
       Alcotest.(check string) "R2 bucket in inspection" "studio-assets" s3.config.bucket
   | Storage.Local_inspection -> Alcotest.fail "expected S3_inspection");
  check "on-demand test_s3 passes" true (Storage.test_s3 ~base_path ~name:"r2-studio" = Ok ());

  (* Assign a Lane Add-on Read_write grant and run full Keeper_host_exchange transfer cycle. *)
  let lane : Storage.lane =
    { installation_id = "inst-r2"
    ; worker_revision = Agent_core_sha256.digest_string "worker"
    }
  in
  ok (Storage.change_lane ~base_path ~name:"r2-studio" ~expected_revision:r2_info.revision
        (Storage.Allow_lane { lane; permission = Storage.Read_write }));
  let room =
    match Exchange.select_lane ~base_path ~lane ~storage:"r2-studio" ~directory:[ "renders" ] ~access:Storage.Read_write with
    | Ok r -> r
    | Error err -> Alcotest.fail (Exchange.error_message err)
  in
  let sent =
    match Exchange.send room ~name:"frame.txt" ~content:"hello r2" with
    | Ok entry -> entry
    | Error err -> Alcotest.fail (Exchange.error_message err)
  in
  Alcotest.(check int) "uploaded byte count" 8 sent.bytes;
  check "identical retry is idempotent over 412" true
    (Result.is_ok (Exchange.send room ~name:"frame.txt" ~content:"hello r2"));
  check "conflicting content fails closed with Different_file" true
    (Exchange.send room ~name:"frame.txt" ~content:"different" = Error Exchange.Different_file);
  force_timeout := true;
  check "timeout during PUT reports Publication_uncertain" true
    (Exchange.send room ~name:"uncertain.txt" ~content:"x" = Error Exchange.Publication_uncertain);
  force_timeout := false;

  (* Seed an oversized object and a nested directory object to verify incoming classification. *)
  Hashtbl.replace objects "team/renders/huge.bin" (String.make 64 'z');
  Hashtbl.replace objects "team/renders/nested/child.txt" "nested";
  let listing =
    match Exchange.incoming room ~max_bytes:16 with
    | Ok l -> l
    | Error err -> Alcotest.fail (Exchange.error_message err)
  in
  Alcotest.(check (list (pair string int))) "lists files within size limit"
    [ "frame.txt", 8 ] listing.files;
  Alcotest.(check (list string)) "lists nested directory" [ "nested" ] listing.directories;
  Alcotest.(check (list string)) "classifies oversized object as unavailable"
    [ "huge.bin" ] listing.unavailable;
  check "downloads object bytes" true
    (Exchange.receive room ~name:"frame.txt" ~max_bytes:16 = Ok "hello r2");
  check "oversized download fails with Too_large" true
    (Exchange.receive room ~name:"huge.bin" ~max_bytes:16 = Error Exchange.Too_large);
  check "missing object fails with Unsupported_file" true
    (Exchange.receive room ~name:"missing.txt" ~max_bytes:16 = Error Exchange.Unsupported_file);

  (* Loosening credentials file permissions fails inspection and runtime resolution closed. *)
  Unix.chmod cred_path 0o644;
  let tampered =
    List.find (fun (i : Storage.inspection) -> String.equal i.name "r2-studio")
      (ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false)))
  in
  check "0644 credentials fails verification" false tampered.directory_verified;
  check "0644 credentials refuses runtime resolve" true
    (Storage.resolve_lane ~base_path ~lane ~name:"r2-studio" = Error Storage.Folder_unavailable);
  Unix.chmod cred_path 0o600;

  (* CAS removal removes both registration TOML and 0600 credentials file. *)
  let latest_rev =
    (List.find (fun (i : Storage.inspection) -> String.equal i.name "r2-studio")
       (ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false)))).revision
  in
  ok (Storage.remove_checked ~base_path ~name:"r2-studio" ~expected_revision:latest_rev);
  check "registration TOML removed" false
    (Sys.file_exists (Filename.concat root "storage/r2-studio.toml"));
  check "credentials file removed alongside registration" false
    (Sys.file_exists cred_path)
;;

let test_s3_request_target () =
  let target = Masc_http_client.Pool.For_testing.path_and_query in
  let key = "%ED%95%9C%EA%B8%80/C%2B%2B%2014%20%26%20%252F.txt" in
  let punctuation = "%21%24%26%27%28%29%2A%2B%2C%3B%3D%3A%40" in
  List.iter (fun (host, prefix) ->
    let path = prefix ^ "/" ^ punctuation ^ "/" ^ key in
    let uri = Uri.of_string ("https://" ^ host ^ path) in
    Alcotest.(check string) "preserve object key bytes" path
      (target ~path_encoding:`Unreserved uri);
    Alcotest.(check string) "ordinary HTTP still uses Uri.path" (Uri.path uri)
      (target uri))
    [ "objects.example.test", "/bucket"; "bucket.objects.example.test", "" ];
  let listing = "/bucket?continuation-token=M%2B3%2F%3D&prefix=a%2Bb%2F" in
  let uri = Uri.of_string ("https://objects.example.test" ^ listing) in
  Alcotest.(check string) "preserve pagination target" listing
    (target ~path_encoding:`Unreserved uri)
;;

let () =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Alcotest.run "Keeper storage"
    [ "registration",
      (if Sys.file_exists hdiutil
       then [ Alcotest.test_case "keep a folder when its drive is attached again" `Quick
                (with_workspace fs test_reattached_volume) ]
       else [])
      @
      [ Alcotest.test_case "share, revoke and preserve host data" `Quick (with_workspace fs test_grants)
      ; Alcotest.test_case "serialize stale revocations and keep an empty registration" `Quick
          (with_workspace fs test_concurrent_revoke)
      ; Alcotest.test_case "refuse unsafe or ambiguous declarations" `Quick (with_workspace fs test_authority)
      ; Alcotest.test_case "bind a folder to its volume" `Quick (with_workspace fs test_registered_volume)
      ; Alcotest.test_case "keep shares and registry outside mounted config" `Quick (with_workspace fs test_config_mount)
      ; Alcotest.test_case "bind Lane grants to one installation revision" `Quick (with_workspace fs test_lane_grants)
      ; Alcotest.test_case "resolve the default folder name after waiting for the writer" `Quick
          (with_workspace fs test_preset_order_while_waiting)
      ; Alcotest.test_case "discover safe presets, register once and remove with CAS" `Quick
          (with_workspace fs test_presets_and_checked_remove)
      ; Alcotest.test_case "discover writable external drives and Linux/XDG local fallbacks" `Quick
          (with_workspace fs test_external_drives_and_linux_fallbacks)
      ; Alcotest.test_case "preserve S3 file names in HTTP targets" `Quick test_s3_request_target
      ; Alcotest.test_case "connect S3/R2 bucket with 0600 credentials and exchange objects" `Quick
          (with_workspace fs test_s3_bucket_lifecycle_and_exchange)
      ]
    ; "transfer",
      [ Alcotest.test_case "invalid selectors fail before transfer" `Quick test_storage_requests
      ; Alcotest.test_case "two Keepers share bytes and preserve conflicts" `Quick (with_workspace fs test_transfer)
      ; Alcotest.test_case "simultaneous publications" `Quick (with_workspace fs (test_concurrent fs))
      ; Alcotest.test_case "unpublished payloads remain private" `Quick (with_workspace fs test_hidden_stage)
      ; Alcotest.test_case "a synced directory moves during publication" `Quick (with_workspace fs test_moving_parent)
      ; Alcotest.test_case "private outbox moves while queued or after creation" `Quick
          (with_workspace fs test_moving_private_outbox)
      ; Alcotest.test_case "failure after creation" `Quick (with_workspace fs test_failed_sync)
      ; Alcotest.test_case "confine names and pin the selected directory" `Quick (with_workspace fs test_no_escape)
      ; Alcotest.test_case "leave the settings of git to the host" `Quick
          (with_workspace fs test_git_settings_stay_the_hosts)
      ]
    ]
;;
