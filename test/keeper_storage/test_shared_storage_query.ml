module Storage = Masc.Keeper_storage
module Uid = Keeper_id.Uid
module Json = Yojson.Safe.Util

type query =
  ?caller:Masc.Auth_gate.authenticated -> ?reads_keeper:(string -> bool) -> unit -> Yojson.Safe.t

let with_workspace f () =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  let base_path = Unix.realpath (Filename.temp_dir "masc-shared-query-" "") in
  Fun.protect ~finally:(fun () -> Eio.Path.rmtree Eio.Path.(fs / base_path)) @@ fun () ->
  Unix.mkdir (Common.masc_dir_from_base_path ~base_path) 0o700;
  let config = Masc.Workspace.default_config base_path in
  let query ?(caller = Masc_test_deps.operator_caller ()) ?reads_keeper () =
    let query =
      "{ sharedStorage { name path directoryVerified grants { keeperName access identity } } }"
    in
    let response = Masc.Graphql_api.handle_query ~config ~caller ?reads_keeper ~query () in
    Yojson.Safe.from_string response.body
  in
  f ~base_path query
;;

let grant name access =
  Storage.{ keeper = Result.get_ok (Keeper_id.Keeper_name.of_string name)
          ; uid = Uid.generate (); access }
;;

let persist ~base_path (grant : Storage.grant) =
  let keeper_name = Keeper_id.Keeper_name.to_string grant.keeper in
  let dir = Common.keepers_runtime_dir_of_base ~base_path in
  Fs_compat.mkdir_p dir;
  let meta = Result.get_ok (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name])) in
  let meta = {meta with keeper_id = Some grant.uid} in
  let leaf = Keeper_runtime_root_entry.keeper_basename ~keeper_name Keeper_runtime_root_entry.Metadata in
  Fs_compat.save_file (Filename.concat dir leaf)
    (Yojson.Safe.to_string (Masc.Keeper_meta_json.meta_to_json meta))
;;

let rows response =
  response |> Json.member "data" |> Json.member "sharedStorage" |> Json.to_list
;;

let test_query ~base_path (query : query) =
  let writer = grant "audio-author" Read_write and reader = grant "audio-listener" Read in
  let name = "studio" and path = Filename.concat base_path "팀 드라이브" in
  let check = Alcotest.(check bool) in
  check "empty registry" true (rows (query ()) = []);
  Unix.mkdir path 0o700;
  persist ~base_path writer;
  Result.get_ok (Storage.set ~base_path ~name ~path ~grants:[writer; reader]);
  let worker = { (Masc_test_deps.operator_caller ()) with role = Masc_domain.Worker } in
  let denied = query ~caller:worker ~reads_keeper:(fun _ -> Alcotest.fail "read before authorization") () in
  check "ordinary workspace readers cannot see host paths or grants" true
    (Json.member "data" denied = `Null && Json.to_list (Json.member "errors" denied) <> []);
  let read ?reads_keeper () =
    match rows (query ?reads_keeper ()) with
    | [folder] -> folder
    | _ -> Alcotest.fail "expected one registration"
  in
  let grants folder =
    let text row field = Json.member field row |> Json.to_string in
    Json.member "grants" folder |> Json.to_list
    |> List.map (fun row -> text row "keeperName", text row "access", text row "identity")
  in
  let expected = Alcotest.(list (triple string string string)) in
  let read_all () = read ~reads_keeper:(Fun.const true) () in
  Alcotest.check expected "missing metadata leaves only that grant unverified"
    ["audio-author", "READ_WRITE", "CURRENT"; "audio-listener", "READ", "UNVERIFIED"]
    (grants (read_all ()));
  persist ~base_path reader;
  Alcotest.check expected "without reads_keeper the admin sees stored grants but no verified identities"
    ["audio-author", "READ_WRITE", "UNVERIFIED"; "audio-listener", "READ", "UNVERIFIED"]
    (grants (read ()));
  let folder = read_all () in
  check "registered host directory" true
    (Json.member "name" folder = `String name && Json.member "path" folder = `String path
     && Json.member "directoryVerified" folder = `Bool true);
  Alcotest.check expected "actual grants"
    ["audio-author", "READ_WRITE", "CURRENT"; "audio-listener", "READ", "CURRENT"] (grants folder);
  Alcotest.check expected "a private Keeper's current identity is not disclosed"
    ["audio-author", "READ_WRITE", "CURRENT"; "audio-listener", "READ", "UNVERIFIED"]
    (grants (read ~reads_keeper:(String.equal "audio-author") ()));
  persist ~base_path (grant "audio-author" Read_write);
  Unix.rename path (path ^ ".old");
  Unix.mkdir path 0o700;
  let replaced = read_all () in
  check "a replacement directory is not verified" true
    (Json.member "directoryVerified" replaced = `Bool false);
  Alcotest.check expected "a new Keeper does not inherit the old Keeper's grant"
    ["audio-author", "READ_WRITE", "REPLACED"; "audio-listener", "READ", "CURRENT"] (grants replaced);
  Result.get_ok (Storage.remove ~base_path ~name);
  check "registration removed" true (rows (query ()) = [] && Sys.is_directory path)
;;

let test_failure ~base_path (query : query) =
  let registry = Filename.concat (Common.masc_dir_from_base_path ~base_path) "storage" in
  Unix.mkdir registry 0o700;
  Fs_compat.save_file (Filename.concat registry "invalid.toml") "not a declaration";
  let response = query () in
  Alcotest.(check bool) "a broken registry is not an empty one" true
    (Json.member "data" response = `Null && Json.to_list (Json.member "errors" response) <> [])
;;

let () =
  Alcotest.run "Shared storage"
    [ "query",
      [ Alcotest.test_case "admin inventory and identity checks" `Quick (with_workspace test_query)
      ; Alcotest.test_case "failed inventory" `Quick (with_workspace test_failure)
      ]
    ]
;;
