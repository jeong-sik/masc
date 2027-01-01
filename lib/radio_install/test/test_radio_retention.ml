module Retention = Radio_install.Retention
module Json = Yojson.Safe.Util

let ( / ) = Filename.concat
let digest seed = Printf.sprintf "%064x" seed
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

let release root seed =
  let dir = root / digest seed in
  mkdir dir;
  put (dir / "lane.toml") (Printf.sprintf "# release %d\n" seed);
  stamp dir seed

let prune ?data_dir ?(keep = 1) ~active files =
  Retention.prune_after_promotion ~workspace:files.workspace ~installation:"radio"
    ~releases:files.releases ~declaration:files.declaration ~active_digest:(digest active)
    ~data_dir ~keep_releases:keep

let errors result = Json.member "errors" result |> Json.to_list |> List.map Json.to_string
let succeeded result = Alcotest.(check (list string)) "no errors" [] (errors result)
let previous result expected =
  Alcotest.(check bool) "archive removed" expected (Json.member "previous_archive_removed" result |> Json.to_bool)

let removed result root seeds =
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
  let releases = files.releases in
  List.iter (release releases) [1; 2; 3; 4; 5; 6; 7];
  let marker = releases / digest 50 and notes = releases / "notes" in
  put marker "kept";
  mkdir notes;
  mkdir (releases / String.make 64 'A');
  Unix.symlink (digest 1) (releases / "pinned");
  Unix.symlink (".radio.published" / digest 2 / "lane.toml") (files.packages / "radio-alt");
  Unix.symlink (digest 7) (releases / digest 99);
  pin files ("../../packages/radio" / digest 3 / "lane.toml");
  (* Removing the stale release may unlink this entry, never the directory
     it points at. Restore its mtime after adding the link. *)
  Unix.symlink notes (releases / digest 5 / "external");
  stamp (releases / digest 5) 5;
  let result = prune ~active:4 ~keep:2 files in
  succeeded result;
  removed result releases [5];
  List.iter (fun seed -> present (releases / digest seed)) [1; 2; 3; 4; 6; 7];
  present notes;
  present (releases / String.make 64 'A');
  linked (releases / digest 99);
  check_kind marker (Some Unix.S_REG)

let test_order files =
  List.iter (release files.releases) [1; 2; 3; 4];
  pin files (files.releases / digest 1 / "lane.toml");
  stamp (files.releases / digest 3) 4;
  let result = prune ~active:1 files in
  succeeded result;
  removed result files.releases [3; 2];
  present (files.releases / digest 4);
  present (files.releases / digest 1)

let test_unsafe files =
  let releases = files.releases in
  List.iter (release releases) [1; 2; 3];
  pin files (releases / digest 3 / "lane.toml");
  mkdir files.archive;
  let untouched () =
    let result = prune ~active:3 files in
    succeeded result;
    previous result false;
    removed result releases [];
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
  removed result releases [2];
  present (releases / digest 1)

let test_rejected files =
  List.iter (release files.releases) [1; 2];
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
  let manifest = files.releases / digest 10 / "lane.toml" in
  release files.releases 10;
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
  let data_dir = files.workspace / "station-data" in
  mkdir data_dir;
  let receiver root seeds live =
    let parent = root / "public-receiver" in
    let releases = parent / "releases" in
    List.iter mkdir [parent; releases];
    List.iter (release releases) seeds;
    Unix.symlink ("public-receiver/releases" / digest live) (root / "live-receiver");
    releases in
  let data = receiver data_dir [101; 102; 103; 104; 105] 101 in
  let fallback = receiver files.workspace [201; 202; 203; 204; 205] 202 in
  List.iter (release files.releases) [1; 2; 3; 4; 5];
  pin files (files.releases / digest 5 / "lane.toml");
  mkdir files.archive;
  let result = prune ~active:5 ~keep:2 ~data_dir files in
  succeeded result;
  previous result true;
  absent files.archive;
  removed result files.releases [3; 2; 1];
  removed result data [103; 102];
  removed result fallback [203; 201];
  List.iter (fun seed -> present (data / digest seed)) [101; 104; 105];
  List.iter (fun seed -> present (fallback / digest seed)) [202; 204; 205];
  let next = prune ~active:5 ~keep:2 ~data_dir:files.workspace files in
  succeeded next;
  previous next false;
  removed next files.releases [];
  removed next fallback []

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
      case "one owner protects reuse and cleanup" test_owner;
      case "bad declaration or retention count blocks all cleanup" test_rejected;
      case "only an unreferenced adopted archive is retired" test_archive;
      case "station and workspace receivers keep their live targets" test_receivers;
    ];
  ]
