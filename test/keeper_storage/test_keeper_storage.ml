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
    ]
;;
