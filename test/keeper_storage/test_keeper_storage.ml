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

let test_authority ~base_path ~root ~path =
  let a = grant "writer" Read_write in
  let name = "team" in
  let set name path = Storage.set ~base_path ~name ~path ~grants:[a] in
  let resolve () = Storage.resolve ~base_path ~keeper:"writer" ~uid:(Some a.uid) ~name in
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

let test_config_mount ~base_path ~root ~path =
  let a = grant "writer" Read_write and name = "team" in
  let set () = Storage.set ~base_path ~name ~path ~grants:[a] in
  let resolve () = Storage.resolve ~base_path ~keeper:"writer" ~uid:(Some a.uid) ~name in
  let with_override config f =
    let saved = Sys.getenv_opt "MASC_CONFIG_DIR" in
    Unix.putenv "MASC_CONFIG_DIR" config;
    Fun.protect f ~finally:(fun () ->
      match saved with
      | Some old -> Unix.putenv "MASC_CONFIG_DIR" old
      | None -> Unix.unsetenv "MASC_CONFIG_DIR")
  in
  let selected = Filename.concat base_path "selected-config" in
  with_override selected (fun () -> ok (set ()));
  let subtree = Filename.concat path "configuration" in
  Unix.mkdir subtree 0o700;
  Unix.symlink subtree selected;
  with_override selected (fun () ->
    expect_error "cannot share a parent of mounted config" Folder_unavailable (set ());
    expect_error "override changed after registration" Folder_unavailable (resolve ()));
  with_override (Filename.concat root "storage") (fun () ->
    expect_error "mounted registry cannot store a grant" Registry_unavailable (set ());
    expect_error "mounted registry cannot provide a grant" Registry_unavailable (resolve ()));
  ignore (ok (resolve ()))
;;

module Exchange = Masc.Keeper_host_exchange

let transferred = function
  | Ok result -> result
  | Error reason -> Alcotest.fail (Exchange.error_message reason)
;;

let share ~base_path ~directory (g : Storage.grant) =
  Exchange.select ~base_path ~keeper:(Name.to_string g.keeper) ~uid:(Some g.uid)
    ~access:g.access (Shared {storage = "team"; directory}) |> transferred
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

let test_concurrent ~base_path ~root:_ ~path =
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
  both (put first "track" "top") (put nested "track" "nested");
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

let () =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Alcotest.run "Keeper storage"
    [ "registration",
      [ Alcotest.test_case "share, revoke and preserve host data" `Quick (with_workspace fs test_grants)
      ; Alcotest.test_case "refuse unsafe or ambiguous declarations" `Quick (with_workspace fs test_authority)
      ; Alcotest.test_case "keep shares and registry outside mounted config" `Quick (with_workspace fs test_config_mount)
      ]
    ; "transfer",
      [ Alcotest.test_case "invalid selectors fail before transfer" `Quick test_storage_requests
      ; Alcotest.test_case "two Keepers share bytes and preserve conflicts" `Quick (with_workspace fs test_transfer)
      ; Alcotest.test_case "simultaneous publications" `Quick (with_workspace fs test_concurrent)
      ; Alcotest.test_case "confine names and pin the selected directory" `Quick (with_workspace fs test_no_escape)
      ]
    ]
;;
