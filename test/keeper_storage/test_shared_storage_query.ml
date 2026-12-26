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
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Unix.mkdir (Common.masc_dir_from_base_path ~base_path) 0o700;
  let config = Masc.Workspace.default_config base_path in
  let query ?(caller = Masc_test_deps.operator_caller ()) ?reads_keeper () =
    let query =
      "{ sharedStorage { name path directoryVerified grants { keeperName access identity } } }"
    in
    let response = Masc_test_graphql.handle_query ~config ~caller ?reads_keeper ~query () in
    Yojson.Safe.from_string response.body
  in
  f ~base_path query
;;

let grant name access =
  Storage.{ keeper = Result.get_ok (Keeper_id.Keeper_name.of_string name)
          ; uid = Uid.generate (); access }
;;

let persist ?(enabled = true) ?(deny_transfer = false) ~base_path (grant : Storage.grant) =
  let keeper_name = Keeper_id.Keeper_name.to_string grant.keeper in
  let dir = Common.keepers_runtime_dir_of_base ~base_path in
  Fs_compat.mkdir_p dir;
  let meta = Result.get_ok (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name])) in
  let meta = {meta with keeper_id = Some grant.uid} in
  let profiles = Filename.concat base_path ".masc/config/keepers" in
  Fs_compat.mkdir_p profiles;
  Fs_compat.save_file (Filename.concat profiles (keeper_name ^ ".toml"))
    (Printf.sprintf
       "[keeper]\nname = %S\ninstructions = \"Shared storage test\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n[keeper.tools]\nmasc_enabled = %b\ndeny = [%s]\n"
       keeper_name enabled (if deny_transfer then "\"keeper_artifact_transfer\"" else ""));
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
  let read ~reads_keeper () =
    match rows (query ~reads_keeper ()) with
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
  Alcotest.check expected "an admin who may read no Keeper sees stored grants but no verified identities"
    ["audio-author", "READ_WRITE", "UNVERIFIED"; "audio-listener", "READ", "UNVERIFIED"]
    (grants (read ~reads_keeper:(Fun.const false) ()));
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

let run ~base_path ?(caller = Masc_test_deps.operator_caller ())
    ?(reads_keeper = Fun.const true) ?(allow_mutations = true) ?variables_json query =
  let config = Masc.Workspace.default_config base_path in
  let response = Masc_test_graphql.handle_query ~config ~caller ~reads_keeper
      ~allow_mutations ?variables_json ~query () in
  Yojson.Safe.from_string response.body
;;

let test_volume ~base_path (_ : query) =
  let path = Filename.concat base_path "volume" in
  Unix.mkdir path 0o700;
  Result.get_ok (Storage.set ~base_path ~name:"volume" ~path ~grants:[]);
  let volume () =
    match rows (run ~base_path
        "{ sharedStorage { volume { totalBytes availableBytes usedPercent level sharesWorkspaceDisk } } }") with
    | [row] -> Json.member "volume" row
    | _ -> Alcotest.fail "expected one registration"
  in
  let measured = volume () in
  let bytes field = Json.member field measured |> Json.to_string |> int_of_string in
  let total = bytes "totalBytes" and available = bytes "availableBytes" in
  let used = Json.member "usedPercent" measured |> Json.to_number in
  let check = Alcotest.(check bool) in
  check "statvfs of the folder's disk" true
    (total > 0 && 0 <= available && available <= total && 0.0 <= used && used <= 100.0);
  check "a level from the host disk thresholds" true
    (List.mem (Json.member "level" measured) [`String "ROOMY"; `String "LOW"; `String "CRITICAL"]);
  check "a folder inside the workspace shares the .masc disk" true
    (Json.member "sharesWorkspaceDisk" measured = `Bool true);
  Unix.rename path (path ^ ".old");
  Unix.mkdir path 0o700;
  check "a replaced directory is not measured" true (volume () = `Null)
;;

let revision_of_text text = Agent_core_sha256.of_hex text |> Result.get_ok

let revision ~base_path =
  match rows (run ~base_path "{ sharedStorage { revision } }") with
  | [row] -> Json.member "revision" row |> Json.to_string
  | _ -> Alcotest.fail "expected a single storage revision"
;;

let candidates ~base_path ?reads_keeper () =
  run ~base_path ?reads_keeper "{ sharedStorageCandidates { keeperName keeperRevision } }"
  |> Json.member "data" |> Json.member "sharedStorageCandidates" |> Json.to_list
  |> List.map (fun row ->
    Json.member "keeperName" row |> Json.to_string,
    Json.member "keeperRevision" row |> Json.to_string)
;;

let edit ~base_path ?caller ?reads_keeper ?allow_mutations ?keeper_revision
    ~expected keeper action =
  let variables_json = `Assoc
    [ "storage", `String "studio"; "revision", `String expected
    ; "name", `String keeper; "action", `String action
    ; "identity", (match keeper_revision with Some id -> `String id | None -> `Null)
    ]
  in
  run ~base_path ?caller ?reads_keeper ?allow_mutations ~variables_json
    {|mutation Edit($storage: String!, $revision: String!, $name: String!,
                    $action: SharedStorageGrantAction!, $identity: String) {
        changeSharedStorageGrant(storage: $storage, expectedRevision: $revision,
          keeperName: $name, action: $action, keeperRevision: $identity)
      }|}
;;

let check_status expected response =
  Alcotest.(check string) (Yojson.Safe.to_string response) expected
    (response |> Json.member "data" |> Json.member "changeSharedStorageGrant" |> Json.to_string)
;;

let test_assign ~base_path (_ : query) =
  let module Exchange = Masc.Keeper_host_exchange in
  let author = grant "audio-author" Read_write and guest = grant "audio-guest" Read in
  let path = Filename.concat base_path "Studio" in
  Unix.mkdir path 0o700;
  persist ~base_path author;
  persist ~base_path guest;
  persist ~base_path ~enabled:false (grant "tools-off" Read);
  let register () = Result.get_ok (Storage.set ~base_path ~path ~name:"studio" ~grants:[]) in
  register ();
  let keepers = candidates ~base_path () in
  Alcotest.(check (list string)) "offer only enabled Keepers" ["audio-author"; "audio-guest"]
    (List.map fst keepers);
  let author_id = List.assoc "audio-author" keepers in
  let select (g : Storage.grant) access =
    Exchange.select ~base_path ~keeper:(Keeper_id.Keeper_name.to_string g.keeper)
      ~uid:(Some g.uid) ~access (Shared {storage = "studio"; directory = []})
  in
  let check_denied g access =
    Alcotest.(check bool) "no transfer right" true
      (select g access = Error (Exchange.Storage_error Denied))
  in
  let assign expected action = edit ~base_path ~expected ~keeper_revision:author_id "audio-author" action in
  let original = revision ~base_path in
  check_denied author Read;
  check_status "SAVED" (assign original "ALLOW_READ_WRITE");
  let folder = Result.get_ok (select author Read_write) in
  let content = "wave\000\255" and name = "take.wav" in
  ignore (Result.get_ok (Exchange.send folder ~name ~content));
  check_status "SAVED" (edit ~base_path ~expected:(revision ~base_path)
    ~keeper_revision:(List.assoc "audio-guest" keepers) "audio-guest" "ALLOW_READ");
  let receive g = Exchange.receive (Result.get_ok (select g Read)) ~name ~max_bytes:64 in
  Alcotest.(check bool) "guest receives the author's bytes" true (receive guest = Ok content);
  check_denied guest Read_write;
  check_status "SAVED" (assign (revision ~base_path) "ALLOW_READ");
  check_denied author Read_write;
  Alcotest.(check bool) "downgrade retains read" true (receive author = Ok content);
  let revoke name =
    check_status "SAVED" (edit ~base_path ~expected:(revision ~base_path) name "REVOKE")
  in
  revoke "audio-author";
  check_denied author Read;
  Alcotest.(check bool) "other grants preserved" true (receive guest = Ok content);
  revoke "audio-guest";
  check_denied guest Read;
  check_status "REGISTRATION_CHANGED" (assign original "ALLOW_READ_WRITE");
  check_denied author Read;
  let before_remove = revision ~base_path in
  Result.get_ok (Storage.remove ~base_path ~name:"studio");
  register ();
  check_status "REGISTRATION_CHANGED" (assign before_remove "ALLOW_READ_WRITE");
  check_denied author Read;
  Alcotest.(check string) "host file preserved" content (Fs_compat.load_file (Filename.concat path name))
;;

let test_edit_authority ~base_path (_ : query) =
  let writer = grant "audio-author" Read_write in
  let path = Filename.concat base_path "Studio" in
  Unix.mkdir path 0o700;
  persist ~base_path writer;
  Result.get_ok (Storage.set ~base_path ~path ~name:"studio" ~grants:[]);
  let worker = { (Masc_test_deps.operator_caller ()) with role = Masc_domain.Worker } in
  let denied label response =
    Alcotest.(check bool) label true
      (Json.member "data" response = `Null && Json.to_list (Json.member "errors" response) <> [])
  in
  denied "worker cannot enumerate grant candidates" (run ~base_path ~caller:worker
    "{ sharedStorageCandidates { keeperName } }");
  let hidden = Fun.const false in
  Alcotest.(check bool) "private record outside caller scope" true
    (candidates ~base_path ~reads_keeper:hidden () = []);
  let identity () = List.assoc "audio-author" (candidates ~base_path ()) in
  let initial = identity () in
  let before = revision ~base_path in
  let assign ?caller ?allow_mutations ?reads_keeper ?(expected = before) keeper_revision =
    edit ~base_path ?caller ?allow_mutations ?reads_keeper ~expected ~keeper_revision
      "audio-author" "ALLOW_READ_WRITE"
  in
  denied "worker cannot grant" (assign ~caller:worker initial);
  denied "GET cannot mutate" (assign ~allow_mutations:false initial);
  denied "grant checks Keeper read access again" (assign ~reads_keeper:hidden initial);
  denied "text that is no revision names no Keeper identity" (assign "an identity");
  denied "grant needs the selected identity"
    (edit ~base_path ~expected:before "audio-author" "ALLOW_READ");
  persist ~base_path ~enabled:false writer;
  check_status "KEEPER_CHANGED" (assign initial);
  persist ~base_path ~deny_transfer:true writer;
  Alcotest.(check bool) "profile denies only file transfer" true (candidates ~base_path () = []);
  check_status "KEEPER_CHANGED" (assign initial);
  let replacement = grant "audio-author" Read in
  persist ~base_path replacement;
  check_status "KEEPER_CHANGED" (assign initial);
  let latest = identity () in
  check_status "SAVED" (assign latest);
  let after = revision ~base_path in
  persist ~base_path writer;
  check_status "KEEPER_CHANGED" (assign ~expected:after (identity ()));
  let grants () = List.concat_map (fun (f : Storage.folder) -> f.grants)
      (Result.get_ok (Storage.list ~base_path)) in
  Alcotest.(check bool) "no silent rebinding on an access edit" true
    (grants () = [{replacement with access = Read_write}]);
  Unix.rename path (path ^ ".offline");
  Unix.mkdir path 0o700;
  check_status "SAVED" (edit ~base_path ~reads_keeper:hidden ~expected:after "audio-author" "REVOKE");
  check_status "DIRECTORY_UNAVAILABLE" (assign ~expected:(revision ~base_path) (identity ()));
  Alcotest.(check bool) "a replacement directory stays unassigned" true (grants () = [])
;;

(* A registration written while the rule still let a Keeper be named so. *)
let test_a_refused_name_takes_the_folder_from_no_other_keeper ~base_path (query : query) =
  let author = grant "audio-author" Read_write and gone = grant "audio-listener" Read in
  let refused = "docker" in
  let folder_at name =
    let path = Filename.concat base_path name in
    Unix.mkdir path 0o700;
    path
  in
  Result.get_ok (Storage.set ~base_path ~name:"studio" ~path:(folder_at "Studio") ~grants:[author; gone]);
  Result.get_ok (Storage.set ~base_path ~name:"team" ~path:(folder_at "Team") ~grants:[author]);
  let registration =
    Filename.concat (Common.masc_dir_from_base_path ~base_path)
      (Filename.concat Storage.registry_dirname "studio.toml") in
  Fs_compat.save_file registration
    (String_util.replace_substring ~needle:"\"audio-listener\"" ~by:(Printf.sprintf "%S" refused)
       (Fs_compat.load_file registration));
  let visible keeper (g : Storage.grant) =
    Result.get_ok (Storage.visible ~base_path ~keeper ~uid:(Some g.uid)) in
  let check = Alcotest.(check bool) in
  let sees_both label =
    check label true (visible "audio-author" author = ["studio", Storage.Read_write; "team", Read_write]) in
  sees_both "the other Keeper keeps both folders";
  check "the refused name lets nobody in" true (visible refused gone = []);
  let studio () =
    List.find (fun folder -> Json.member "name" folder = `String "studio")
      (rows (query ~reads_keeper:(Fun.const true) ())) in
  let named () =
    Json.member "grants" (studio ()) |> Json.to_list
    |> List.map (fun row -> Json.member "keeperName" row |> Json.to_string) in
  Alcotest.(check (list string)) "the operator sees the row" ["audio-author"; refused] (named ());
  let revision () =
    let folder = List.find (fun (f : Storage.inspection) -> String.equal f.name "studio")
        (Result.get_ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const true))) in
    Agent_core_sha256.to_hex folder.revision in
  check_status "REGISTRATION_CHANGED" (edit ~base_path ~expected:(revision ()) "audio-listener" "REVOKE");
  Alcotest.(check (list string)) "it stays until it is revoked" ["audio-author"; refused] (named ());
  check_status "SAVED" (edit ~base_path ~expected:(revision ()) refused "REVOKE");
  Alcotest.(check (list string)) "and can revoke it" ["audio-author"] (named ());
  sees_both "the other Keeper still has both folders"
;;

let test_addon_grants ~base_path (_query : query) =
  let path = Filename.concat base_path "Studio" in
  Unix.mkdir path 0o700;
  let name = "studio" and installation_id = "review" in
  let lane = Storage.{installation_id;worker_revision=Agent_core_sha256.digest_string "worker"} in
  let worker_revision = Agent_core_sha256.to_hex lane.worker_revision in
  Result.get_ok (Storage.set ~base_path ~name ~path ~grants:[]);
  let before = revision ~base_path in
  let edit ?caller ?allow_mutations ?worker_revision ~expected action =
    let variables_json = `Assoc ["storage",`String name; "id",`String installation_id;
      "revision",`String expected; "action",`String action;
      "worker", Option.fold ~none:`Null ~some:(fun s -> `String s) worker_revision] in
    run ~base_path ?caller ?allow_mutations ~variables_json
      {|mutation Edit($storage: String!, $revision: String!, $id: String!,
                      $action: SharedStorageGrantAction!, $worker: String) {
          changeSharedStorageAddonGrant(storage: $storage, expectedRevision: $revision,
            installationId: $id, action: $action, workerRevision: $worker)
        }|}
  in
  let denied label response =
    Alcotest.(check bool) label true
      (Json.member "data" response = `Null && Json.to_list (Json.member "errors" response) <> [])
  in
  let status expected response =
    Alcotest.(check string) "addon outcome" expected
      (response |> Json.member "data" |> Json.member "changeSharedStorageAddonGrant" |> Json.to_string)
  in
  let worker = { (Masc_test_deps.operator_caller ()) with role = Masc_domain.Worker } in
  denied "worker cannot enumerate installations" (run ~base_path ~caller:worker
    "{ sharedStorageAddons { installationId } }");
  denied "a grant needs a revision" (edit ~expected:before "ALLOW_READ");
  denied "text that is no revision names no worker" (edit ~expected:before ~worker_revision:"a worker" "ALLOW_READ");
  status "ADDON_CHANGED" (edit ~expected:before ~worker_revision "ALLOW_READ_WRITE");
  Result.get_ok (Storage.change_lane ~base_path ~name ~expected_revision:(revision_of_text before)
    (Allow_lane {lane; permission=Read}));
  let expected = revision ~base_path in
  let saved = run ~base_path "{ sharedStorage { laneGrants { installationId access workerRevision } } }"
    |> rows |> List.hd |> Json.member "laneGrants" |> Json.to_list |> List.hd in
  Alcotest.(check string) "saved identity" worker_revision (Json.member "workerRevision" saved |> Json.to_string);
  denied "worker cannot revoke" (edit ~caller:worker ~expected "REVOKE");
  denied "GET cannot revoke" (edit ~allow_mutations:false ~expected "REVOKE");
  denied "no replacement identity on revoke" (edit ~worker_revision ~expected "REVOKE");
  status "REGISTRATION_CHANGED" (edit ~expected:before "REVOKE");
  Unix.rename path (path ^ ".offline");
  status "SAVED" (edit ~expected "REVOKE");
  Alcotest.(check bool) "uninstalled worker can be revoked offline" true
    (Storage.visible_to_lane ~base_path ~lane = Ok [])
;;

let test_presets_and_lifecycle ~base_path (_query : query) =
  let temp_home = Filename.concat base_path "operator-home" in
  let icloud = Filename.concat temp_home "Library/Mobile Documents/com~apple~CloudDocs" in
  Fs_compat.mkdir_p icloud;
  let prev_home = Sys.getenv_opt "HOME" in
  let prev_xdg = Sys.getenv_opt "XDG_DATA_HOME" in
  Fun.protect ~finally:(fun () ->
    (match prev_home with
     | Some h -> Unix.putenv "HOME" h
     | None -> Unix.unsetenv "HOME");
    match prev_xdg with
    | Some d -> Unix.putenv "XDG_DATA_HOME" d
    | None -> Unix.unsetenv "XDG_DATA_HOME")
  @@ fun () ->
  Unix.putenv "HOME" temp_home;
  Unix.unsetenv "XDG_DATA_HOME";
  let denied label response =
    Alcotest.(check bool) label true
      (Json.member "data" response = `Null && Json.to_list (Json.member "errors" response) <> [])
  in
  let worker = { (Masc_test_deps.operator_caller ()) with role = Masc_domain.Worker } in
  denied "worker cannot read presets"
    (run ~base_path ~caller:worker "{ sharedStoragePresets { id provider targetPath } }");
  let register ?caller ?allow_mutations ?name ?subfolder preset_id =
    let opt = function None -> `Null | Some s -> `String s in
    let variables_json =
      `Assoc [ "presetId", `String preset_id; "name", opt name; "subfolder", opt subfolder ]
    in
    run ~base_path ?caller ?allow_mutations ~variables_json
      {|mutation Reg($presetId: String!, $name: String, $subfolder: String) {
          registerSharedStoragePreset(presetId: $presetId, name: $name, subfolder: $subfolder)
        }|}
  in
  let remove ?caller ?allow_mutations storage expected =
    let variables_json =
      `Assoc [ "storage", `String storage; "revision", `String expected ]
    in
    run ~base_path ?caller ?allow_mutations ~variables_json
      {|mutation Rem($storage: String!, $revision: String!) {
          removeSharedStorage(storage: $storage, expectedRevision: $revision)
        }|}
  in
  let reg_status expected resp =
    Alcotest.(check string) (Yojson.Safe.to_string resp) expected
      (resp |> Json.member "data" |> Json.member "registerSharedStoragePreset" |> Json.to_string)
  in
  let rem_status expected resp =
    Alcotest.(check string) (Yojson.Safe.to_string resp) expected
      (resp |> Json.member "data" |> Json.member "removeSharedStorage" |> Json.to_string)
  in
  denied "worker cannot register preset" (register ~caller:worker "icloud");
  denied "GET cannot register preset" (register ~allow_mutations:false "icloud");
  let presets_before =
    run ~base_path
      "{ sharedStoragePresets { id provider defaultName directoryExists registeredName defaultNameTaken } }"
    |> Json.member "data" |> Json.member "sharedStoragePresets" |> Json.to_list
    |> List.filter (fun row -> Json.member "provider" row <> `String "EXTERNAL_DRIVE")
  in
  Alcotest.(check (list string)) "admin discovers icloud and local presets"
    ["icloud"; "local"]
    (List.map (fun row -> Json.member "id" row |> Json.to_string) presets_before);
  reg_status "PRESET_UNAVAILABLE" (register "nonexistent");
  reg_status "INVALID_SUBFOLDER" (register ~subfolder:"../escape" "icloud");
  reg_status "INVALID_NAME" (register ~name:"BAD/NAME" "icloud");
  reg_status "REGISTERED" (register "icloud");
  reg_status "ALREADY_REGISTERED" (register "icloud");
  let icloud_rev = revision ~base_path in
  let presets_after =
    run ~base_path "{ sharedStoragePresets { id registeredName directoryExists defaultNameTaken } }"
    |> Json.member "data" |> Json.member "sharedStoragePresets" |> Json.to_list
  in
  let icloud_row =
    List.find (fun row -> Json.member "id" row = `String "icloud") presets_after
  in
  Alcotest.(check bool) "preset reports connected state" true
    (Json.member "registeredName" icloud_row = `String "icloud"
     && Json.member "directoryExists" icloud_row = `Bool true
     && Json.member "defaultNameTaken" icloud_row = `Bool true);
  reg_status "REGISTERED" (register ~name:"studio" ~subfolder:"renders" "local");
  denied "worker cannot remove" (remove ~caller:worker "icloud" icloud_rev);
  denied "GET cannot remove" (remove ~allow_mutations:false "icloud" icloud_rev);
  denied "text that is no revision is a bad argument" (remove "icloud" "stale-revision");
  rem_status "REGISTRATION_CHANGED"
    (remove "icloud" Agent_core_sha256.(to_hex (digest_string "an earlier registration")));
  rem_status "REMOVED" (remove "icloud" icloud_rev);
  rem_status "REGISTRATION_CHANGED" (remove "icloud" icloud_rev);
  Alcotest.(check (list string)) "only studio remains" ["studio"]
    (rows (run ~base_path "{ sharedStorage { name } }")
     |> List.map (fun row -> Json.member "name" row |> Json.to_string));
  (* Verify Linux/container XDG_DATA_HOME fallback through GraphQL when HOME is absent. *)
  let xdg_home = Filename.concat base_path "xdg-home" in
  Fs_compat.mkdir_p xdg_home;
  Unix.unsetenv "HOME";
  Unix.putenv "XDG_DATA_HOME" xdg_home;
  let xdg_presets =
    run ~base_path "{ sharedStoragePresets { id provider accountLabel targetPath } }"
    |> Json.member "data" |> Json.member "sharedStoragePresets" |> Json.to_list
  in
  let local_xdg =
    List.find (fun row -> Json.member "id" row = `String "local-xdg") xdg_presets
  in
  Alcotest.(check bool) "XDG fallback surfaces through GraphQL" true
    (Json.member "provider" local_xdg = `String "LOCAL"
     && Json.member "accountLabel" local_xdg = `String "XDG"
     && Json.member "targetPath" local_xdg = `String (Filename.concat xdg_home "masc-shared"));
  reg_status "REGISTERED" (register ~name:"xdg-shared" "local-xdg")
;;

let test_s3_graphql_lifecycle ~base_path (_query : query) =
  let module S3_client = Masc.Keeper_s3_client in
  let fixed_now = Option.get (Ptime.of_date_time ((2026, 12, 14), ((5, 0, 0), 0))) in
  let status_code = ref 200 in
  let transport : S3_client.transport =
    { resolve = (fun _ -> Ok [ Eio.Net.Ipaddr.of_raw "\001\001\001\001" ])
    ; now = (fun () -> Some fixed_now)
    ; send =
        (fun ~resolved_addresses:_ ~max_body_bytes:_ _req ->
          match !status_code with
          | 200 ->
              Ok { status = 200; headers = []
                 ; body = "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>" }
          | 403 ->
              Ok { status = 403; headers = []
                 ; body = "<Error><Code>AccessDenied</Code><Message>Denied</Message></Error>" }
          | code -> Ok { status = code; headers = []; body = "" })
    }
  in
  S3_client.with_transport transport @@ fun () ->
  let worker = { (Masc_test_deps.operator_caller ()) with role = Masc_domain.Worker } in
  let denied label response =
    Alcotest.(check bool) label true
      (Json.member "data" response = `Null && Json.to_list (Json.member "errors" response) <> [])
  in
  let connect ?caller ?allow_mutations ?(name = "r2-assets") () =
    let variables_json =
      `Assoc
        [ "name", `String name
        ; "provider", `String "CLOUDFLARE_R2"
        ; "endpoint", `String "https://acct123.r2.cloudflarestorage.com"
        ; "region", `String "auto"
        ; "bucket", `String "studio-assets"
        ; "prefix", `String "team"
        ; "pathStyle", `Bool true
        ; "accessKeyId", `String "TESTKEYID00000000001"
        ; "secretAccessKey", `String "test-secret-access-key-graphql-0001"
        ]
    in
    run ~base_path ?caller ?allow_mutations ~variables_json
      {|mutation ConnectS3(
          $name: String!, $provider: SharedStorageS3Provider!,
          $endpoint: String!, $region: String!, $bucket: String!,
          $prefix: String, $pathStyle: Boolean,
          $accessKeyId: String!, $secretAccessKey: String!
        ) {
          registerSharedStorageS3(
            name: $name, provider: $provider, endpoint: $endpoint,
            region: $region, bucket: $bucket, prefix: $prefix,
            pathStyle: $pathStyle, accessKeyId: $accessKeyId,
            secretAccessKey: $secretAccessKey
          ) { outcome detail }
        }|}
  in
  let probe ?caller ?allow_mutations storage =
    let variables_json = `Assoc [ "storage", `String storage ] in
    run ~base_path ?caller ?allow_mutations ~variables_json
      {|mutation ProbeS3($storage: String!) {
          testSharedStorageS3(storage: $storage) { outcome detail }
        }|}
  in
  denied "worker cannot connect S3" (connect ~caller:worker ());
  denied "GET cannot connect S3" (connect ~allow_mutations:false ());
  denied "worker cannot probe S3" (probe ~caller:worker "r2-assets");
  denied "GET cannot probe S3" (probe ~allow_mutations:false "r2-assets");

  status_code := 403;
  let auth_fail =
    connect () |> Json.member "data" |> Json.member "registerSharedStorageS3"
  in
  Alcotest.(check string) "403 surfaces AUTH_FAILED" "AUTH_FAILED"
    (Json.member "outcome" auth_fail |> Json.to_string);

  status_code := 200;
  let connected =
    connect () |> Json.member "data" |> Json.member "registerSharedStorageS3"
  in
  Alcotest.(check string) "connect succeeds" "CONNECTED"
    (Json.member "outcome" connected |> Json.to_string);
  let dup =
    connect () |> Json.member "data" |> Json.member "registerSharedStorageS3"
  in
  Alcotest.(check string) "duplicate connect returns ALREADY_REGISTERED" "ALREADY_REGISTERED"
    (Json.member "outcome" dup |> Json.to_string);

  let inv_resp =
    run ~base_path
      "{ sharedStorage { name path backend revision directoryVerified s3 { provider endpoint region bucket prefix pathStyle accessKeyHint } } }"
  in
  let raw_json = Yojson.Safe.to_string inv_resp in
  Alcotest.(check bool) "GraphQL response never leaks secret key" false
    (let needle = "test-secret-access-key-graphql-0001" in
     let n = String.length needle and h = String.length raw_json in
     let rec scan i =
       if i + n > h then false
       else if String.sub raw_json i n = needle then true
       else scan (i + 1)
     in
     scan 0);
  let row = List.hd (rows inv_resp) in
  let s3 = Json.member "s3" row in
  Alcotest.(check bool) "sharedStorage exposes masked S3 metadata" true
    (Json.member "name" row = `String "r2-assets"
     && Json.member "backend" row = `String "S3"
     && Json.member "path" row = `String "s3://studio-assets/team"
     && Json.member "directoryVerified" row = `Bool true
     && Json.member "provider" s3 = `String "CLOUDFLARE_R2"
     && Json.member "region" s3 = `String "auto"
     && Json.member "bucket" s3 = `String "studio-assets"
     && Json.member "prefix" s3 = `String "team"
     && Json.member "pathStyle" s3 = `Bool true
     && Json.member "accessKeyHint" s3 = `String "****0001");

  let probed_ok =
    probe "r2-assets" |> Json.member "data" |> Json.member "testSharedStorageS3"
  in
  Alcotest.(check string) "on-demand probe succeeds" "REACHABLE"
    (Json.member "outcome" probed_ok |> Json.to_string);
  let probed_missing =
    probe "missing" |> Json.member "data" |> Json.member "testSharedStorageS3"
  in
  Alcotest.(check string) "missing bucket probe reports NOT_FOUND" "NOT_FOUND"
    (Json.member "outcome" probed_missing |> Json.to_string);

  let rev = Json.member "revision" row |> Json.to_string in
  let removed =
    run ~base_path
      ~variables_json:(`Assoc [ "storage", `String "r2-assets"; "revision", `String rev ])
      {|mutation Rem($storage: String!, $revision: String!) {
          removeSharedStorage(storage: $storage, expectedRevision: $revision)
        }|}
    |> Json.member "data" |> Json.member "removeSharedStorage" |> Json.to_string
  in
  Alcotest.(check string) "CAS remove disconnects S3 bucket" "REMOVED" removed;
  Alcotest.(check (list string)) "inventory empty after remove" []
    (rows (run ~base_path "{ sharedStorage { name } }")
     |> List.map (fun r -> Json.member "name" r |> Json.to_string))
;;

let contains_substring ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i =
    if i + n > h then false
    else if String.sub haystack i n = needle then true
    else scan (i + 1)
  in
  n = 0 || scan 0
;;

let test_audit_logging ~base_path (_query : query) =
  let module Audit = Masc.Audit_log in
  let module Rows = Masc_test_deps.Audit_rows in
  Rows.with_events @@ fun audit_events ->
  let module S3_client = Masc.Keeper_s3_client in
  let config = Masc.Workspace.default_config base_path in
  let caller = Masc_test_deps.operator_caller () in
  let expected_actor = Masc.Auth_gate.actor_of_principal caller.principal in
  let fixed_now = Option.get (Ptime.of_date_time ((2026, 12, 14), ((5, 30, 0), 0))) in
  let transport : S3_client.transport =
    { resolve = (fun _ -> Ok [ Eio.Net.Ipaddr.of_raw "\001\001\001\001" ])
    ; now = (fun () -> Some fixed_now)
    ; send =
        (fun ~resolved_addresses:_ ~max_body_bytes:_ _req ->
          Ok { status = 200; headers = []
             ; body = "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>" })
    }
  in
  let secret_key = "test-audit-secret-key-must-not-leak-9876" in
  let raw_key_id = "TESTKEYIDAUDIT000001" in
  let file_secret = "SUPER_SECRET_SHARED_BODY_999" in
  (* 1. Control-plane S3 connect, probe, keeper grant, revoke, and remove *)
  S3_client.with_transport transport (fun () ->
    let _ =
      run ~base_path ~caller
        ~variables_json:(`Assoc
          [ "name", `String "r2-audit"
          ; "provider", `String "CLOUDFLARE_R2"
          ; "endpoint", `String "https://acct999.r2.cloudflarestorage.com"
          ; "region", `String "auto"
          ; "bucket", `String "audit-bucket"
          ; "prefix", `String "team"
          ; "pathStyle", `Bool true
          ; "accessKeyId", `String raw_key_id
          ; "secretAccessKey", `String secret_key
          ])
        {|mutation Connect($name: String!, $provider: SharedStorageS3Provider!,
            $endpoint: String!, $region: String!, $bucket: String!,
            $prefix: String, $pathStyle: Boolean,
            $accessKeyId: String!, $secretAccessKey: String!) {
            registerSharedStorageS3(
              name: $name, provider: $provider, endpoint: $endpoint,
              region: $region, bucket: $bucket, prefix: $prefix,
              pathStyle: $pathStyle, accessKeyId: $accessKeyId,
              secretAccessKey: $secretAccessKey
            ) { outcome }
          }|}
    in
    let _ =
      run ~base_path ~caller
        ~variables_json:(`Assoc [ "storage", `String "r2-audit" ])
        {|mutation Probe($storage: String!) {
            testSharedStorageS3(storage: $storage) { outcome }
          }|}
    in
    let rev = revision ~base_path in
    let _ =
      run ~base_path ~caller
        ~variables_json:(`Assoc [ "storage", `String "r2-audit"; "revision", `String rev ])
        {|mutation Rem($storage: String!, $revision: String!) {
            removeSharedStorage(storage: $storage, expectedRevision: $revision)
          }|}
    in
    (* Invalid S3 config must NOT echo unvalidated bucket/region/prefix into audit details *)
    let _ =
      run ~base_path ~caller
        ~variables_json:(`Assoc
          [ "name", `String "bad-s3"
          ; "provider", `String "AWS_S3"
          ; "endpoint", `String "http://insecure.example.com"
          ; "region", `String "BAD_REGION_RAW"
          ; "bucket", `String "UNVALIDATED_BUCKET_SECRET_ECHO"
          ; "prefix", `String "UNVALIDATED_PREFIX"
          ; "accessKeyId", `String raw_key_id
          ; "secretAccessKey", `String secret_key
          ])
        {|mutation BadS3($name: String!, $provider: SharedStorageS3Provider!,
            $endpoint: String!, $region: String!, $bucket: String!,
            $prefix: String, $accessKeyId: String!, $secretAccessKey: String!) {
            registerSharedStorageS3(
              name: $name, provider: $provider, endpoint: $endpoint,
              region: $region, bucket: $bucket, prefix: $prefix,
              accessKeyId: $accessKeyId, secretAccessKey: $secretAccessKey
            ) { outcome }
          }|}
    in
    ());
  (* 1b. One-touch preset registration with name=None must audit the actual registered name ("shared") *)
  let temp_home = Filename.concat base_path "audit-home" in
  Fs_compat.mkdir_p temp_home;
  let prev_home = Sys.getenv_opt "HOME" in
  let prev_xdg = Sys.getenv_opt "XDG_DATA_HOME" in
  Fun.protect ~finally:(fun () ->
    (match prev_home with Some h -> Unix.putenv "HOME" h | None -> Unix.unsetenv "HOME");
    match prev_xdg with Some d -> Unix.putenv "XDG_DATA_HOME" d | None -> Unix.unsetenv "XDG_DATA_HOME")
    (fun () ->
      Unix.putenv "HOME" temp_home;
      Unix.unsetenv "XDG_DATA_HOME";
      let preset_resp =
        run ~base_path ~caller
          ~variables_json:(`Assoc [ "presetId", `String "local" ])
          {|mutation RegPreset($presetId: String!) {
              registerSharedStoragePreset(presetId: $presetId)
            }|}
        |> Json.member "data" |> Json.member "registerSharedStoragePreset" |> Json.to_string
      in
      Alcotest.(check string) "local preset registers cleanly" "REGISTERED" preset_resp;
      Result.get_ok (Storage.remove ~base_path ~name:"shared"));
  (* 2. Local folder + Keeper grant + Keeper & Lane data-plane transfer audits *)
  let host_dir = Filename.concat base_path "AuditFolder" in
  Unix.mkdir host_dir 0o700;
  let reader = grant "audit-keeper" Read in
  persist ~base_path reader;
  Result.get_ok (Storage.set ~base_path ~name:"team-files" ~path:host_dir ~grants:[]);
  let keeper_rev = List.assoc "audit-keeper" (candidates ~base_path ()) in
  check_status "SAVED"
    (run ~base_path ~caller
       ~variables_json:(`Assoc
         [ "storage", `String "team-files"
         ; "revision", `String (revision ~base_path)
         ; "name", `String "audit-keeper"
         ; "action", `String "ALLOW_READ"
         ; "identity", `String keeper_rev
         ])
       {|mutation Grant($storage: String!, $revision: String!, $name: String!,
           $action: SharedStorageGrantAction!, $identity: String) {
           changeSharedStorageGrant(storage: $storage, expectedRevision: $revision,
             keeperName: $name, action: $action, keeperRevision: $identity)
         }|});
  Fs_compat.save_file (Filename.concat host_dir "report.txt") file_secret;
  let meta =
    let base =
      Result.get_ok (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "audit-keeper" ]))
    in
    { base with keeper_id = Some reader.uid }
  in
  let write_ok _ = Masc.Keeper_tool_execution.success_data (`Assoc [ "ok", `Bool true ]) in
  let write_deferred _ = Masc.Keeper_tool_execution.deferred_data (`Assoc [ "deferred", `Bool true ]) in
  let _ =
    Masc.Keeper_peer_artifact.handle ~config ~meta ~turn_sandbox_factory:None ~write:write_ok
      ~args:(`Assoc
        [ "action", `String "from_storage"
        ; "storage", `String "team-files"
        ; "path", `String "in/report.txt"
        ; "name", `String "report.txt"
        ])
  in
  (* Deferred sandbox write must NOT be audited as Success *)
  let _ =
    Masc.Keeper_peer_artifact.handle ~config ~meta ~turn_sandbox_factory:None ~write:write_deferred
      ~args:(`Assoc
        [ "action", `String "from_storage"
        ; "storage", `String "team-files"
        ; "path", `String "in/deferred.txt"
        ; "name", `String "report.txt"
        ])
  in
  (* Denied write attempt by read-only Keeper *)
  let _ =
    Masc.Keeper_peer_artifact.handle ~config ~meta ~turn_sandbox_factory:None ~write:write_ok
      ~args:(`Assoc
        [ "action", `String "to_storage"
        ; "storage", `String "team-files"
        ; "path", `String "out/note.txt"
        ; "name", `String "note.txt"
        ])
  in
  (* Lane Add-on transfer: grant read_write, write then read *)
  let lane = Storage.{ installation_id = "worker-1"; worker_revision = Agent_core_sha256.digest_string "worker" } in
  Result.get_ok
    (Storage.change_lane ~base_path ~name:"team-files" ~expected_revision:(revision_of_text (revision ~base_path))
       (Allow_lane { lane; permission = Read_write }));
  let add_req =
    Result.get_ok
      (Masc.Lane_addon_storage.request_of_json
         (`Assoc
           [ "kind", `String "storage_add"
           ; "request_id", `String "req-1"
           ; "storage", `String "team-files"
           ; "name", `String "lane.txt"
           ; "content_base64", `String (Base64.encode_string file_secret)
           ]))
  in
  let _ =
    Masc.Lane_addon_storage.perform ~base_path ~lane ~fits:(Fun.const true) add_req
  in
  let entries = Rows.read config in
  let events = audit_events () in
  let actions = List.map (fun (e : Rows.row) -> e.action) entries in
  List.iter (fun expected_action ->
    Alcotest.(check bool) ("audit contains " ^ expected_action) true
      (List.mem expected_action actions))
    [ "custom:shared_storage_register"
    ; "custom:shared_storage_probe"
    ; "custom:shared_storage_remove"
    ; "custom:shared_storage_grant"
    ; "custom:shared_storage_transfer"
    ];
  let serialized =
    List.map Yojson.Safe.to_string events |> String.concat "\n"
  in
  Alcotest.(check bool) "audit never leaks secret_access_key" false
    (contains_substring ~needle:secret_key serialized);
  Alcotest.(check bool) "audit never leaks raw access_key_id" false
    (contains_substring ~needle:raw_key_id serialized);
  Alcotest.(check bool) "audit never leaks transferred file contents" false
    (contains_substring ~needle:file_secret serialized);
  Alcotest.(check bool) "invalid S3 config never echoes unvalidated bucket into audit" false
    (contains_substring ~needle:"UNVALIDATED_BUCKET_SECRET_ECHO" serialized);
  Alcotest.(check bool) "audit records masked access_key_hint" true
    (contains_substring ~needle:"****0001" serialized);
  let register_event ~backend ~severity =
    List.find (fun event ->
      Json.member "kind" event = `String "custom:shared_storage_register"
      && Json.member "severity" event = `String severity
      && Json.member "backend" (Json.member "payload" event) = `String backend) events
  in
  let preset_event = register_event ~backend:"local" ~severity:"info" in
  Alcotest.(check string) "preset registration audits actual registered storage name"
    "shared" (Json.member "target" preset_event |> Json.to_string);
  let register_entry =
    List.find (fun (e : Rows.row) ->
      Rows.has_action Audit.(Shared_storage Register) e
      && Json.member "backend" e.details = `String "s3"
      && e.outcome = Audit.Success) entries
  in
  Alcotest.(check string) "register actor matches authenticated principal"
    expected_actor register_entry.agent_id;
  let reg_event = register_event ~backend:"s3" ~severity:"info" in
  Alcotest.(check string) "the register event targets the storage name"
    "r2-audit" (Json.member "target" reg_event |> Json.to_string);
  Alcotest.(check bool) "the register event has a descriptive summary" true
    (contains_substring ~needle:"shared storage register (s3): r2-audit [connected]"
       (Json.member "summary" reg_event |> Json.to_string));
  let keeper_read =
    List.find (fun (e : Rows.row) ->
      Rows.has_action Audit.(Shared_storage Transfer) e
      && String.equal e.agent_id "audit-keeper"
      && e.outcome = Audit.Success) entries
  in
  Alcotest.(check bool) "keeper transfer includes trace_id and byte count" true
    (Option.is_some keeper_read.trace_id
     && Json.member "bytes" keeper_read.details = `Int (String.length file_secret)
     && Json.member "direction" keeper_read.details = `String "from_storage");
  let keeper_deferred =
    List.exists (fun (e : Rows.row) ->
      Rows.has_action Audit.(Shared_storage Transfer) e
      && String.equal e.agent_id "audit-keeper"
      && Json.member "write_status" e.details = `String "deferred"
      && e.outcome = Audit.Failure "sandbox_write_deferred") entries
  in
  Alcotest.(check bool) "deferred sandbox write is audited as deferred failure, not Success" true
    keeper_deferred;
  let keeper_denied =
    List.exists (fun (e : Rows.row) ->
      Rows.has_action Audit.(Shared_storage Transfer) e
      && String.equal e.agent_id "audit-keeper"
      && e.outcome = Audit.Failure "not_allowed") entries
  in
  Alcotest.(check bool) "denied keeper write is audited as Failure not_allowed" true keeper_denied;
  let lane_write =
    List.exists (fun (e : Rows.row) ->
      Rows.has_action Audit.(Shared_storage Transfer) e
      && String.equal e.agent_id "lane:worker-1"
      && e.outcome = Audit.Success) entries
  in
  Alcotest.(check bool) "lane add-on write is audited under lane actor" true lane_write
;;

let test_shared_storage_browse ~base_path (_query : query) =
  Masc_test_deps.Audit_rows.with_events @@ fun audit_events ->
  let module S3_client = Masc.Keeper_s3_client in
  let host_dir = Filename.concat base_path "BrowseFolder" in
  let sub_dir = Filename.concat host_dir "reports" in
  Fs_compat.mkdir_p sub_dir;
  let note_body = "# Sprint Notes\nHello shared storage\n" in
  let bin_body = "PNG\000\255\001\002" in
  Fs_compat.save_file (Filename.concat host_dir "README.md") note_body;
  Fs_compat.save_file (Filename.concat sub_dir "summary.txt") "nested text\n";
  Fs_compat.save_file (Filename.concat sub_dir "sample.bin") bin_body;
  let alice = grant "browse-alice" Read in
  let bob = grant "browse-bob" Read in
  persist ~base_path alice;
  persist ~base_path bob;
  Result.get_ok (Storage.set ~base_path ~name:"shared-docs" ~path:host_dir ~grants:[ alice ]);
  let worker = { (Masc_test_deps.operator_caller ()) with role = Masc_domain.Worker } in
  let denied label response =
    Alcotest.(check bool) label true
      (Json.member "data" response = `Null && Json.to_list (Json.member "errors" response) <> [])
  in
  let list_entries ?caller ?reads_keeper ?(directory = []) keeper storage =
    let variables_json =
      `Assoc
        [ "keeper", `String keeper
        ; "storage", `String storage
        ; "directory", `List (List.map (fun s -> `String s) directory)
        ]
    in
    run ~base_path ?caller ?reads_keeper ~variables_json
      {|query Browse($keeper: String!, $storage: String!, $directory: [String!]) {
          sharedStorageEntries(keeperName: $keeper, storage: $storage, directory: $directory) {
            storage directory directories files { name bytes } unavailable
          }
        }|}
  in
  let read_file ?caller ?reads_keeper ?(directory = []) keeper storage name =
    let variables_json =
      `Assoc
        [ "keeper", `String keeper
        ; "storage", `String storage
        ; "directory", `List (List.map (fun s -> `String s) directory)
        ; "name", `String name
        ]
    in
    run ~base_path ?caller ?reads_keeper ~variables_json
      {|query Read($keeper: String!, $storage: String!, $directory: [String!], $name: String!) {
          sharedStorageFile(keeperName: $keeper, storage: $storage, directory: $directory, name: $name) {
            storage directory name bytes sha256 binary content
          }
        }|}
  in
  denied "worker cannot browse shared storage" (list_entries ~caller:worker "browse-alice" "shared-docs");
  denied "worker cannot read shared storage file" (read_file ~caller:worker "browse-alice" "shared-docs" "README.md");
  denied "unreadable keeper is refused" (list_entries ~reads_keeper:(Fun.const false) "browse-alice" "shared-docs");
  denied "ungranted keeper bob is refused" (list_entries "browse-bob" "shared-docs");
  denied "path traversal directory is refused" (list_entries ~directory:[ ".." ] "browse-alice" "shared-docs");
  denied "path traversal file name is refused" (read_file "browse-alice" "shared-docs" "../secret.txt");

  let root =
    list_entries "browse-alice" "shared-docs"
    |> Json.member "data" |> Json.member "sharedStorageEntries"
  in
  Alcotest.(check (list string)) "root directories sorted" [ "reports" ]
    (Json.member "directories" root |> Json.to_list |> List.map Json.to_string);
  Alcotest.(check (list (pair string int))) "root files with byte counts"
    [ "README.md", String.length note_body ]
    (Json.member "files" root |> Json.to_list
     |> List.map (fun f -> Json.member "name" f |> Json.to_string, Json.member "bytes" f |> Json.to_int));

  let nested =
    list_entries ~directory:[ "reports" ] "browse-alice" "shared-docs"
    |> Json.member "data" |> Json.member "sharedStorageEntries"
  in
  Alcotest.(check (list string)) "nested files sorted" [ "sample.bin"; "summary.txt" ]
    (Json.member "files" nested |> Json.to_list
     |> List.map (fun f -> Json.member "name" f |> Json.to_string));

  let text_file =
    read_file "browse-alice" "shared-docs" "README.md"
    |> Json.member "data" |> Json.member "sharedStorageFile"
  in
  Alcotest.(check bool) "UTF-8 text file returns content with binary=false" true
    (Json.member "binary" text_file = `Bool false
     && Json.member "content" text_file = `String note_body
     && Json.member "bytes" text_file = `Int (String.length note_body));

  let bin_file =
    read_file ~directory:[ "reports" ] "browse-alice" "shared-docs" "sample.bin"
    |> Json.member "data" |> Json.member "sharedStorageFile"
  in
  Alcotest.(check bool) "binary file returns binary=true and content=null" true
    (Json.member "binary" bin_file = `Bool true
     && Json.member "content" bin_file = `Null
     && Json.member "bytes" bin_file = `Int (String.length bin_body));

  (* Verify operator preview is audited without leaking file body *)
  let preview_entries =
    audit_events ()
    |> List.filter (fun event ->
      Json.member "kind" event = `String "custom:shared_storage_transfer"
      && Json.member "direction" (Json.member "payload" event) = `String "operator_preview")
  in
  Alcotest.(check bool) "operator preview reads are audited" true (List.length preview_entries >= 2);
  let serialized =
    List.map Yojson.Safe.to_string preview_entries |> String.concat "\n"
  in
  Alcotest.(check bool) "operator preview audit never leaks file content" false
    (contains_substring ~needle:"Hello shared storage" serialized);

  (* S3 / R2 bucket browsing works through the exact same GraphQL queries *)
  let fixed_now = Option.get (Ptime.of_date_time ((2026, 12, 14), ((7, 0, 0), 0))) in
  let transport : S3_client.transport =
    { resolve = (fun _ -> Ok [ Eio.Net.Ipaddr.of_raw "\001\001\001\001" ])
    ; now = (fun () -> Some fixed_now)
    ; send =
        (fun ~resolved_addresses:_ ~max_body_bytes:_ req ->
          if String.contains req.S3_sigv4.url '?' then
            Ok
              { status = 200; headers = []
              ; body =
                  "<ListBucketResult><IsTruncated>false</IsTruncated>\
                   <CommonPrefixes><Prefix>team/assets/</Prefix></CommonPrefixes>\
                   <Contents><Key>team/hello.md</Key><Size>11</Size></Contents>\
                   </ListBucketResult>"
              }
          else
            Ok { status = 200; headers = []; body = "s3 hi there" })
    }
  in
  S3_client.with_transport transport (fun () ->
    Result.get_ok
      (Storage.set_s3 ~base_path ~name:"r2-browse" ~provider:S3_sigv4.Cloudflare_r2
         ~endpoint:"https://acct555.r2.cloudflarestorage.com" ~region:"auto"
         ~bucket:"browse-bucket" ~prefix:"team" ~addressing:S3_sigv4.Path_style
         ~access_key_id:"TESTKEYBROWSE000001" ~secret_access_key:"test-browse-secret-0001" ());
    let rev =
      rows (run ~base_path "{ sharedStorage { name revision } }")
      |> List.find (fun r -> Json.member "name" r = `String "r2-browse")
      |> Json.member "revision" |> Json.to_string
    in
    let alice_rev = List.assoc "browse-alice" (candidates ~base_path ()) in
    Result.get_ok
      (Storage.change_grant ~base_path ~name:"r2-browse" ~expected_revision:(revision_of_text rev)
         ~reads_keeper:(Fun.const true)
         (Grant { keeper = alice.keeper; access = Read; keeper_revision = revision_of_text alice_rev }));
    let s3_root =
      list_entries "browse-alice" "r2-browse"
      |> Json.member "data" |> Json.member "sharedStorageEntries"
    in
    Alcotest.(check (list string)) "S3 bucket lists common prefixes as directories" [ "assets" ]
      (Json.member "directories" s3_root |> Json.to_list |> List.map Json.to_string);
    Alcotest.(check (list (pair string int))) "S3 bucket lists objects as files" [ "hello.md", 11 ]
      (Json.member "files" s3_root |> Json.to_list
       |> List.map (fun f -> Json.member "name" f |> Json.to_string, Json.member "bytes" f |> Json.to_int));
    let s3_file =
      read_file "browse-alice" "r2-browse" "hello.md"
      |> Json.member "data" |> Json.member "sharedStorageFile"
    in
    Alcotest.(check bool) "S3 file preview reads object body" true
      (Json.member "binary" s3_file = `Bool false
       && Json.member "content" s3_file = `String "s3 hi there"));

  (* Revoking the grant immediately blocks subsequent browsing *)
  Result.get_ok (Storage.set ~base_path ~name:"shared-docs" ~path:host_dir ~grants:[]);
  denied "revoked grant immediately denies sharedStorageEntries"
    (list_entries "browse-alice" "shared-docs")
;;

let () =
  Alcotest.run "Shared storage"
    [ "query",
      [ Alcotest.test_case "admin inventory and identity checks" `Quick (with_workspace test_query)
      ; Alcotest.test_case "measure a verified folder's disk" `Quick (with_workspace test_volume)
      ; Alcotest.test_case "failed inventory" `Quick (with_workspace test_failure)
      ; Alcotest.test_case "a refused name takes the folder from no other Keeper" `Quick
          (with_workspace test_a_refused_name_takes_the_folder_from_no_other_keeper)
      ; Alcotest.test_case "assign, transfer, downgrade, revoke and refuse stale edits" `Quick
          (with_workspace test_assign)
      ; Alcotest.test_case "verify caller, tool readiness, identity and folder at save time" `Quick
          (with_workspace test_edit_authority)
      ; Alcotest.test_case "grant only running installations and revoke after uninstall" `Quick
          (with_workspace test_addon_grants)
      ; Alcotest.test_case "discover presets, register one-touch folders and remove with CAS" `Quick
          (with_workspace test_presets_and_lifecycle)
      ; Alcotest.test_case "connect, inspect, probe and remove S3/R2 bucket through GraphQL" `Quick
          (with_workspace test_s3_graphql_lifecycle)
      ; Alcotest.test_case "audit control-plane mutations and keeper/lane transfers without leaking secrets" `Quick
          (with_workspace test_audit_logging)
      ; Alcotest.test_case "browse granted local and S3 shared storage trees and preview files" `Quick
          (with_workspace test_shared_storage_browse)
      ]
    ]
;;
