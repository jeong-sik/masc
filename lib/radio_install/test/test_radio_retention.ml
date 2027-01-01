module Retention = Radio_install.Retention
module Json = Yojson.Safe.Util

let ( / ) = Filename.concat
let mkdir path = Unix.mkdir path 0o700
let put path body =
  Out_channel.with_open_bin path (fun out -> output_string out body);
  Unix.chmod path 0o600

let check_kind path expected =
  let kind = match Unix.lstat path with
    | info -> Some info.st_kind
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None in
  Alcotest.(check bool) path true (kind = expected)

let present path = check_kind path (Some Unix.S_DIR)
let linked path = check_kind path (Some Unix.S_LNK)
let absent path = check_kind path None

type files = {
  workspace : string;
  packages : string;
  releases : string;
  public : string;
  archive : string;
  declaration : string;
}

let workspace test () =
  let workspace = Unix.realpath (Filename.temp_dir "radio-retention-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree workspace) (fun () ->
    let packages = workspace / "packages" and config = workspace / "config" in
    let releases = packages / ".radio.published" and declarations = config / "lane-addons" in
    List.iter mkdir [packages; releases; config; declarations];
    let public = packages / "radio" and archive = packages / ".radio.previous" in
    Unix.symlink (Filename.basename releases) public;
    test { workspace; packages; releases; public; archive; declaration = declarations / "radio.toml" })

let pin files manifest =
  put files.declaration ("manifest_path = " ^ Yojson.Safe.to_string (`String manifest) ^ "\n")

let stamp dir seed =
  let time = 1_700_000_000. +. float_of_int seed in
  Unix.utimes dir time time

let owner files = Radio_install.Publish.retention_record ~declaration:files.declaration
let manifest seed = "lane.toml", Printf.sprintf "# release %d\n" seed

(* Compute the names independently from the publisher. A fixture with
   a made-up directory name cannot demonstrate safe deletion. *)
let package_name documents =
  let hash bytes = Digestif.SHA256.(to_hex (digest_string bytes)) in
  let entry (name, bytes) = name ^ "\000" ^ hash bytes ^ "\n" in
  hash (String.concat "" (List.map entry (List.sort Stdlib.compare documents)))

let digest files seed = package_name [manifest seed; owner files]

let package root name documents time =
  let path = root / name in
  mkdir path;
  List.iter (fun (file, data) -> put (path / file) data) documents;
  stamp path time;
  path

let release files seed =
  let docs = [manifest seed; owner files] in
  ignore (package files.releases (digest files seed) docs seed)

let prune ?data_dir ?(keep = 1) ~active files =
  Retention.prune_after_promotion ~workspace:files.workspace ~installation:"radio"
    ~releases:files.releases ~declaration:files.declaration ~active_digest:(digest files active)
    ~data_dir ~keep_releases:keep

let errors result = Json.member "errors" result |> Json.to_list |> List.map Json.to_string
let succeeded result = Alcotest.(check (list string)) "no errors" [] (errors result)
let previous result expected =
  Alcotest.(check bool) "archive removed" expected (Json.member "previous_archive_removed" result |> Json.to_bool)

let removed files result root seeds =
  let digest = digest files in
  let names = match Json.member "pruned_releases" result |> Json.member root with
    | `Null -> []
    | values -> Json.to_list values |> List.map Json.to_string in
  Alcotest.(check (list string)) "reported in newest-first order" (List.map digest seeds) names;
  List.iter (fun seed -> absent (root / digest seed)) seeds

let skipped result =
  Alcotest.(check bool) "reason reported" true (errors result <> []);
  Alcotest.(check int) "nothing removed" 0 (List.length (Json.to_assoc (Json.member "pruned_releases" result)));
  previous result false

let test_paths files =
  let digest = digest files in
  let name = digest 42 in
  let check target expected =
    Alcotest.(check (option string)) target expected
      (Retention.release_name_for_path ~target ~releases:files.releases) in
  check (files.releases / name) (Some name);
  check (files.public / name / "missing.toml") (Some name);
  check (files.releases / "temporary" / ".." / name / "lane.toml") (Some name);
  check (files.releases / name / ".." / "notes") None;
  check (files.packages / ".radio.published-sibling" / name) None;
  check (files.releases / String.make 64 'A') None;
  check (files.releases / (name ^ "-new")) None;
  check (files.releases / "subdirectory" / name) None

let test_protected files =
  let digest = digest files in
  let releases = files.releases in
  List.iter (release files) [1; 2; 3; 4; 5; 6; 7];
  let marker = releases / digest 50 and notes = releases / "notes" in
  put marker "kept";
  mkdir notes;
  mkdir (releases / String.make 64 'A');
  Unix.symlink (digest 1) (releases / "pinned");
  Unix.symlink (".radio.published" / digest 2 / "lane.toml") (files.packages / "radio-alt");
  Unix.symlink (digest 7) (releases / digest 99);
  pin files ("../../packages/radio" / digest 3 / "lane.toml");
  let result = prune ~active:4 ~keep:2 files in
  succeeded result;
  removed files result releases [5];
  List.iter (fun seed -> present (releases / digest seed)) [1; 2; 3; 4; 6; 7];
  present notes;
  present (releases / String.make 64 'A');
  linked (releases / digest 99);
  check_kind marker (Some Unix.S_REG)

let test_order files =
  let digest = digest files in
  List.iter (release files) [1; 2; 3; 4];
  pin files (files.releases / digest 1 / "lane.toml");
  stamp (files.releases / digest 3) 4;
  let result = prune ~active:1 files in
  succeeded result;
  let newest, older = if String.compare (digest 3) (digest 4) > 0 then 3, 4 else 4, 3 in
  removed files result files.releases [older; 2];
  present (files.releases / digest newest);
  present (files.releases / digest 1)

let test_unsafe files =
  let digest = digest files in
  let releases = files.releases in
  List.iter (release files) [1; 2; 3];
  pin files (releases / digest 3 / "lane.toml");
  mkdir files.archive;
  let untouched () =
    let result = prune ~active:3 files in
    succeeded result;
    previous result false;
    removed files result releases [];
    present files.archive;
    List.iter (fun seed -> present (releases / digest seed)) [1; 2; 3] in
  let real = files.workspace / "other-directory" in
  Unix.rename releases real;
  Unix.symlink real releases;
  untouched ();
  linked releases;
  Unix.unlink releases;
  Unix.rename real releases;
  Unix.chmod files.packages 0o777;
  untouched ();
  Unix.chmod files.packages 0o700;
  Unix.chmod (releases / digest 1) 0o777;
  let result = prune ~active:3 files in
  succeeded result;
  removed files result releases [2];
  present (releases / digest 1)

let test_rejected files =
  let digest = digest files in
  List.iter (release files) [1; 2];
  mkdir files.archive;
  let untouched ?keep () =
    skipped (prune ?keep ~active:2 files);
    present files.archive;
    present (files.releases / digest 1) in
  pin files (files.releases / digest 2 / "lane.toml");
  List.iter (fun keep -> untouched ~keep ()) [0; -1];
  put files.declaration "not = [valid\n";
  untouched ();
  put files.declaration "manifest_path = 12\n";
  untouched ();
  pin files (files.releases / digest 2 / "lane.toml");
  let other = files.workspace / "original.toml" in
  Unix.rename files.declaration other;
  Unix.symlink other files.declaration;
  untouched ()

let test_archive files =
  let digest = digest files in
  let manifest = files.releases / digest 10 / "lane.toml" in
  release files 10;
  pin files manifest;
  let check expected =
    let result = prune ~active:10 files in
    succeeded result;
    previous result expected in
  let point_to path =
    Unix.unlink files.public;
    Unix.symlink (Filename.basename path) files.public in
  mkdir files.archive;
  put (files.archive / "old.txt") "old";
  point_to files.archive;
  check false;
  present files.archive;
  point_to files.releases;
  let other = files.packages / "other-ref" in
  Unix.symlink ".radio.previous/old.txt" other;
  check false;
  present files.archive;
  Unix.unlink other;
  pin files (files.archive / digest 10 / "missing.toml");
  check false;
  present files.archive;
  pin files manifest;
  Unix.chmod files.archive 0o777;
  check false;
  present files.archive;
  Unix.chmod files.archive 0o700;
  check true;
  absent files.archive;
  Unix.symlink (Filename.basename files.archive) files.archive;
  check false;
  linked files.archive

let test_receivers files =
  let digest = digest files in
  let data_dir = files.workspace / "station-data" in
  mkdir data_dir;
  let receiver root seeds live =
    let parent = root / "public-receiver" in
    let releases = parent / "releases" in
    List.iter mkdir [parent; releases];
    List.iter (fun seed -> ignore (package releases (digest seed) [manifest seed] seed)) seeds;
    Unix.symlink ("public-receiver/releases" / digest live) (root / "live-receiver");
    releases in
  let data = receiver data_dir [101; 102; 103; 104; 105] 101 in
  let fallback = receiver files.workspace [201; 202; 203; 204; 205] 202 in
  List.iter (release files) [1; 2; 3; 4; 5];
  pin files (files.releases / digest 5 / "lane.toml");
  (* Removing a stale receiver containing a link never removes its target. *)
  let outside = files.workspace / "outside" in
  mkdir outside;
  Unix.symlink outside (data / digest 103 / "external");
  stamp (data / digest 103) 103;
  mkdir files.archive;
  let result = prune ~active:5 ~keep:2 ~data_dir files in
  succeeded result;
  previous result true;
  absent files.archive;
  removed files result files.releases [3; 2; 1];
  removed files result data [103; 102];
  present outside;
  removed files result fallback [203; 201];
  List.iter (fun seed -> present (data / digest seed)) [101; 104; 105];
  List.iter (fun seed -> present (fallback / digest seed)) [202; 204; 205];
  let next = prune ~active:5 ~keep:2 ~data_dir:files.workspace files in
  succeeded next;
  previous next false;
  removed files next files.releases [];
  removed files next fallback []

let test_authority files =
  let releases = files.releases and digest = digest files in
  List.iter (release files) [1; 2; 3];
  pin files (releases / digest 3 / "lane.toml");
  let other = Radio_install.Publish.retention_record ~declaration:(files.workspace / "other/radio.toml") in
  let unclaimed time docs = package releases (package_name docs) docs time in
  let old = unclaimed 0 [manifest 10] in
  let foreign = unclaimed 0 [manifest 11; other] in
  let recent = unclaimed 10 [manifest 12] in
  let result = prune ~active:3 ~keep:2 files in
  succeeded result;
  removed files result releases [1];
  List.iter present [old; foreign; recent; releases / digest 2; releases / digest 3];
  (* Even a valid record added after publication changes the package digest. *)
  let name, text = owner files in
  put (old / name) text;
  stamp old 0;
  let corrupt = prune ~active:3 files in
  Alcotest.(check int) "copied owner record reported" 1 (List.length (errors corrupt));
  removed files corrupt releases [2];
  List.iter present [old; foreign; recent; releases / digest 3]

let test_owner files =
  let stat = Unix.lstat files.releases in
  let eligible = Retention.managed_directory in
  Alcotest.(check bool) "installation owner" true (eligible ~owner_uid:stat.st_uid stat);
  Alcotest.(check bool) "foreign owner" false (eligible ~owner_uid:(stat.st_uid + 1) stat)

let () =
  let case description test = Alcotest.test_case description `Quick (workspace test) in
  Alcotest.run "radio retention" [
    "published packages", [
      case "package components and public aliases" test_paths;
      case "declared, active, linked and recent versions survive" test_protected;
      case "mtime before name, including ties" test_order;
      case "linked roots and writable directories are excluded" test_unsafe;
      case "retention requires this declaration and the complete package digest" test_authority;
      case "one owner protects reuse and cleanup" test_owner;
      case "bad declaration or retention count blocks all cleanup" test_rejected;
      case "only an unreferenced adopted archive is retired" test_archive;
      case "station and workspace receivers keep their live targets" test_receivers;
    ];
  ]
