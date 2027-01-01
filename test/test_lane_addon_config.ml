open Alcotest
open Masc
module Config = Lane_addon_config

let unwrap = function Ok value -> value | Error message -> fail message
let write path bytes = Out_channel.with_open_bin path (fun channel -> output_string channel bytes)
let with_directory f =
  let root = Filename.temp_dir "lane-declaration-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let packages = Filename.concat root "packages" in
    let declarations = Filename.concat root "declarations" in
    Unix.mkdir packages 0o700;
    Unix.mkdir declarations 0o700;
    f root packages declarations)
(* [with_directory] keeps the package folders beside the declarations, so a
   declaration that names a carried package finds it there too. *)
let packages_beside directory = Filename.concat (Filename.dirname directory) "packages"
let load_declaration ~path = Config.load_file ~packages:(packages_beside (Filename.dirname path))
  ~workspace:(Filename.dirname (Filename.dirname path)) ~path
let load_declarations ~directory = Config.load ~packages:(packages_beside directory) ~workspace:(Filename.dirname directory) ~directory
let repo_file relative = match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> Filename.concat root relative
  | None -> Filename.concat (Filename.dirname Sys.executable_name) (Filename.concat ".." relative)
(* A shipped declaration names its package under the repository's addons/,
   as an installed copy names it under its base path, so the repository is
   the workspace its manifest must stay inside. *)
let load_in_repository ~path = Config.load_file ~packages:(packages_beside (Filename.dirname path))
  ~workspace:(repo_file ".") ~path
let rejected_in_repository label path =
  check bool label true (Result.is_error (load_in_repository ~path))
let package ?(title = "Example observer") () =
  Printf.sprintf {|id = "example"
revision = "1"
title = %S
image = "example-observer:1"
command = ["python3", "server.py"]
contributions = ["observe"]
[resources]
cpus = 0.5
memory_bytes = 134217728
pids = 16
max_reply_bytes = 4194304
|} title
let install_package packages =
  let path = Filename.concat packages "lane.toml" in
  write path (package ());
  path
let declaration ?(id = "frames") ?(run_id = "game") ?(extra = "") binding =
  Printf.sprintf {|id = "%s"
run_id = %S
manifest_path = "../packages/lane.toml"
%s
%s
|} id run_id extra binding
let msx_binding = {|[binding]
sources = [{source_id = "machine", kind = "msx_capture"}]
|}
let only_declaration (snapshot : Config.snapshot) = match snapshot.declarations with
  | [declaration] -> declaration
  | values -> failf "expected one declaration, found %d" (List.length values)
let check_error label path = check bool label true (Result.is_error (load_declaration ~path))
let contains text needle =
  let width = String.length needle in
  let rec at index =
    index + width <= String.length text
    && (String.sub text index width = needle || at (index + 1)) in
  at 0
(* For a refusal a guide quotes to operators. The row fails when the wording
   changes, so the guide is changed with it. *)
let check_refusal ?(load = load_declaration) label path quoted = match load ~path with
  | Ok _ -> failf "%s: the declaration loaded" label
  | Error message ->
      check bool (Printf.sprintf "%s: refused with %S, and the guide quotes %S" label message quoted) true
        (contains message quoted)

let relative_package_and_source () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "frames.toml" in
  write path (declaration {|[binding]
sources = [{source_id = "metrics", kind = "snapshot_file", path = "../measurements.json"}]
[binding.settings]
enabled = true
labels = ["first", "second"]
weight = 1.5
count = 3
|});
  let found = unwrap (load_declaration ~path) in
  check string "package resolves from the declaration directory" (Unix.realpath manifest) found.manifest_path;
  check string "resolved package uses its own directory" (Unix.realpath packages) found.package.directory;
  let open Yojson.Safe.Util in
  let source = found.binding |> member "sources" |> to_list |> List.hd in
  check string "missing snapshot can remain an explicit future source"
    (Filename.concat directory "../measurements.json") (source |> member "path" |> to_string);
  let settings = found.binding |> member "settings" in
  check bool "boolean remains boolean" true (settings |> member "enabled" |> to_bool);
  check int "integer remains integer" 3 (settings |> member "count" |> to_int);
  check (list string) "array order is preserved" ["first"; "second"]
    (settings |> member "labels" |> to_list |> List.map to_string);
  check (float 0.) "float remains float" 1.5 (settings |> member "weight" |> to_float))

let comments_rename_and_key_order () = with_directory (fun _root packages directory ->
  ignore (install_package packages);
  let path = Filename.concat directory "frames.toml" in
  write path (declaration msx_binding);
  let initial = unwrap (load_declaration ~path) in
  write path {|# comments and table key order do not restart an installation
manifest_path = "../packages/lane.toml"
run_id = "game"
id = "frames"
[binding]
sources = [{kind = "msx_capture", source_id = "machine"}]
|};
  let reordered = unwrap (load_declaration ~path) in
  check string "semantic revision ignores comments and field order" initial.revision reordered.revision;
  check bool "source revision tracks exact edited bytes" false
    (Agent_core_sha256.equal initial.source_revision reordered.source_revision);
  let renamed = Filename.concat directory "renamed.toml" in
  Sys.rename path renamed;
  let snapshot = load_declarations ~directory in
  let found = only_declaration snapshot in
  check string "renaming retains stable identity" initial.id found.id;
  check string "renaming does not change semantic revision" initial.revision found.revision;
  check bool "renaming preserves the exact bytes revision" true
    (Agent_core_sha256.equal reordered.source_revision found.source_revision);
  check (list string) "discovery tracks the renamed source" [renamed] snapshot.paths;
  check string "applied source path can be updated" renamed found.source_path)

let meaningful_changes () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "frames.toml" in
  let binding order = Printf.sprintf {|[binding]
sources = [{source_id = "machine", kind = "msx_capture"}]
labels = [%s]
|} order in
  write path (declaration (binding {|"first", "second"|}));
  let initial = unwrap (load_declaration ~path) in
  write path (declaration (binding {|"second", "first"|}));
  let reordered = unwrap (load_declaration ~path) in
  check bool "ordered package settings affect revision" true (initial.revision <> reordered.revision);
  write manifest (package ~title:"Changed output description" ());
  let updated_package = unwrap (load_declaration ~path) in
  check bool "resolved manifest changes affect revision" true (reordered.revision <> updated_package.revision);
  write path (declaration ~run_id:"another-game" (binding {|"second", "first"|}));
  let updated_run = unwrap (load_declaration ~path) in
  check bool "world binding changes affect revision" true (updated_package.revision <> updated_run.revision))

let reject_invalid_values () = with_directory (fun _root packages directory ->
  ignore (install_package packages);
  let path = Filename.concat directory "frames.toml" in
  List.iter (fun (label, bytes) -> write path bytes; check_error label path)
    ["unknown top-level field", declaration ~extra:"unknown_field = true" msx_binding;
     "duplicate declaration identity key", "id = \"duplicate\"\n" ^ declaration msx_binding;
     "duplicate declaration binding key", declaration (msx_binding ^ "sources=[]\n");
     "missing binding", declaration "";
     "empty snapshot path is not expanded into a valid directory",
       declaration {|[binding]
sources = [{source_id = "metrics", kind = "snapshot_file", path = ""}]
|};
     "unknown source kind", declaration {|[binding]
sources = [{source_id = "machine", kind = "invented_source"}]
|};
     "source IDs must be unique", declaration {|[binding]
sources = [{source_id = "machine", kind = "msx_capture"}, {source_id = "machine", kind = "msx_capture"}]
|}];
  List.iter (fun value ->
    write path (declaration (msx_binding ^ "setting = " ^ value ^ "\n"));
    check_error ("unsupported typed TOML setting: " ^ value) path)
    ["nan"; "inf"; "-inf"; "2026-09-12"; "12:30:00"; "2026-09-12T12:30:00";
     "2026-09-12T12:30:00Z"];
  write path (declaration (msx_binding ^ "setting = \"2026-09-12\"\n"));
  check bool "an explicit date string remains package data" true (Result.is_ok (load_declaration ~path));
  (* #41135 introduced the enabled deployment flag: a valid boolean must be
     accepted, not rejected by the unknown-field guard. *)
  write path (declaration ~extra:"enabled = false" msx_binding);
  let disabled = unwrap (load_declaration ~path) in
  check bool "enabled flag is accepted" false disabled.enabled)

let invalid_files_remain_visible () = with_directory (fun _root packages directory ->
  ignore (install_package packages);
  let valid = Filename.concat directory "a.toml" in
  let malformed = Filename.concat directory "b.toml" in
  let invalid = Filename.concat directory "c.toml" in
  write valid (declaration msx_binding);
  write malformed "id = [ unfinished";
  write invalid (declaration ~id:"invalid" ~extra:"unexpected = true" msx_binding);
  write (Filename.concat directory "editor.tmp") "unfinished";
  let snapshot = load_declarations ~directory in
  check bool "schema errors do not conceal directory membership" true snapshot.complete;
  check (list string) "all declared source paths remain visible" [valid; malformed; invalid] snapshot.paths;
  check int "valid independent installation remains available" 1 (List.length snapshot.declarations);
  check int "both rejected files are reported" 2 (List.length snapshot.issues);
  let identified = List.find (fun (issue : Config.issue) -> issue.source_path = invalid) snapshot.issues in
  check (option string) "parsed-invalid file retains its typed identity" (Some "invalid") identified.id)

let duplicates_have_no_winner () = with_directory (fun _root packages directory ->
  ignore (install_package packages);
  let first = Filename.concat directory "a.toml" in
  let second = Filename.concat directory "b.toml" in
  let independent = Filename.concat directory "c.toml" in
  write first (declaration msx_binding);
  write second (declaration msx_binding);
  write independent (declaration ~id:"independent" msx_binding);
  let snapshot = load_declarations ~directory in
  check string "only independent configuration survives" "independent" (only_declaration snapshot).id;
  check (list string) "every duplicate source is reported" [first; second]
    (List.map (fun (issue : Config.issue) -> issue.source_path) snapshot.issues);
  check bool "duplicate reports retain identity" true
    (List.for_all (fun (issue : Config.issue) -> issue.id = Some "frames") snapshot.issues);
  write second (declaration ~extra:"unexpected = true" msx_binding);
  let invalid_duplicate = load_declarations ~directory in
  check string "invalid duplicate cannot silently elect another winner" "independent"
    (only_declaration invalid_duplicate).id)

let replaced_configuration_directory () = with_directory (fun root packages declarations ->
  let manifest = install_package packages in
  let place name first second =
    let dir = Filename.concat declarations name in
    Unix.mkdir dir 0o700;
    List.iter (fun (file, id) ->
      write (Filename.concat dir file)
        (Printf.sprintf "id=%S\nrun_id=\"game\"\nmanifest_path=%S\n%s" id manifest msx_binding))
      ["a.toml", first; "b.toml", second];
    dir in
  let directory = place "current" "first" "held" in
  let other = place "other" "held" "last" in
  let read () =
    let snapshot = Config.load ~packages ~workspace:root ~directory in
    let ids = List.map (fun (d : Config.declaration) -> d.id) snapshot.declarations in
    if snapshot.complete then (
      match ids with
      | ["first"; "held"] | ["held"; "last"] -> ()
      | _ -> fail "complete inventory lost a continuing installation");
    snapshot.complete, ids in
  let swap () = Fs_compat.exchange_paths directory other in
  let shape = pair bool (list string) in
  check shape "original inventory" (true, ["first"; "held"]) (read ());
  swap ();
  check shape "next inventory" (true, ["held"; "last"]) (read ());
  let running = Atomic.make true in
  let worker = Domain.spawn (fun () -> while Atomic.get running do swap () done) in
  Fun.protect ~finally:(fun () -> Atomic.set running false; Domain.join worker)
    (fun () -> for _ = 1 to 100 do ignore (read ()) done);
  check bool "stable after exchanges" true (fst (read ())))

let broken_directory_link_is_not_empty () = with_directory (fun _root _packages directory ->
  Unix.rmdir directory;
  Unix.symlink "removed" directory;
  let s = load_declarations ~directory in
  check bool "a broken link cannot authorize retirement" false s.complete;
  check int "report the broken folder" 1 (List.length s.issues);
  let _, errors = Config.declared_carried ~directory in
  check int "installation observes the same problem" 1 (List.length errors))

let missing_below_a_link () = with_directory (fun root _packages declared ->
  let parent = Filename.concat root "config" in
  Unix.symlink declared parent;
  let directory = Filename.concat (Filename.concat parent "operator") "lane-addons" in
  let read () = (load_declarations ~directory).complete in
  check bool "healthy link, never configured" true (read ());
  Unix.rename declared (declared ^ ".old");
  check bool "lost the configuration root" false (read ());
  let _, errors = Config.declared_carried ~directory in
  check int "setup reports the unavailable root" 1 (List.length errors);
  Unix.unlink parent;
  check bool "several absent components" true (read ()))

let directory_and_read_failures () = with_directory (fun root _packages directory ->
  let absent = load_declarations ~directory:(Filename.concat root "absent") in
  check bool "missing declaration directory is a complete empty configuration" true absent.complete;
  check int "no missing-directory issue" 0 (List.length absent.issues);
  let not_directory = Filename.concat root "file" in
  write not_directory "a file";
  let unreadable = load_declarations ~directory:not_directory in
  check bool "failed listing cannot authorize detachment" false unreadable.complete;
  check int "failed listing has an issue" 1 (List.length unreadable.issues);
  let rejected = Filename.concat directory "not-a-file.toml" in
  Unix.mkdir rejected 0o700;
  let snapshot = load_declarations ~directory in
  check bool "unreadable declaration prevents deletion inference" false snapshot.complete;
  check (list string) "unreadable declaration retains its path" [rejected] snapshot.paths;
  check int "unreadable declaration is reported" 1 (List.length snapshot.issues))

let output_ports_are_typed_and_revisioned () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "frames.toml" in
  write path (declaration msx_binding);
  let install ports = write manifest (package () ^ ports); load_declaration ~path in
  let initial = unwrap (install {|
[world.outputs.frames]
lanes = ["msx/frame", "msx/state"]
[world.outputs.statistics]
all_lanes = true
|}) in
  let open Lane_addon_types in
  check bool "manifest has exact typed port selections" true
    (initial.package.outputs = ["frames", Selected_lanes ["msx/frame"; "msx/state"]; "statistics", All_lanes]);
  let reordered = unwrap (install {|
# Table order and membership order are not port identity.
[world.outputs.statistics]
all_lanes = true
[world.outputs.frames]
lanes = ["msx/state", "msx/frame"]
|}) in
  check string "port and selected-lane ordering preserve semantic revision" initial.revision reordered.revision;
  let changed = unwrap (install "\n[world.outputs.frames]\nlanes=[\"msx/state\"]\n") in
  check bool "mapping change alters the resolved configuration revision" true
    (initial.revision <> changed.revision);
  check string "package author's revision need not change to observe a mapping edit"
    initial.package.revision changed.package.revision;
  List.iter (fun ports -> check bool ("reject invalid output ports: " ^ ports) true
    (Result.is_error (install ports))) [
      "\n[world.outputs]\n";
      "\n[world.outputs.\"\"]\nall_lanes=true\n";
      "\n[world.outputs.frames]\nlanes=[]\n";
      "\n[world.outputs.frames]\nlanes=[\"\"]\n";
      "\n[world.outputs.frames]\nlanes=[\"msx/frame\",\"msx/frame\"]\n";
      "\n[world.outputs.frames]\nlanes=[1]\n";
      "\n[world.outputs.frames]\nall_lanes=false\n";
      "\n[world.outputs.frames]\nlanes=[\"msx/frame\"]\nall_lanes=true\n";
      "\n[world.outputs.frames]\nunknown=true\n";
      "\n[world.outputs]\nframes={all_lanes=true}\nframes={all_lanes=true}\n" ];
  write manifest (package ());
  List.iter (fun extra ->
    write path (declaration (Printf.sprintf {|[binding]
sources=[{source_id="upstream",kind="lane_output",installation_id="producer",selection="latest_completed",%s}]
|} extra)); check_error ("invalid output selector: " ^ extra) path)
    ["output_id=\"\""; "output_id=1"; "output=\"frames\""];
  let lane_output fields = write path (declaration (Printf.sprintf
    "[binding]\nsources=[{source_id=\"upstream\",kind=\"lane_output\",installation_id=\"producer\",%s}]\n" fields)) in
  lane_output "output_id=\"frames\",selection=\"latest_completed\",extra=1";
  check_refusal "a field a lane_output source does not have is refused" path
    "lane_output contains duplicate or unknown fields";
  lane_output "output_id=\"frames\"";
  check_refusal "a lane_output source without its selection is refused" path
    "lane_output selection must be latest_completed";
  (* The host turns the binding into JSON before any schema reads it. *)
  write path (declaration "[binding]\nwhen = 2026-11-12\n");
  check_refusal "a TOML date in a binding is refused before the schema" path
    "binding.when: TOML date/time values are unsupported; use an explicit string";
  write path (declaration "[binding]\nwhen = nan\n");
  check_refusal "a binding number that is not finite is refused before the schema" path
    "binding.when: non-finite numbers are not supported")

let package_interface () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let interface = {|
[interface]
binding_schema = '''{"type":"object","properties":{"sources":{"type":"array","items":{"type":"object","properties":{"source_id":{"type":"string"},"kind":{"type":"string"}},"required":["source_id","kind"],"additionalProperties":false}},"limit":{"type":"integer","minimum":1}},"required":["sources","limit"],"additionalProperties":false}'''
presentation = '''{"description":"Compare reported data","readings":[{"lane_id":"quality","path":["missing"],"label":"Missing records","unit":"records","format":"number"}]}'''
|} in
  write manifest (package () ^ "\n" ^ interface);
  let path = Filename.concat directory "quality.toml" in
  write path (declaration (msx_binding ^ "limit = 2\n"));
  let initial = unwrap (load_declaration ~path) in
  check int "package declares one display reading" 1 (List.length initial.package.presentation.readings);
  write path (declaration (msx_binding ^ "limit = 0\n"));
  check_error "invalid package binding rejected before worker install" path;
  write path (declaration msx_binding);
  check_error "missing required package binding rejected" path)

let binding_clock_format () =
  let schema day = `Assoc [
    "type", `String "object"; "additionalProperties", `Bool false;
    "properties", `Assoc ["day", day; "timezone", `Assoc ["type", `String "string"]]] in
  let clock = `Assoc ["type", `String "string"; "format", `String "iana-time-zone"] in
  let contract = schema clock in
  let check_day fields = Lane_addon_binding_schema.validate ~schema:contract (`Assoc fields) in
  unwrap (check_day ["timezone", `String "Seoul"]);
  unwrap (check_day ["day", `String "Asia/Seoul"]);
  check bool "only the declared field refers to a host clock" true
    (Result.is_error (check_day ["day", `String "Seoul"; "timezone", `String "UTC"]));
  check bool "a binding format cannot trigger I/O in ordinary tool validation" true
    (Result.is_error (Lane_addon_action.validate_value_schema contract));
  List.iter (fun invalid ->
    check bool "unsupported, misplaced or duplicate formats are rejected" true
      (Result.is_error (Lane_addon_binding_schema.validate_schema (schema invalid)))) [
    `Assoc ["type", `String "string"; "format", `String "unknown"];
    `Assoc ["type", `String "integer"; "format", `String "iana-time-zone"];
    `Assoc ["type", `String "array"; "items", clock];
    `Assoc ["type", `String "string"; "format", `String "iana-time-zone"; "format", `String "iana-time-zone"]]

let refresh_policy_is_explicit () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "refresh.toml" in
  write path (declaration msx_binding);
  let initial = unwrap (load_declaration ~path) in
  check bool "omitted refresh policy preserves every callback" true
    (initial.package.refresh_policy=Lane_addon_types.Every_hint);
  write manifest (package () ^ "\n[interface]\nrefresh_policy = \"source_changes\"\n");
  let opted_in = unwrap (load_declaration ~path) in
  check bool "suppression requires a typed package opt-in" true
    (opted_in.package.refresh_policy=Lane_addon_types.Source_changes);
  check bool "refresh policy changes the applied configuration identity" false
    (initial.revision=opted_in.revision);
  write manifest (package () ^ "\n[interface]\nrefresh_policy = \"guess\"\n");
  check_error "unknown refresh policy is rejected" path)

(* A browser_document source names the browser Add-on installation it reads.
   A declaration written before that field is refused when it is read; it is
   not attached with a source that names no browser. *)
let browser_document_names_its_browser_installation () = with_directory (fun _root packages directory ->
  ignore (install_package packages);
  let path = Filename.concat directory "reader.toml" in
  let page installation = Printf.sprintf {|[binding]
sources = [{source_id = "page", kind = "browser_document",%s lane = "live", client_id = "0c000000-0000-4000-8000-000000000001", tab_id = 4, target_id = "fixture", environment = "fixture", request_id = "read"}]
|} installation in
  write path (declaration (page ""));
  check_error "a document source without its browser installation is refused" path;
  write path (declaration (page {| installation_id = "",|}));
  check_error "a blank browser installation is refused" path;
  write path (declaration (page {| installation_id = "browser-ego",|}));
  ignore (unwrap (load_declaration ~path)))


(* The shipped DOS world declares the binding contract that `load_file`
   enforces, and its checked-in declaration satisfies it. Without a contract a
   wrong binding only failed inside the worker, after the container had
   started, and the guided installer had nothing to offer. *)
let shipped_dos_world_declares_its_binding_contract () =
  let loaded = unwrap (load_in_repository ~path:(repo_file "addons/dos-world/install.toml")) in
  check string "the install declaration names its package" "dos-world" loaded.package.id;
  check string "and keeps its id" "dos-demo" loaded.id;
  check bool "the package declares a binding contract" true (Option.is_some loaded.package.binding_schema);
  with_directory (fun _root _packages directory ->
    let path = Filename.concat directory "candidate.toml" in
    let candidate body = write path (Printf.sprintf {|id = "candidate"
run_id = "dos-demo"
manifest_path = %S
%s|} (Unix.realpath (repo_file "addons/dos-world/lane.toml")) body) in
    let source = {|[[binding.sources]]
source_id = "guest"
kind = "lane_output"
installation_id = "dos-demo"
output_id = "guest"
selection = "latest_completed"
|} in
    candidate "[binding]\nsources = []\n";
    ignore (unwrap (load_in_repository ~path));
    candidate ("[binding]\n" ^ source);
    rejected_in_repository "dos-world takes no external source" path)

(* A persistent host_process worker is told its directory by one argument; a
   package that cannot receive it, or one that carries the argument without
   state, is refused where its manifest is read. *)
let native_persistent_state_is_a_declared_argument () = with_directory (fun _root packages _directory ->
  let path = Filename.concat packages "native-state.toml" in
  let host = ("runtime = \"host_process\"", "max_reply_bytes = 4096") in
  let container = ("image = \"example:1\"",
    "cpus = 1\nmemory_bytes = 67108864\npids = 16\nmax_reply_bytes = 4096") in
  let load (runtime, resources) ~persistent command =
    write path (Printf.sprintf {|id = "native-state"
revision = "fixture-1"
title = "Native state"
%s
command = %s
contributions = ["observe"]
%s
[resources]
%s
|} runtime command (if persistent then "[world.state]\nmode = \"persistent\"\n" else "") resources);
    Lane_addon_manifest.load ~path in
  let accepted label result = match result with
    | Ok package -> package
    | Error error -> fail (label ^ ": " ^ Lane_addon_manifest.error_to_string error) in
  let refused label result = check bool label true (Result.is_error result) in
  let package = accepted "persistent host package"
    (load host ~persistent:true {|["worker", "--base-path", "{state_dir}"]|}) in
  check bool "the package keeps persistent state" true
    (package.state_storage = Lane_addon_types.Persistent);
  check (list string) "the manifest keeps the placeholder, not a path"
    ["worker"; "--base-path"; Lane_addon_types.state_directory_placeholder] package.command;
  check (list string) "the host puts its directory where the placeholder is"
    ["worker"; "--base-path"; "/store/state"]
    (Lane_addon_types.with_state_directory ~directory:"/store/state" package.command);
  refused "a persistent host package with nowhere to receive its directory"
    (load host ~persistent:true {|["worker"]|});
  refused "a persistent host package with two places for its directory"
    (load host ~persistent:true {|["worker", "{state_dir}", "{state_dir}"]|});
  refused "the executable is not a place for the directory"
    (load host ~persistent:true {|["{state_dir}", "--base-path"]|});
  refused "an ephemeral host package has no directory to receive"
    (load host ~persistent:false {|["worker", "{state_dir}"]|});
  refused "a container mounts its state itself"
    (load container ~persistent:true {|["worker", "{state_dir}"]|});
  ignore (accepted "persistent container package"
    (load container ~persistent:true {|["worker", "--base-path", "/state"]|})))

(* A worker learns the host's reply limit from its command: the host puts the
   package's max_reply_bytes where {max_reply_bytes} stands, in either
   execution, and never runs the placeholder as the executable. *)
let a_worker_receives_its_reply_limit_as_an_argument () = with_directory (fun _root packages _directory ->
  let path = Filename.concat packages "reply-limit.toml" in
  let load (runtime, resources) command =
    write path (Printf.sprintf {|id = "reply-limit"
revision = "fixture-1"
title = "Reply limit"
%s
command = %s
contributions = ["observe"]
[resources]
%s
|} runtime command resources);
    Lane_addon_manifest.load ~path in
  let host = ("runtime = \"host_process\"", "max_reply_bytes = 4096") in
  let container = ("image = \"example:1\"",
    "cpus = 1\nmemory_bytes = 67108864\npids = 16\nmax_reply_bytes = 8192") in
  List.iter (fun (label, execution, limit) ->
    match load execution {|["worker", "--max-reply-bytes", "{max_reply_bytes}"]|} with
    | Error error -> fail (label ^ ": " ^ Lane_addon_manifest.error_to_string error)
    | Ok package ->
        check (list string) (label ^ ": the manifest keeps the placeholder")
          ["worker"; "--max-reply-bytes"; Lane_addon_types.max_reply_bytes_placeholder] package.command;
        check (list string) (label ^ ": the host puts the package's limit where it stands")
          ["worker"; "--max-reply-bytes"; limit]
          (Lane_addon_types.with_max_reply_bytes package package.command))
    ["a host process", host, "4096"; "a container", container, "8192"];
  check bool "the executable is not a place for the limit" true
    (Result.is_error (load host {|["{max_reply_bytes}", "worker"]|})))

let review_join_takes_one_register () = with_directory (fun _ packages directory ->
  let manifest = repo_file "addons/review-join/lane.toml" in
  write (Filename.concat packages "lane.toml")
    (In_channel.with_open_bin manifest In_channel.input_all);
  let path = Filename.concat directory "joint-review.toml" in
  let load sources =
    write path (declaration ~id:"joint-review" ~run_id:"contracts"
      ~extra:"operator_authority = true\nenabled = false" ("[binding]\n" ^ sources));
    load_declaration ~path
  in
  let snapshot = {|[[binding.sources]]
source_id = "contracts"
kind = "snapshot_file"
path = "/data/register.json"
|} in
  let upstream = {|[[binding.sources]]
source_id = "erp"
kind = "lane_output"
installation_id = "ledger"
selection = "latest_completed"
|} in
  let from_file = unwrap (load snapshot) in
  check bool "a new register stays off until enabled" false from_file.enabled;
  let from_lane = unwrap (load (upstream ^ "output_id = \"current-reviews\"\n")) in
  check bool "changing the register replaces the worker input" false
    (String.equal from_file.revision from_lane.revision);
  check bool "an empty binding is not a register" true
    (Result.is_error (load "sources = []\n"));
  check bool "must select a named output" true (Result.is_error (load upstream));
  check bool "two registers cannot be treated as one export" true
    (Result.is_error (load (snapshot ^ upstream ^ "output_id = \"current-reviews\"\n"))))

(* The host manifests of the DOS and MSX machines run the same workers as their
   container manifests. A revision, tool or port change to one fails here until
   the other follows; they differ in execution and in how the worker is told
   where its state is. *)
let machine_host_manifests_differ_only_in_execution_and_state_argument () =
  List.iter (fun addon ->
    let load name =
      match Lane_addon_manifest.load ~path:(repo_file ("addons/" ^ addon ^ "/" ^ name)) with
      | Ok package -> package
      | Error error -> fail (addon ^ " " ^ name ^ ": " ^ Lane_addon_manifest.error_to_string error) in
    let container = load "lane.toml" and host = load "lane.host.toml" in
    (match host.execution with
     | Lane_addon_types.Host_process _ -> ()
     | Lane_addon_types.Container _ -> fail (addon ^ " lane.host.toml declares a container"));
    check bool (addon ^ " host manifest keeps persistent state") true
      (host.state_storage = Lane_addon_types.Persistent);
    check int (addon ^ " host manifest has one state argument") 1
      (Lane_addon_types.state_directory_arguments host.command);
    check int (addon ^ " both manifests bound a reply the same")
      (Lane_addon_types.max_reply_bytes container) (Lane_addon_types.max_reply_bytes host);
    let render package = Yojson.Safe.pretty_to_string (Lane_addon_types.package_to_json package) in
    check string (addon ^ " host manifest keeps every package field but execution and command")
      (render container)
      (render { host with execution = container.execution; command = container.command }))
    ["dos-machine"; "msx-machine"]

(* A manifest read by its path stands for the carried package with its id. The
   container packages of the two machines share those ids, and no server
   carries them. *)
let a_manifest_stands_for_its_carried_package () =
  let stands_for path = match Lane_addon_manifest.load ~path:(repo_file path) with
    | Ok package -> Option.map Lane_addon_carried.name (Lane_addon_carried.same_package package)
    | Error error -> fail (path ^ ": " ^ Lane_addon_manifest.error_to_string error) in
  List.iter (fun (path, expected) -> check (option string) path expected (stands_for path))
    [ "addons/camera/lane.toml", Some "camera"
    ; "addons/dos-machine/lane.host.toml", Some "dos-machine-host"
    ; "addons/dos-machine/lane.toml", None
    ; "addons/msx-machine/lane.host.toml", Some "msx-machine-host"
    ; "addons/msx-machine/lane.toml", None
    ; "addons/dos-world/lane.toml", None ]

let tool_hooks_are_selected_and_revisioned () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "hooks.toml" in
  write path (declaration msx_binding);
  let initial = unwrap (load_declaration ~path) in
  check bool "old package has no hooks" true (initial.package.tool_hooks = []);
  check bool "no hook key changes old package identity" true
    (Yojson.Safe.Util.member "tool_hooks" (Lane_addon_types.package_to_json initial.package) = `Null);
  write manifest (package () ^ "\n[world.tools]\nexport = [\"machine_step\"]\nhooks = [\"validate_output\"]\n");
  let default = unwrap (load_declaration ~path) in
  check bool "package selects output validation" true
    (default.package.tool_hooks = [Lane_addon_types.Validate_output]);
  write path (declaration ~extra:"tool_hooks = []" msx_binding);
  let off = unwrap (load_declaration ~path) in
  check bool "installation can turn optional hooks off" true (off.package.tool_hooks = []);
  check bool "hook change replaces the worker identity" true (off.revision <> default.revision);
  write path (declaration ~extra:"tool_hooks = [\"validate_input\"]" msx_binding);
  let input = unwrap (load_declaration ~path) in
  check bool "input can be selected independently" true
    (input.package.tool_hooks = [Lane_addon_types.Validate_input]);
  List.iter (fun extra ->
    write path (declaration ~extra msx_binding);
    check_error "unknown, duplicate or malformed hook selection is refused" path)
    ["tool_hooks = [\"unknown\"]"; "tool_hooks = [\"validate_input\", \"validate_input\"]";
     "tool_hooks = true"; "tool_hooks = [1]"])

let model_access_is_explicit_and_revisioned () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "model.toml" in
  write path (declaration msx_binding);
  let initial = unwrap (load_declaration ~path) in
  check bool "omitted model access grants no sampling" true
    (initial.package.model_access=Lane_addon_types.Model_disabled);
  write manifest (package () ^ "\n[interface]\nmodel_access = \"host_sampling\"\n");
  let enabled = unwrap (load_declaration ~path) in
  check bool "model access is a typed explicit package requirement" true
    (enabled.package.model_access=Lane_addon_types.Host_sampling);
  check bool "model access changes the applied configuration identity" false
    (initial.revision=enabled.revision);
  write manifest (package () ^ "\n[interface]\nmodel_access = \"disabled\"\n");
  let disabled = unwrap (load_declaration ~path) in
  check bool "explicitly disabled and omitted have identical semantics" true
    (initial.revision=disabled.revision);
  List.iter (fun value ->
    write manifest (package () ^ "\n[interface]\nmodel_access = " ^ value ^ "\n");
    check_error "unknown or untyped model access is rejected" path) ["\"auto\"";"true"])

let operator_asks_are_a_package_declaration () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "quiz.toml" in
  write path (declaration msx_binding);
  let initial = unwrap (load_declaration ~path) in
  check bool "a package without the table does not ask" false initial.package.operator_asks;
  check bool "and its package value carries no operator_asks key" true
    (Yojson.Safe.Util.member "operator_asks" (Lane_addon_types.package_to_json initial.package) = `Null);
  write manifest (package () ^ "\n[world.asks]\noperator = true\n");
  let asking = unwrap (load_declaration ~path) in
  check bool "operator = true lets the package ask" true asking.package.operator_asks;
  check bool "and changes the configuration identity" false (initial.revision = asking.revision);
  List.iter (fun table ->
    write manifest (package () ^ "\n[world.asks]\n" ^ table);
    check bool ("world.asks refuses " ^ table) true (Result.is_error (load_declaration ~path)))
    [ "operator = \"yes\"\n"; "operator = true\nkeeper = true\n" ])

let host_request_pages_are_a_package_declaration () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "quiz.toml" in
  write path (declaration msx_binding);
  let with_world world = write manifest (package () ^ "\n[world]\n" ^ world) in
  with_world "";
  let legacy = unwrap (load_declaration ~path) in
  with_world "shared_storage = false\n";
  check string "declining storage preserves the legacy revision" legacy.revision
    (unwrap (load_declaration ~path)).revision;
  with_world "shared_storage = true\n";
  check bool "opting in changes the worker identity" false
    (legacy.revision = (unwrap (load_declaration ~path)).revision);
  with_world "shared_storage = \"yes\"\n";
  check bool "a string cannot enable storage" true (Result.is_error (load_declaration ~path));
  with_world "[world.asks]\noperator = true\n";
  let initial = unwrap (load_declaration ~path) in
  check bool "a package without the key answers once" true
    (initial.package.host_request_listing = Lane_addon_types.One_answer);
  check bool "and its package value carries no host_request_pages key" true
    (Yojson.Safe.Util.member "host_request_pages" (Lane_addon_types.package_to_json initial.package) = `Null);
  with_world "host_request_pages = true\n[world.asks]\noperator = true\n";
  let paged = unwrap (load_declaration ~path) in
  check bool "host_request_pages = true answers in pages" true
    (paged.package.host_request_listing = Lane_addon_types.Pages);
  check bool "and changes the configuration identity" false (initial.revision = paged.revision);
  List.iter (fun (label, world) ->
    with_world world;
    check bool label true (Result.is_error (load_declaration ~path)))
    [ "a value that is not a boolean", "host_request_pages = \"yes\"\n[world.asks]\noperator = true\n"
    ; "pages without a host request", "host_request_pages = true\n" ])

let exact_protocol_is_the_one_this_server_speaks () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "quiz.toml" in
  write path (declaration msx_binding);
  write (Filename.concat packages "answer.json")
    {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}|};
  let with_world world = write manifest (package () ^ "\n[world]\n" ^ world) in
  let output = "[world.exact_outputs.answer]\nschema = \"answer.json\"\n" in
  let server = Lane_addon_types.exact_protocol in
  with_world (Printf.sprintf "exact_protocol = %d\n%s" server output);
  let declared = unwrap (load_declaration ~path) in
  check int "a package written for this server's protocol declares its exact output" 1
    (List.length declared.package.exact_outputs);
  List.iter (fun (label, world, words) ->
    with_world world;
    match load_declaration ~path with
    | Ok _ -> failf "%s was accepted" label
    | Error message ->
        List.iter (fun word -> check bool (label ^ " is refused naming " ^ word) true (contains message word)) words)
    [ "exact outputs without a protocol", output,
      [ "world.exact_protocol is missing"; Printf.sprintf "Exact protocol %d" server ]
    ; "another protocol", Printf.sprintf "exact_protocol = %d\n%s" (server + 1) output,
      [ Printf.sprintf "world.exact_protocol is %d" (server + 1); Printf.sprintf "Exact protocol %d" server ]
    ; "a protocol without exact outputs", Printf.sprintf "exact_protocol = %d\n" server,
      [ "world.exact_protocol requires exact_outputs" ]
    ; "a protocol that is not an integer", Printf.sprintf "exact_protocol = \"%d\"\n%s" server output,
      [ "world.exact_protocol requires an integer" ] ])

(* Writes this binary's copy of [id] where a [package = "<name>"]
   declaration looks for it, and answers that folder. *)
let place_carried packages id =
  let folder = unwrap (Lane_addon_carried.folder ~packages id) in
  List.iter (fun (file : Lane_addon_carried.file) ->
      let path = Filename.concat folder file.path in
      Fs_compat.mkdir_p (Filename.dirname path);
      write path file.contents)
    (Lane_addon_carried.package_files id);
  folder

let two_incomplete_workers_never_make_one_package () = with_directory (fun _ packages other ->
  let module C = Lane_addon_carried in
  let id = C.Candle_appraiser in
  let left = place_carried packages id and right = place_carried other id in
  let files = C.package_files id in
  let first = List.hd files and last = List.hd (List.rev files) in
  check bool "independent inputs" false (String.equal first.path last.path);
  let change folder (file : C.file) =
    let bytes = Bytes.of_string file.contents in
    Bytes.set bytes 0 (Char.chr ((Char.code file.contents.[0] + 1) land 255));
    write (Filename.concat folder file.path) (Bytes.to_string bytes)
  in
  change left first;
  change right last;
  let refused () = match C.installed_manifest ~packages id with
    | Ok _ -> fail "combined files from two incomplete packages"
    | Error _ -> () in
  let exchange () = Fs_compat.exchange_paths left right in
  refused ();
  exchange ();
  refused ();
  let running = Atomic.make true in
  let worker = Domain.spawn (fun () -> while Atomic.get running do exchange () done) in
  Fun.protect ~finally:(fun () -> Atomic.set running false; Domain.join worker)
    (fun () -> for _ = 1 to 100 do refused () done);
  ignore (place_carried packages id);
  check bool "complete worker restored" true (Result.is_ok (C.installed_manifest ~packages id));
  let untracked = Filename.concat left "extra" in
  Unix.mkdir untracked 0o700;
  refused ();
  Unix.rmdir untracked;
  check bool "original contents restored" true (Result.is_ok (C.installed_manifest ~packages id)))

let unreadable_worker_defers_reconciliation () = with_directory (fun root packages directory ->
  let worker = place_carried packages Lane_addon_carried.Candle_appraiser in
  let path = Filename.concat worker "lane.toml" in
  write (Filename.concat directory "installed.toml")
    "id=\"test\"\nrun_id=\"game\"\npackage=\"candle-appraiser\"\n[binding]\nsources=[]\n";
  let snapshot () = Config.load ~packages ~workspace:root ~directory in
  ignore (only_declaration (snapshot ()));
  Unix.chmod path 0;
  Fun.protect ~finally:(fun () -> Unix.chmod path 0o600) (fun () ->
    match Unix.access path [Unix.R_OK] with
    | () -> skip ()
    | exception Unix.Unix_error (Unix.EACCES, _, _) ->
        let result = snapshot () in
        check bool "cannot confirm disappearance" false result.complete;
        match result.issues with
        | [{kind=Config.Unreadable; id=Some "test"; _}] -> ()
        | _ -> fail "expected the unreadable worker to retain its declaration id");
  ignore (only_declaration (snapshot ())))

let carried_packages_are_complete_manifests () = with_directory (fun _root packages _directory ->
  List.iter (fun id ->
      let name = Lane_addon_carried.name id in
      check bool (name ^ " is found by its own name") true (Lane_addon_carried.of_name name = Some id);
      let revision = unwrap (Lane_addon_carried.revision id) in
      let folder = place_carried packages id in
      check string (name ^ " is installed under its name, revision and content digest")
        (Filename.concat packages
           (String.concat "-" [name; revision; String.sub (Lane_addon_carried.package_digest id) 0 12]))
        folder;
      let manifest = unwrap (Lane_addon_carried.installed_manifest ~packages id
        |> Result.map_error (Lane_addon_carried.installation_error_to_string id)) in
      match Lane_addon_manifest.load ~path:manifest with
      | Error error -> fail (name ^ ": " ^ Lane_addon_manifest.error_to_string error)
      | Ok package ->
          check string (name ^ " declares the revision its folder names") revision package.revision;
          match package.execution with
          | Lane_addon_types.Container _ -> failf "%s: expected a host package" name
          | Lane_addon_types.Host_process _ ->
              (match id with
               | Lane_addon_carried.Dos_machine_host | Lane_addon_carried.Msx_machine_host ->
                   check string (name ^ " is the host variant of the package its manifest declares")
                     (package.id ^ "-host") name
               | Lane_addon_carried.Candle_appraiser | Lane_addon_carried.Webhook | Lane_addon_carried.Camera
               | Lane_addon_carried.Operator_quiz | Lane_addon_carried.Signal_triggers
               | Lane_addon_carried.Trpg_table | Lane_addon_carried.Vst_phrase
               | Lane_addon_carried.Music_studio | Lane_addon_carried.Design_studio
               | Lane_addon_carried.Theme_studio | Lane_addon_carried.Mac_apps
               | Lane_addon_carried.Madeof ->
                   check string (name ^ " declares its own id") name package.id);
              (* Every install puts masc-addon-worker beside masc, so only the
                 packages it runs are written without --host-packages. *)
              check bool (name ^ " waits for --host-packages unless masc-addon-worker runs it")
                (match package.command with "masc-addon-worker" :: _ -> false | _ -> true)
                (Lane_addon_carried.needs_host_packages id))
    Lane_addon_carried.all)

(* RFC server-carries-its-machine-addon-packages 3.2: a build whose package
   bytes differ names another folder even when its revision is the same. *)
let carried_digest_format () =
  let module C = Lane_addon_carried in
  List.iter (fun id ->
    let raw = Buffer.create 0 in
    List.iter (fun (f : C.file) ->
      Printf.bprintf raw "%s\000%d\000%s" f.path (String.length f.contents) f.contents)
      (C.package_files id);
    let actual = Agent_core_sha256.hex (Buffer.contents raw) in
    check string (C.name id) actual (C.package_digest id)) C.all

let a_changed_byte_names_another_folder () =
  List.iter (fun id ->
      let name = Lane_addon_carried.name id in
      let files = Lane_addon_carried.package_files id in
      check string (name ^ "'s digest reads its carried files")
        (Lane_addon_carried.digest files) (Lane_addon_carried.package_digest id);
      let changed = match files with
        | first :: rest -> { first with contents = first.contents ^ "\n" } :: rest
        | [] -> failf "%s carries no files" name in
      check bool (name ^ " with one more byte has another digest") false
        (String.equal (String.sub (Lane_addon_carried.digest files) 0 12)
           (String.sub (Lane_addon_carried.digest changed) 0 12)))
    Lane_addon_carried.all

(* RFC server-carries-its-machine-addon-packages 3.3 and 3.4: a declaration
   names the DOS package that runs on the host, and its worker is looked up
   only beside the MASC executable. *)
let a_declaration_names_a_carried_host_package () = with_directory (fun _root packages directory ->
  let path = Filename.concat directory "dos.toml" in
  let declare keys = write path (Printf.sprintf
    "id = \"dos\"\nrun_id = \"memory\"\noperator_authority = true\n%s[binding]\nsources = []\n" keys) in
  let lookup (d : Config.declaration) = match d.package.execution with
    | Lane_addon_types.Host_process { command_lookup; _ } -> command_lookup
    | Lane_addon_types.Container _ -> failf "%s runs in a container" d.id in
  declare "package = \"dos-machine-host\"\n";
  (match load_declaration ~path with
   | Ok _ -> fail "a host package that is not installed was accepted"
   | Error message ->
       List.iter (fun word -> check bool ("the refusal names " ^ word) true (contains message word))
         ["is not installed"; "--host-packages"]);
  let folder = place_carried packages Lane_addon_carried.Dos_machine_host in
  let declaration = unwrap (load_declaration ~path) in
  check string "the declaration reads the folder's host manifest"
    (Unix.realpath (Filename.concat folder "lane.host.toml")) declaration.manifest_path;
  check string "and keeps the id the worker's state is kept under" "dos-machine" declaration.package.id;
  check bool "its worker is looked up beside MASC" true
    (lookup declaration = Lane_addon_types.Beside_masc);
  declare (Printf.sprintf "manifest_path = %S\n" (Filename.concat folder "lane.host.toml"));
  (match load_declaration ~path with
   | Ok _ -> fail "a manifest_path to the same folder was accepted"
   | Error message ->
       check bool "the refusal gives the line to write" true (contains message "package = \"dos-machine-host\""));
  declare "package = \"dos-machine-host\"\n";
  write (Filename.concat folder "skills/dos-play/SKILL.md") "another skill\n";
  match load_declaration ~path with
  | Ok _ -> fail "a folder with a changed skill was accepted"
  | Error message ->
      check bool "the changed skill is named" true
        (contains message "skills/dos-play/SKILL.md has other bytes"))

let a_declaration_names_a_carried_package () = with_directory (fun _root packages directory ->
  let path = Filename.concat directory "appraiser.toml" in
  let declare keys = write path (Printf.sprintf
    "id = \"appraiser\"\nrun_id = \"memory\"\noperator_authority = true\n%s[binding]\nsources = []\n" keys) in
  let refused label words =
    match load_declaration ~path with
    | Ok _ -> failf "%s was accepted" label
    | Error message ->
        List.iter (fun word -> check bool (label ^ " is refused naming " ^ word) true (contains message word)) words in
  let carried = Lane_addon_carried.Candle_appraiser in
  let folder = unwrap (Lane_addon_carried.folder ~packages carried) in
  declare "package = \"candle-appraiser\"\n";
  refused "a carried package that is not installed" ["is not installed"; folder; "masc carried-addon-setup"];
  ignore (place_carried packages carried);
  let declaration = unwrap (load_declaration ~path) in
  check string "the declaration resolves to the installed folder"
    (Unix.realpath (Filename.concat folder "lane.toml")) declaration.manifest_path;
  check string "and attaches the carried package" "candle-appraiser" declaration.package.id;
  check bool "the declaration records that it names the carried package" true
    (declaration.package_source = Config.Carried carried);
  declare (Printf.sprintf "manifest_path = %S\n" (Filename.concat folder "lane.toml"));
  refused "a manifest_path to the same folder" ["package = \"candle-appraiser\""];
  declare "package = \"candle-appraiser\"\n";
  let schema = Filename.concat folder "schemas/relation.json" in
  write schema "{}\n";
  refused "a folder whose schema has other bytes" ["schemas/relation.json has other bytes"; folder];
  ignore (place_carried packages carried);
  write (Filename.concat folder "notes.txt") "operator notes";
  refused "a folder with a file the package does not carry" ["unexpected notes.txt"];
  Sys.remove (Filename.concat folder "notes.txt");
  Sys.remove (Filename.concat folder "schemas/grade.json");
  refused "a folder missing a carried file" ["missing schemas/grade.json"];
  ignore (place_carried packages carried);
  Sys.remove schema;
  Unix.symlink (Filename.concat directory "appraiser.toml") schema;
  refused "a folder holding a symbolic link" ["schemas/relation.json is not a regular file or directory"];
  Sys.remove schema;
  ignore (place_carried packages carried);
  check bool "the restored folder is accepted again" true (Result.is_ok (load_declaration ~path));
  List.iter (fun (label, keys, words) -> declare keys; refused label words)
    [ "both package and manifest_path",
      "package = \"candle-appraiser\"\nmanifest_path = \"../packages/lane.toml\"\n", ["both package and manifest_path"]
    ; "neither package nor manifest_path", "", ["requires package or manifest_path"]
    ; "a package this server does not carry", "package = \"browser-ego\"\n",
      ["\"browser-ego\" is not one this server carries"; "candle-appraiser"]
    ; "a package that is not a name", "package = 1\n", ["package requires"] ])

let exact_outputs_are_package_schemas () = with_directory (fun root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "quiz.toml" in
  write path (declaration msx_binding);
  let schemas = Filename.concat packages "schemas" in
  Unix.mkdir schemas 0o700;
  let author = {|{"type":"object","properties":{"questions":{"type":"array","items":{"type":"string"}}},"required":["questions"],"additionalProperties":false}|} in
  write (Filename.concat schemas "author.json") author;
  write (Filename.concat schemas "grade.json") {|{"type":"object","properties":{"verdict":{"type":"string","enum":["correct","incorrect"]}},"additionalProperties":false}|};
  let with_outputs tables = write manifest (package () ^ "\n[world]\nexact_protocol = 1\n" ^ tables) in
  let initial = unwrap (load_declaration ~path) in
  check int "a package without the table declares no exact output" 0
    (List.length initial.package.exact_outputs);
  check bool "and its package value carries no exact_outputs key, so its revision is unchanged" true
    (Yojson.Safe.Util.member "exact_outputs" (Lane_addon_types.package_to_json initial.package) = `Null);
  with_outputs {|[world.exact_outputs.grade]
schema = "schemas/grade.json"
[world.exact_outputs.author]
schema = "schemas/author.json"
|};
  let declared = unwrap (load_declaration ~path) in
  check (list string) "outputs are listed in name order" ["author"; "grade"]
    (List.map (fun (output : Lane_addon_types.exact_output) -> output.name) declared.package.exact_outputs);
  check bool "the schema is the file's JSON" true
    ((List.hd declared.package.exact_outputs).schema = Yojson.Safe.from_string author);
  check bool "declaring exact outputs changes the configuration identity" false
    (initial.revision = declared.revision);
  let select route =
    with_outputs (Printf.sprintf {|[world.exact_outputs.grade]
schema = "schemas/grade.json"
[world.exact_outputs.author]
schema = "schemas/author.json"
route = %S
|} route);
    unwrap (load_declaration ~path) in
  let restricted = select "patch" in
  check bool "only the named output requires a patch" true
    (List.map (fun (o : Lane_addon_types.exact_output) -> o.route) restricted.package.exact_outputs
     = [Lane_addon_types.Patch_only; Lane_addon_types.Lane_or_patch]);
  check bool "the routing contract is in the revision" true (restricted.revision <> declared.revision);
  let ordinary = select "lane_or_patch" in
  check bool "the ordinary route keeps the package value" true
    (Lane_addon_types.package_to_json ordinary.package = Lane_addon_types.package_to_json declared.package);
  (match Lane_addon_inventory.asked_in ordinary with
   | [_author; grade] ->
       check bool "only grade needs a direct model setting" true
         (Lane_addon_inventory.asked_in restricted = [grade])
   | _ -> fail "the ordinary package has two direct model jobs");
  check bool "a disabled installation needs no direct settings" true
    (Lane_addon_inventory.asked_in {restricted with enabled = false} = []);
  with_outputs {|[world.exact_outputs.grade]
schema = "schemas/grade.json"
[world.exact_outputs.author]
schema = "schemas/author.json"
|};
  write (Filename.concat schemas "grade.json") {|{"type":"object","properties":{"verdict":{"type":"string"}},"additionalProperties":false}|};
  let edited = unwrap (load_declaration ~path) in
  check bool "editing a schema file changes the configuration identity" false
    (declared.revision = edited.revision);
  with_outputs {|[world.exact_outputs.grade]
description = "Grades the answer"
schema = "schemas/grade.json"
[world.exact_outputs.author]
schema = "schemas/author.json"
|};
  check (list (pair string (option string))) "an output says what its model does, or nothing"
    ["author", None; "grade", Some "Grades the answer"]
    (List.map (fun (output : Lane_addon_types.exact_output) -> output.name, output.description)
      (unwrap (load_declaration ~path)).package.exact_outputs);
  write manifest (package ());
  check string "removing the table returns to the first identity" initial.revision
    (unwrap (load_declaration ~path)).revision;
  write (Filename.concat schemas "text.json") {|{"type":"string"}|};
  write (Filename.concat schemas "pattern.json") {|{"type":"object","patternProperties":{"^a":{"type":"string"}},"additionalProperties":false}|};
  write (Filename.concat schemas "broken.json") {|{"type":"object",|};
  write (Filename.concat root "outside.json") author;
  Unix.symlink (Filename.concat root "outside.json") (Filename.concat schemas "escape.json");
  List.iter (fun (label, tables) ->
    with_outputs tables;
    match load_declaration ~path with
    | Ok _ -> failf "%s was accepted" label
    | Error message ->
        check bool (label ^ " is refused by the exact_outputs reader") true
          (contains message "world.exact_outputs"))
    [ "a directory", "[world.exact_outputs.author]\nschema = \"schemas\"\n";
      "an upper-case name", "[world.exact_outputs.Author]\nschema = \"schemas/author.json\"\n";
      "a name starting with a digit", "[world.exact_outputs.2nd]\nschema = \"schemas/author.json\"\n";
      "a key beside schema", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\nmodel = \"x\"\n";
      "no schema", "[world.exact_outputs.author]\n";
      "a blank description", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\ndescription = \" \"\n";
      "a description of two lines", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\ndescription = \"one\\ntwo\"\n";
      "a description that is no string", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\ndescription = 1\n";
      "non-boolean schema grant", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\nrequest_schema = \"true\"\n";
      "unknown route", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\nroute = \"patchwork\"\n";
      "non-string route", "[world.exact_outputs.author]\nschema = \"schemas/author.json\"\nroute = true\n";
      "an empty table", "[world.exact_outputs]\n";
      "a parent path", "[world.exact_outputs.author]\nschema = \"../outside.json\"\n";
      "an absolute path", Printf.sprintf "[world.exact_outputs.author]\nschema = %S\n" (Filename.concat root "outside.json");
      "a missing file", "[world.exact_outputs.author]\nschema = \"schemas/absent.json\"\n";
      "a symlink out of the package", "[world.exact_outputs.author]\nschema = \"schemas/escape.json\"\n";
      "invalid JSON", "[world.exact_outputs.author]\nschema = \"schemas/broken.json\"\n";
      "a schema that is not an object", "[world.exact_outputs.author]\nschema = \"schemas/text.json\"\n";
      "an unsupported keyword", "[world.exact_outputs.author]\nschema = \"schemas/pattern.json\"\n" ])

let exact_outputs_are_selected_independently () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let schema = {|{"type":"object","properties":{"value":{"type":"string"}},"required":["value"],"additionalProperties":false}|} in
  write (Filename.concat packages "answer.json") schema;
  write manifest (package () ^ {|
[world]
exact_protocol = 1
[world.tools]
export = []
hooks = ["validate_input", "validate_output"]
[world.exact_outputs.plan]
schema = "answer.json"
[world.exact_outputs.extract]
schema = "answer.json"
|});
  let path = Filename.concat directory "browser.toml" in
  let install extra =
    write path (declaration ~extra msx_binding);
    load_declaration ~path in
  let names (value:Config.declaration) = List.map
      (fun (output:Lane_addon_types.exact_output) -> output.name) value.package.exact_outputs in
  let default = unwrap (install "") in
  check bool "a package grants only its fixed schema by default" true
    (List.for_all (fun (output:Lane_addon_types.exact_output) -> output.request_schema=Package_schema_only)
      default.package.exact_outputs);
  check (list string) "omission keeps package outputs" ["extract";"plan"] (names default);
  let all = unwrap (install {|exact_outputs = ["plan", "extract"]|}) in
  check string "explicit full selection has the same effective identity" default.revision all.revision;
  check (list string) "selection order does not replace package order" ["extract";"plan"] (names all);
  let selected = unwrap (install {|exact_outputs = ["plan"]|}) in
  check (list string) "one named model output can be enabled" ["plan"] (names selected);
  check bool "selection retains the package schema" true
    ((List.hd selected.package.exact_outputs).schema=Yojson.Safe.from_string schema);
  check bool "changing model selection changes worker inputs" true (selected.revision<>default.revision);
  check bool "model selection leaves tool hooks alone" true (selected.package.tool_hooks=default.package.tool_hooks);
  let off = unwrap (install {|exact_outputs = []|}) in
  check (list string) "empty selection disables all exact outputs" [] (names off);
  check bool "disabling model outputs keeps both contract hooks" true
    (off.package.tool_hooks=[Validate_input;Validate_output]);
  check bool "disabling outputs changes worker identity" true (off.revision<>default.revision);
  let unchecked = unwrap (install {|exact_outputs = ["plan"]
tool_hooks = []|}) in
  check (list string) "model output remains selected without contract hooks" ["plan"] (names unchecked);
  check bool "tool validation can be disabled independently" true (unchecked.package.tool_hooks=[]);
  let all_off = unwrap (install {|exact_outputs = []
tool_hooks = []|}) in
  check bool "all optional middleware can be disabled together" true
    (all_off.package.exact_outputs=[] && all_off.package.tool_hooks=[]);
  let restored = unwrap (install "") in
  check string "restoring package defaults restores effective identity" default.revision restored.revision;
  List.iter (fun selection ->
    match install ("exact_outputs = " ^ selection) with
    | Ok _ -> failf "invalid exact-output selection accepted: %s" selection
    | Error detail -> check bool "selection failure identifies exact output policy" true (contains detail "exact output" || contains detail "exact_outputs"))
    [ {|["unknown"]|}; {|["plan", "plan"]|}; {|["plan", 1]|}; {|[""]|};
      {|[" plan"]|}; "true"; {|"plan"|}; "{}" ];
  write manifest (package () ^ {|
[world]
exact_protocol = 1
[world.exact_outputs.plan]
schema = "answer.json"
[world.exact_outputs.extract]
schema = "answer.json"
request_schema = true
|});
  let granted=unwrap (install "") in
  check bool "a schema grant changes effective worker identity" true (granted.revision<>default.revision);
  let selected=unwrap (install {|exact_outputs = ["extract"]|}) in
  check bool "selection preserves the package's schema authority" true
    ((List.hd selected.package.exact_outputs).request_schema=Consumer_request_schema);
  write manifest (package ());
  check bool "selection cannot invent a package output" true
    (Result.is_error (install {|exact_outputs = ["plan"]|}));
  let absent = unwrap (install "") in
  let empty = unwrap (install {|exact_outputs = []|}) in
  check string "empty override without declarations keeps effective identity" absent.revision empty.revision)

let alternative_probes_do_not_observe_tool_calls () =
  let object_schema fields = `Assoc ["type",`String "object";
    "properties",`Assoc fields;"required",`List (List.map (fun (key,_) -> `String key) fields);
    "additionalProperties",`Bool false] in
  let branch operation = object_schema [
    "operation",`Assoc ["type",`String "string";"const",`String operation];
    "count",`Assoc ["type",`String "integer";"minimum",`Int 1;"maximum",`Int 2]] in
  let read=branch "read" and submit=branch "submit" in
  let schema branches = object_schema ["payload",`Assoc ["type",`String "array";
    "items",`Assoc ["type",`String "object";"oneOf",`List branches]]] in
  let input operation count = `Assoc ["payload",`List [`Assoc [
    "operation",`String operation;"count",count]]] in
  let tool="__addon_validation_observation_boundary" in
  let contract=schema [read;submit] in
  let hooks schema =
    let definition=Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
      "name",`String tool;"inputSchema",schema;"outputSchema",schema]) |> unwrap in
    Lane_addon_tool_hooks.prepare ~hooks:[Validate_input;Validate_output] definition |> unwrap in
  let reply value = {(Mcp_protocol.Mcp_types.tool_result_of_text "worker result") with
    is_error=Some false;structured_content=Some value} in
  let events=ref [] in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_event:(fun ~name ~attrs -> events := (name,attrs)::!events) (fun () ->
      let metric=Otel_metric_store.metric_tool_input_validation in
      let before=Otel_metric_store.metric_total metric in
      let log_before=(Log.Ring.bounds ()).total in
      let selected=hooks contract in
      List.iter (fun value ->
        ignore (unwrap (Lane_addon_action.validate_input ~schema:contract ~name:tool value));
        unwrap (Lane_addon_tool_hooks.before_call selected value);
        unwrap (Lane_addon_tool_hooks.after_call selected (reply value)))
        [input "read" (`Int 1);input "submit" (`Int 2)];
      List.iter (fun (label,value) ->
        check bool (label ^ " remains an input refusal") true
          (Result.is_error (Lane_addon_tool_hooks.before_call selected value));
        check bool (label ^ " remains an output refusal") true
          (Result.is_error (Lane_addon_tool_hooks.after_call selected (reply value))))
        ["zero matching alternatives",input "other" (`Int 1);
         "nested type",input "submit" (`String "1");
         "nested range",input "submit" (`Int 3);
         "closed nested object",`Assoc ["payload",`List [`Assoc [
           "operation",`String "submit";"count",`Int 1;"extra",`Bool true]]]];
      let overlapping=hooks (schema [read;submit;submit]) in
      let value=input "submit" (`Int 1) in
      check bool "two matching alternatives remain an input refusal" true
        (Result.is_error (Lane_addon_tool_hooks.before_call overlapping value));
      check bool "two matching alternatives remain an output refusal" true
        (Result.is_error (Lane_addon_tool_hooks.after_call overlapping (reply value)));
      check (float 0.) "schema probes emit no tool-validation counters" before
        (Otel_metric_store.metric_total metric);
      check int "schema probes emit no tool-validation events" 0 (List.length !events);
      check int "schema probes emit no rejection logs" log_before (Log.Ring.bounds ()).total;
      (* Real tool admission still owns one observation per validation, whether
         it accepts or refuses. It is not part of candidate branch matching. *)
      check bool "host boundary still accepts" true
        (Result.is_ok (Tool_input_validation.validate_args ~schema:contract ~name:tool
          ~args:(input "submit" (`Int 1)) ()));
      check bool "host boundary still refuses wrong types" true
        (Result.is_error (Tool_input_validation.validate_args ~schema:contract ~name:tool
          ~args:(`Assoc ["payload",`String "wrong type"]) ()));
      check (float 0.) "host boundary records two actual validations" (before +. 2.)
        (Otel_metric_store.metric_total metric);
      check (list (option string)) "only actual validations publish their outcome"
        [Some "pass";Some "fail"]
        (List.rev !events |> List.map (fun (_,attrs) ->
          match List.assoc_opt "tool.param.validation.result" attrs with
          | Some (`String value) -> Some value
          | _ -> None)))

let invalid_bounds_refused_at_declaration () =
  let validate = Lane_addon_action.validate_value_schema in
  let field child = `Assoc [ "type", `String "object"; "properties", `Assoc ["optional", child];
                           "additionalProperties", `Bool false ] in
  let union child = `Assoc [ "type", `String "string"; "oneOf", `List [child] ] in
  let array child = `Assoc [ "type", `String "array"; "items", child ] in
  let string_bound limit = `Assoc ["type", `String "string"; "minLength", limit] in
  check bool "an integral count is valid" true
    (Result.is_ok (validate (array (field (union (string_bound (`Float 1.)))))));
  List.iter (fun invalid ->
    check bool "malformed size inside an optional alternative" true
      (Result.is_error (validate (array (field (union (string_bound invalid)))))))
    [`Float 1.5; `Int (-1); `String "1"; `Null];
  (match validate (field (union (`Assoc ["type", `String "string"; "pattern", `String "^x"]))) with
   | Ok () -> fail "the action dialect cannot enforce pattern"
   | Error detail ->
     List.iter (fun name -> check bool name true (contains detail name))
       ["optional"; "oneOf[0]"; "pattern"]);
  check bool "a malformed numeric bound is refused before the tool runs" true
    (Result.is_error (validate (field (`Assoc ["type", `String "number"; "maximum", `String "5"]))))

let union_schema_messages_name_constraints_not_values () =
  let branch = `Assoc ["type",`String "string"] in
  let union branches = `Assoc ["type",`String "string";"oneOf",`List branches] in
  let check_union_error label branches value expected =
    match Lane_addon_action.validate_value ~schema:(union branches) ~name:"value" value with
    | Ok _ -> fail (label ^ ": accepted")
    | Error message -> check bool label true (contains message expected) in
  check_union_error "oneOf reports the number of overlapping alternatives" [branch; branch]
    (`String "x") "(2 matched)";
  check_union_error "unnamed alternatives identify their position and expected type" [branch]
    (`Int 1) "Alternative 1: /value requires string";
  check_union_error "a titled alternative is named by its title" [`Assoc ["title",`String "Plain text";"type",`String "string"]]
    (`Int 1) "Plain text: /value requires string";
  let minimum = `Assoc ["type", `String "number"; "minimum", `Int 0] in
  let number_union = `Assoc ["type", `String "number"; "oneOf", `List [minimum]] in
  (match Lane_addon_action.validate_value ~schema:number_union ~name:"value" (`Int (-123456)) with
   | Ok _ -> fail "value below minimum was accepted"
   | Error message ->
       check bool "numeric errors name the field and schema bound" true
         (contains message "Alternative 1: value must satisfy minimum 0");
       check bool "numeric errors omit the submitted value" false (contains message "-123456"));
  let unconstrained = `Assoc ["type",`String "object";"properties",`Assoc [];
    "additionalProperties",`Bool false] in
  check bool "pure union cannot silently ignore object constraints" true
    (Result.is_error (Lane_addon_action.validate_value_schema (`Assoc [
      "type",`String "object";"oneOf",`List [unconstrained];"required",`List [`String "x"]])));
  check bool "empty union is not an advertised enforceable schema" true
    (Result.is_error (Lane_addon_action.validate_value_schema (union [])))

let invalid_property_descriptions_refused_before_admission () =
  let schema description = `Assoc [
    "type", `String "object"; "additionalProperties", `Bool false;
    "properties", `Assoc ["x", `Assoc ["type", `String "string"; "description", description]]] in
  let prepare description =
    let input = schema description in
    let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
      "name", `String "describe"; "inputSchema", input; "outputSchema", input]) |> unwrap in
    Lane_addon_tool_hooks.prepare ~hooks:[Validate_input; Validate_output] tool in
  check bool "invalid metadata on an optional field" true (Result.is_error (prepare (`Bool false)));
  check bool "null has an empty description" true (Result.is_ok (prepare `Null));
  check bool "ordinary description" true (Result.is_ok (prepare (`String "optional")))

let prepared_hooks_check_nested_alternatives_and_siblings () =
  let branch tag = `Assoc ["type", `String "string"; "const", `String tag] in
  let schema = `Assoc [
    "type", `String "object"; "additionalProperties", `Bool false;
    "required", `List [`String "steps"];
    "properties", `Assoc ["steps", `Assoc [
      "type", `String "array"; "minItems", `Int 1;
      "items", `Assoc [
        "type", `String "object"; "additionalProperties", `Bool true;
        "required", `List [`String "verb"; `String "count"];
        "properties", `Assoc [
          "verb", `Assoc ["type", `String "string"; "maxLength", `Int 4;
                         "oneOf", `List [branch "get"; branch "store"]];
          "count", `Assoc ["type", `String "integer"; "minimum", `Int 1]]]]]] in
  let definition = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
    "name", `String "steps"; "inputSchema", schema; "outputSchema", schema]) |> unwrap in
  let hooks = Lane_addon_tool_hooks.prepare ~hooks:[Validate_input; Validate_output] definition |> unwrap in
  let input items = `Assoc ["steps", `List items] in
  let row verb count = `Assoc ["verb", `String verb; "count", `Int count;
                             "extensions", `Assoc ["custom", `List [`Null]]] in
  let first = row "get" 1 in
  let check_both label expected value =
    let reply = {(Mcp_protocol.Mcp_types.tool_result_of_text "") with
                 is_error = Some false; structured_content = Some value} in
    check bool (label ^ " on input") expected
      (Result.is_ok (Lane_addon_tool_hooks.before_call hooks value));
    check bool (label ^ " on output") expected
      (Result.is_ok (Lane_addon_tool_hooks.after_call hooks reply)) in
  check_both "open nested object" true (input [first; row "get" 2]);
  check_both "array minimum" false (input []);
  check_both "second item misses required field" false (input [first; `Assoc ["verb", `String "get"]]);
  check_both "second item misses both branches" false (input [first; row "put" 1]);
  check_both "matched branch violates sibling length" false (input [first; row "store" 1]);
  check_both "neighboring field violates minimum" false (input [first; row "get" 0]);
  check_both "closed outer object" false (`Assoc ["steps", `List [first]; "extra", `Int 1])

(* One definition decides which resource declarations can run. A cpu count
   Docker cannot represent is refused when the manifest is read, not later when
   the worker is installed. *)
let resources_are_checked_where_they_are_read () = with_directory (fun _root packages _declarations ->
  let manifest cpus = Printf.sprintf {|id = "resources-probe"
revision = "fixture-1"
title = "Resources probe"
image = "fixture/worker"
command = ["worker"]
contributions = ["observe"]

[resources]
cpus = %s
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|} cpus in
  let load cpus =
    let path = Filename.concat packages "resources-probe.toml" in
    write path (manifest cpus);
    Lane_addon_manifest.load ~path in
  check bool "a runnable declaration loads" true (Result.is_ok (load "0.5"));
  check bool "a cpu count below one nano-CPU is refused at load" true (Result.is_error (load "1e-12"));
  check bool "a zero cpu count is refused at load" true (Result.is_error (load "0.0"));
  check bool "check_resources agrees with the manifest" true
    (Result.is_error (Lane_addon_types.check_resources
      {Lane_addon_types.cpus = 1e-12; memory_bytes = 1L; pids = Some 1; max_reply_bytes = 1})))

let runtime_selects_enforceable_resources () = with_directory (fun _root packages _directory ->
  let path = Filename.concat packages "runtime-probe.toml" in
  let load runtime cpus memory pids =
    write path (Printf.sprintf {|id = "runtime-probe"
revision = "fixture-1"
title = "Runtime probe"
runtime = %S
image = "fixture/worker"
command = ["worker"]
contributions = ["observe"]
[resources]
cpus = %s
memory_bytes = %s
%s
max_reply_bytes = 4096
|} runtime cpus memory pids);
    Lane_addon_manifest.load ~path in
  (* 200 MiB is the least Apple container creates (#52244). *)
  let apple = match load "apple_container" "1" "209715200" "" with
    | Ok package -> package | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  check bool "explicit microVM runtime" true ((unwrap (Lane_addon_types.container apple)).runtime = Lane_addon_types.Apple_container);
  check bool "no imaginary PID cgroup" true ((unwrap (Lane_addon_types.container apple)).resources.pids = None);
  List.iter (fun (runtime,cpus,memory,pids) ->
    check bool "unsupported resource contract refused" true
      (Result.is_error (load runtime cpus memory pids)))
    ["apple_container","0.5","209715200","";
     "apple_container","1","209715201","";
     "apple_container","1","208666624","";
     "apple_container","1","134217728","";
     "apple_container","1","209715200","pids = 16";
     "docker","1","67108864","";
     "unknown","1","67108864",""];
  let docker = match load "docker" "0.5" "67108864" "pids = 16" with
    | Ok package -> package | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  check bool "Docker serialized identity remains unchanged" true
    (Yojson.Safe.Util.member "runtime" (Lane_addon_types.package_to_json docker) = `Null))

let native_execution_has_no_container_claims () = with_directory (fun _root packages _directory ->
  let path = Filename.concat packages "native-probe.toml" in
  let load ?(image="") resources =
    write path (Printf.sprintf {|id = "native-probe"
revision = "fixture-1"
title = "Native probe"
runtime = "host_process"
%s
command = ["python3", "server.py"]
contributions = ["observe"]
[world.tools]
export = ["native_increment"]
hooks = ["validate_input", "validate_output"]
[resources]
%s
|} image resources);
    Lane_addon_manifest.load ~path in
  let native = match load "max_reply_bytes = 4096" with
    | Ok package -> package | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  check bool "host execution is a distinct specification" true
    (match native.execution with
      | Lane_addon_types.Host_process {max_reply_bytes=4096; command_lookup=Lane_addon_types.As_written} -> true
      | Host_process _ | Container _ -> false);
  check int "shared protocol reads native envelope" 4096 (Lane_addon_types.max_reply_bytes native);
  check bool "container API cannot coerce native execution" true (Result.is_error (Lane_addon_types.container native));
  check (list string) "native exports belong to its shared contract" ["native_increment"] native.exported_tools;
  check bool "native selects both validation hooks" true
    (native.tool_hooks = [Lane_addon_types.Validate_input;Validate_output]);
  let serialized = Lane_addon_types.package_to_json native in
  check bool "native output has no image claim" true (Yojson.Safe.Util.member "image" serialized = `Null);
  check bool "native output declares only its actual envelope" true
    (Yojson.Safe.Util.member "resources" serialized = `Assoc ["max_reply_bytes",`Int 4096]);
  List.iter (fun resources -> check bool "native rejects unenforced or invalid declarations" true
    (Result.is_error (load resources)))
    ["max_reply_bytes = 4096\ncpus = 1";
     "max_reply_bytes = 4096\nmemory_bytes = 67108864";
     "max_reply_bytes = 4096\npids = 16";
     "max_reply_bytes = 4096\nother = 1";
     "max_reply_bytes = 0";"max_reply_bytes = -1";"cpus = 1"];
  check bool "native refuses an image rather than ignoring it" true
    (Result.is_error (load ~image:"image = \"unused\"" "max_reply_bytes = 4096")))

let browser_service_is_explicit () = with_directory (fun _root packages _directory ->
  let path=Filename.concat packages "browser.toml" in
  let load service extra=write path (Printf.sprintf {|id = "browser"
revision = "1"
title = "Browser"
runtime = "host_process"
service = %s
command = ["masc-browser-addon-worker"]
contributions = ["observe"]
[resources]
max_reply_bytes = 4096
%s
|} service extra);Lane_addon_manifest.load ~path in
  check bool "a browser package that names no source is refused as a browser_backend error" true
    (match load "\"browser\"" "" with
     | Ok _ -> false
     | Error error -> contains (Lane_addon_manifest.error_to_string error) "browser_backend");
  let ego=match load "\"browser\"\nbrowser_backend = \"ego\"" "" with Ok package -> package
    | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  check bool "a browser package names the one source its worker serves" true
    (ego.worker_service=Lane_addon_types.Browser_service Browser_lane.Backend.Ego);
  check bool "browser selection survives revision serialization" true
    (Yojson.Safe.Util.member "service" (Lane_addon_types.package_to_json ego)=`String "browser");
  check bool "its source survives revision serialization" true
    (Yojson.Safe.Util.member "browser_backend" (Lane_addon_types.package_to_json ego)=`String "ego");
  (* A browser worker answers no host requests, so a browser package that
     declares an exact output or operator asks is refused. *)
  write (Filename.concat packages "answer.json")
    {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}|};
  List.iter (fun (label, world) -> match load "\"browser\"\nbrowser_backend = \"ego\"" world with
    | Ok _ -> failf "a browser package with %s was accepted" label
    | Error error -> check bool ("a browser package with " ^ label ^ " is refused") true
        (contains (Lane_addon_manifest.error_to_string error) "omit exact_outputs and asks"))
    [ "an exact output", "[world]\nexact_protocol = 1\n[world.exact_outputs.answer]\nschema = \"answer.json\"";
      "operator asks", "[world.asks]\noperator = true" ];
  List.iter (fun (label, service) -> match load service "" with
    | Ok _ -> failf "%s was accepted" label
    | Error error -> check bool (label ^ " is refused as a browser_backend error") true
        (contains (Lane_addon_manifest.error_to_string error) "browser_backend"))
    [ "an unknown source", "\"browser\"\nbrowser_backend = \"chrome\"";
      "a source that is not a string", "\"browser\"\nbrowser_backend = 1";
      "a source on a tools package", "\"tools\"\nbrowser_backend = \"ego\"" ];
  List.iter (fun backend -> check bool (Browser_lane.Backend.to_wire backend ^ " is read as its source") true
    (match load (Printf.sprintf "\"browser\"\nbrowser_backend = %S" (Browser_lane.Backend.to_wire backend)) "" with
     | Ok package -> package.worker_service=Lane_addon_types.Browser_service backend
     | Error _ -> false)) Browser_lane.Backend.all;
  (* With no service the package serves tools, which name no source. *)
  write path {|id = "browser"
revision = "1"
title = "Browser"
runtime = "host_process"
browser_backend = "ego"
command = ["masc-browser-addon-worker"]
contributions = ["observe"]
[resources]
max_reply_bytes = 4096
|};
  check bool "a source with no service is refused as a browser_backend error" true
    (match Lane_addon_manifest.load ~path with
     | Ok _ -> false
     | Error error -> contains (Lane_addon_manifest.error_to_string error) "browser_backend");
  let exported=match load "\"browser\"\nbrowser_backend = \"ego\"" "[world.tools]\nexport = [\"browser_command\"]\ninvocation = \"host_context\"\nhooks = [\"validate_input\", \"validate_output\"]" with
    | Ok package -> package | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  check (list string) "browser exports require host caller context" ["browser_command"] exported.exported_tools;
  check bool "browser selects independent input/output middleware" true
    (exported.tool_invocation=Lane_addon_types.Host_context &&
     exported.tool_hooks=[Lane_addon_types.Validate_input;Validate_output]);
  List.iter (fun (service,extra) -> check bool "unsupported service contract refused" true
    (Result.is_error (load service extra)))
    (* Each browser case names its source, so it is refused for its own
       reason rather than for naming none. *)
    ["\"unknown\"","";"true","";"\"browser\"\nbrowser_backend = \"ego\"","[world.state]\nmode = \"persistent\"";
     "\"browser\"\nbrowser_backend = \"ego\"","[interface]\nmodel_access = \"host_sampling\"";
     "\"browser\"\nbrowser_backend = \"ego\"","[world.tools]\nexport = [\"arbitrary_tool\"]"])

let tool_exports_are_explicit_and_revisioned () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "machine.toml" in
  write path (declaration msx_binding);
  let original = unwrap (load_declaration ~path) in
  check (list string) "no implicit exports" [] original.package.exported_tools;
  let install names =
    write manifest (package () ^ "\n[world.tools]\nexport = " ^ names ^ "\n");
    load_declaration ~path in
  let exported = unwrap (install {|["masc_msx_step", "masc_msx_load"]|}) in
  check (list string) "declared tools" ["masc_msx_load"; "masc_msx_step"] exported.package.exported_tools;
  check bool "tool membership changes applied revision" true (original.revision <> exported.revision);
  let reordered = unwrap (install {|["masc_msx_load", "masc_msx_step"]|}) in
  check string "declaration order does not restart worker" exported.revision reordered.revision;
  List.iter (fun names -> check bool ("invalid exports: " ^ names) true (Result.is_error (install names)))
    [ {|["masc_msx_load", "masc_msx_load"]|}; {|["lane_observe"]|}; {|[""]|}; {|[" leading"]|}; {|[7]|} ];
  let removed = unwrap (install "[]") in
  check (list string) "removing exports clears contract" [] removed.package.exported_tools)

let persistent_state_is_explicit_and_revisioned () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "machine.toml" in
  write path (declaration msx_binding);
  let original = unwrap (load_declaration ~path) in
  check bool "legacy packages are ephemeral" true
    (original.package.state_storage = Masc.Lane_addon_types.Ephemeral);
  let install state =
    write manifest (package () ^ "\n[world.state]\n" ^ state ^ "\n");
    load_declaration ~path in
  let persistent = unwrap (install {|mode = "persistent"|}) in
  check bool "persistent storage is explicit" true
    (persistent.package.state_storage = Masc.Lane_addon_types.Persistent);
  check bool "storage policy changes installation revision" true
    (persistent.revision <> original.revision);
  List.iter (fun state -> check bool "invalid state contract refused" true
    (Result.is_error (install state)))
    [ {|mode = "writable"|}; {|mode = true|}; {|mode = "persistent"
path = "/host"|} ])

let exact_in_flight_count_is_outside_worker_identity () = with_directory (fun _root packages directory ->
  ignore (install_package packages);
  let path = Filename.concat directory "frames.toml" in
  write path (declaration msx_binding);
  let original = unwrap (load_declaration ~path) in
  check int "a declaration without the key runs one exact request at a time"
    (Config.one_exact_at_a_time :> int) (original.max_exact_in_flight :> int);
  write path (declaration ~extra:"max_exact_in_flight = 3" msx_binding);
  let widened = unwrap (load_declaration ~path) in
  check int "the declared count is read" 3 (widened.max_exact_in_flight :> int);
  check string "the count is not a worker input" original.revision widened.revision;
  List.iter (fun value ->
    write path (declaration ~extra:("max_exact_in_flight = " ^ value) msx_binding);
    check_error ("a count that is not an integer of 1 or more: " ^ value) path)
    ["0"; "-1"; "1.5"; "\"3\""; "true"; "[3]"])

let ui_category_is_strict_display_metadata () = with_directory (fun _root packages directory ->
  let manifest = install_package packages in
  let path = Filename.concat directory "observer.toml" in
  write path (declaration msx_binding);
  let original = unwrap (load_declaration ~path) in
  check bool "absence remains unclassified" true (original.package.ui_category=None);
  let module Category = Lane_addon_category in
  let cases = ["memory_judgment",Category.Memory_and_judgment;
    "browser",Category.Browser;"external_communications",Category.External_communications;
    "voice_media",Category.Voice_and_media;"execution_environment",Category.Execution_environment;
    "analysis",Category.Analysis] in
  List.iter (fun (wire,expected) ->
    write manifest (Printf.sprintf "ui_category = %S\n%s" wire (package ()));
    let found = unwrap (load_declaration ~path) in
    check bool "declared category is typed without using package identity" true
      (found.package.ui_category=Some expected);
    check bool "the package wire retains its original declaration" true
      (Yojson.Safe.Util.member "ui_category" (Lane_addon_types.package_to_json found.package)=`String wire);
    check string "category is excluded from worker input identity" original.revision found.revision;
    check bool "all other worker inputs remain equal" true
      (Lane_addon_types.same_execution_package original.package found.package)) cases;
  let changed = {original.package with ui_category=Some Category.Analysis} in
  List.iter (fun package -> check bool "category never hides a changed worker input" false
    (Lane_addon_types.same_execution_package original.package package))
    [{changed with command=["different-worker"]};
     {changed with model_access=Lane_addon_types.Host_sampling};
     {changed with worker_service=Lane_addon_types.Browser_service Browser_lane.Backend.Ego};
     {changed with tool_hooks=[Lane_addon_types.Validate_input]}];
  List.iter (fun category ->
    write manifest ("ui_category = " ^ category ^ "\n" ^ package ());
    check bool "invalid declared category is not absence or a guessed role" true
      (Result.is_error (load_declaration ~path)))
    ["\"unknown\"";"\"\"";"\"Browser\"";"\" browser\"";"\"browser \"";
     "true";"1";"1.5";"[]";"[\"browser\", \"analysis\"]";"{}";"2026-10-23"];
  write manifest ("ui_category = \"analysis\"\nui_category = \"browser\"\n" ^ package ());
  check bool "duplicate category is rejected before installation" true
    (Result.is_error (load_declaration ~path));
  List.iter (fun value -> check bool "wire categories reject unsupported JSON" true
    (Result.is_error (Category.of_json value)))
    [`Null;`Bool false;`Int 0;`List [];`Assoc [];`String "unknown"];
  check bool "unclassified package wire invents no category" true
    (match Lane_addon_types.package_to_json original.package with
     | `Assoc fields -> not (List.mem_assoc "ui_category" fields)
     | _ -> false))

let ego_installation_space_is_validated_and_revisioned () = with_directory (fun _root packages directory ->
  let manifest=Filename.concat packages "lane.toml" in
  write manifest {|id="ego-fixture"
revision="1"
title="Ego fixture"
runtime="host_process"
service="browser"
browser_backend="ego"
command=["masc-browser-addon-worker"]
contributions=["observe"]
[resources]
max_reply_bytes=4096
|};
  let path=Filename.concat directory "ego.toml" in
  let load space=Config.load_source ~packages:(packages_beside (Filename.dirname path)) ~manifest_scope:(Config.Declared_authority (Filename.dirname directory)) ~source_path:path ~source_text:(declaration ("[binding]\nsources=[]\n" ^ space)) in
  let workspace=unwrap (load "") and first=unwrap (load "space={name=\"first Goal\",profile=\"p1\"}\n")
  and second=unwrap (load "space={agent_space_id=52}\n") in
  check bool "Space is retained in declaration binding" true
    (Yojson.Safe.Util.member "space" second.binding=`Assoc ["agent_space_id",`Int 52]);
  check bool "two targets and default have distinct semantic revisions" true
    (workspace.revision<>first.revision && first.revision<>second.revision && workspace.revision<>second.revision);
  List.iter (fun space -> check bool "invalid Space fails declaration validation before publication" true
    (Result.is_error (load (space ^ "\n"))))
    ["space=\"first Goal\"";"space=52";"space={}";"space=true";"space={name=\"first Goal\"}";
     "space={name=\"first Goal\",profile=\" \"}";"space={agent_space_id=-1}";
     "space={agent_space_id=9007199254740992}";"space={agent_space_id=52.0}";
     "space=[{agent_space_id=1},{agent_space_id=2}]"];
  check bool "source validation wrote no declaration" false (Sys.file_exists path))

let webhook_connections_name_real_jacks () = with_directory (fun root packages directory ->
  let module Jack = Patchbay_first_class in
  let manifest = Filename.concat packages "lane.toml" in
  write manifest {|id="other-plugin"
revision="1"
title="Other plugin"
image="example:1"
command=["worker"]
contributions=["observe","act"]
[resources]
cpus=0.5
memory_bytes=134217728
pids=16
max_reply_bytes=4194304
[world.outputs]
"pull.request"={all_lanes=true}
all={all_lanes=true}
pull_request={all_lanes=true}
[world.actions]
tool="all"
[world.tools]
export=["pull.request","send-update"]
|};
  let path = Filename.concat directory "frames.toml" in
  let source ?id ?run_id connections =
    declaration ?id ?run_id ~extra:("operator_authority=true\n" ^ connections) "[binding]\nsources=[]\n" in
  let load ?id ?run_id connections = Config.load_source ~packages ~manifest_scope:(Config.Declared_authority root)
      ~source_path:path ~source_text:(source ?id ?run_id connections) in
  let ordinary = load "" |> unwrap in
  check (list string) "unbound manifest keeps its original output names" ["all";"pull.request";"pull_request"]
    (List.map fst ordinary.package.outputs |> List.sort String.compare);
  let webhook id direction port = Printf.sprintf
    "\n[[webhooks]]\nid=%S\ndirection=%S\nprotocol=\"masc_v1\"\nidentity={kind=\"installation\"}\nsecret_name=\"signing\"\n%s\n"
    id direction port in
  let input name = webhook "receive" "inbound" (Printf.sprintf "output_id=%S" name) in
  let action name = webhook "send" "outbound" (Printf.sprintf "action_id=%S\ndestination=\"https://receiver.example/events\"" name) in
  let rejected ?id connection expected =
    (match load ?id connection with Ok _ -> fail "unaddressable webhook declaration loaded"
     | Error why -> check string "source validation identifies the binding and actual jack error" expected why);
    write path (source ?id connection);
    let snapshot = load_declarations ~directory in
    check int "an invalid binding cannot become an enabled installation" 0 (List.length snapshot.declarations);
    check (list string) "reconciliation reports the same refusal" [expected]
      (List.map (fun (issue:Config.issue) -> issue.message) snapshot.issues) in
  rejected (input "pull.request") "webhook \"receive\": invalid addon output_id 'pull.request': must not contain '.'";
  let wildcard = Jack.parse_out_jack "addon:game/frames.out.all" |> unwrap in
  check bool "the editor parses all as the wildcard" true (Jack.equal_out_port wildcard.port Out_all);
  rejected (input "all") "webhook \"receive\": incompatible port on addon:game/frames: addon output_id 'all' is reserved; use Out_all";
  rejected (action "pull.request") "webhook \"send\": invalid addon action_id 'pull.request': must not contain '.'";
  rejected ~id:"거실/카메라" (input "pull_request")
    "webhook \"receive\": the installation id '거실/카메라' is a segment of its address: \
     it cannot be . or .., or hold /, \\ or NUL";
  check string "an installation with webhooks takes any run id" "svc:v2"
    (load ~run_id:"svc:v2" (input "pull_request" ^ action "send-update") |> unwrap).run_id;
  let named = load (input "pull_request" ^ action "send-update") |> unwrap in
  check (list string) "supported named output" ["pull_request"] (Lane_webhook_config.inbound_output_ids named.webhooks);
  check (list string) "supported exported action" ["send-update"] (Lane_webhook_config.outbound_action_ids named.webhooks);
  let specific = Jack.parse_out_jack "addon:game/frames.out.pull_request" |> unwrap in
  check bool "the supported output names its own jack" true
    (Jack.equal_out_port specific.port (Out_addon_output "pull_request"));
  let all_action = load (action "all") |> unwrap in
  let specific_action = Jack.parse_in_jack "addon:game/frames.in.act:all" |> unwrap in
  check bool "all is a supported action name" true
    (Lane_webhook_config.outbound_action_ids all_action.webhooks=["all"] && Jack.equal_in_port specific_action.port (In_addon_act "all")))

(* The shipped example names the package this server carries; its worker is
   masc-addon-worker, looked up beside MASC. *)
let shipped_webhook_package_and_catalog () = with_directory (fun root packages directory ->
  let path = Filename.concat directory "webhook.toml" in
  write path (In_channel.with_open_bin (repo_file "docs/examples/lane-addons/webhook.toml") In_channel.input_all);
  (match load_declaration ~path with
   | Ok _ -> fail "a webhook package that is not installed was accepted"
   | Error message ->
       check bool "the refusal names the setup" true (contains message "masc carried-addon-setup writes it"));
  ignore (place_carried packages Lane_addon_carried.Webhook);
  let declaration = load_declaration ~path |> unwrap in
  check string "webhook package identity" "webhook" declaration.package.id;
  check (option string) "the actual send port" (Some "send") declaration.package.action_tool;
  check (list string) "the actual received port" ["received"] (List.map fst declaration.package.outputs);
  check (list string) "bound action belongs to the manifest" ["send"] (Lane_webhook_config.outbound_action_ids declaration.webhooks);
  check (list string) "the worker is masc-addon-worker" ["masc-addon-worker"; "webhook"] declaration.package.command;
  check bool "looked up beside MASC" true (match declaration.package.execution with
    | Lane_addon_types.Host_process { command_lookup; _ } -> command_lookup = Lane_addon_types.Beside_masc
    | Lane_addon_types.Container _ -> false);
  let catalog = Lane_addon_catalog.discover ~base_path:root ~root:packages ~load_package:(fun ~path ->
    Lane_addon_manifest.load ~path |> Result.map Lane_addon_catalog.metadata_of_package
    |> Result.map_error Lane_addon_manifest.error_to_string) |> unwrap in
  match catalog.entries with
  | [Lane_addon_catalog.Package {metadata;image;_}] ->
      check string "installed folder is discoverable" "webhook" metadata.id;
      check bool "its row names the carried package" true (metadata.carried = Some Lane_addon_carried.Webhook);
      check bool "host process needs no image receipt" true (image=None)
  | _ -> fail "installed webhook manifest must be the one catalog package")

(* The camera example names the carried package too; its worker serves the
   local page on the manifest's port. *)
let shipped_camera_package () = with_directory (fun _root packages directory ->
  let path = Filename.concat directory "camera.toml" in
  write path (In_channel.with_open_bin (repo_file "docs/examples/lane-addons/camera.toml") In_channel.input_all);
  (match load_declaration ~path with
   | Ok _ -> fail "a camera package that is not installed was accepted"
   | Error message ->
       check bool "the refusal names the setup" true (contains message "masc carried-addon-setup writes it"));
  ignore (place_carried packages Lane_addon_carried.Camera);
  let declaration = load_declaration ~path |> unwrap in
  check string "camera package identity" "camera" declaration.package.id;
  check (option string) "the request port" (Some "request_preview") declaration.package.action_tool;
  check (list string) "the connection output" ["connection"] (List.map fst declaration.package.outputs);
  check (list string) "the worker is masc-addon-worker" ["masc-addon-worker"; "camera"; "--port"; "19473"]
    declaration.package.command;
  check bool "looked up beside MASC" true (match declaration.package.execution with
    | Lane_addon_types.Host_process { command_lookup; _ } -> command_lookup = Lane_addon_types.Beside_masc
    | Lane_addon_types.Container _ -> false))
(* What one computer needs goes into the declaration, so the installation keeps
   using the package of the server that runs it. *)
let declared_arguments () = with_directory (fun _root packages directory ->
  ignore (place_carried packages Lane_addon_carried.Camera);
  ignore (place_carried packages Lane_addon_carried.Operator_quiz);
  let path = Filename.concat directory "camera.toml" in
  let load ?(package = "camera") arguments =
    write path (Printf.sprintf "id = \"camera\"\nrun_id = \"studio\"\npackage = %S\n%s\n[binding]\nsources = []\n"
      package arguments);
    load_declaration ~path in
  let plain = load "" |> unwrap and moved = load {|arguments = ["--port", "19500"]|} |> unwrap in
  check (list string) "they follow the package's command"
    (plain.package.command @ ["--port"; "19500"]) moved.package.command;
  check bool "a changed argument starts the worker again" false (String.equal plain.revision moved.revision);
  check string "none is the same as no key" plain.revision (load "arguments = []" |> unwrap).revision;
  let refused name ?package arguments expected = match load ?package arguments with
    | Ok _ -> failf "%s was accepted" name
    | Error message -> check bool name true (contains message expected) in
  refused "one text" {|arguments = "--port 19500"|} "arguments requires an array of strings";
  refused "a number" {|arguments = ["--port", 19500]|} "arguments requires an array of strings";
  refused "a blank word" {|arguments = [""]|} "non-blank";
  refused "a second state folder" ~package:"operator-quiz" {|arguments = ["{state_dir}"]|} "exactly one {state_dir}")

let shipped_vst_phrase_package () = with_directory (fun _root packages directory ->
  ignore (place_carried packages Lane_addon_carried.Vst_phrase);
  let path = Filename.concat directory "vst-phrase.toml" in
  let load sources =
    write path ({|id = "vst-phrase"
run_id = "default"
operator_authority = true
package = "vst-phrase"

[binding]
|} ^ sources);
    load_declaration ~path
  in
  let snapshot file = Printf.sprintf {|[[binding.sources]]
source_id = "vst-phrase"
kind = "snapshot_file"
path = %S
|} file in
  List.iter (fun invalid ->
    check bool "a snapshot source needs a nonblank path" true (Result.is_error (load invalid)))
    ["sources = []"; snapshot ""; snapshot "   "];
  let relative = load (snapshot "local/snapshot.json") |> unwrap in
  check string "relative paths are resolved beside the declaration"
    (Filename.concat directory "local/snapshot.json")
    Yojson.Safe.Util.(relative.binding |> member "sources" |> index 0 |> member "path" |> to_string);
  let file = {|/data/my "vst"/snapshot.json|} in
  let installed = load (snapshot file) |> unwrap in
  check string "the snapshot address survives declaration validation" file
    Yojson.Safe.Util.(installed.binding |> member "sources" |> index 0 |> member "path" |> to_string))

let shipped_theme_studio_package () = with_directory (fun _root packages directory ->
  ignore (place_carried packages Lane_addon_carried.Theme_studio);
  let path = Filename.concat directory "theme-studio.toml" in
  let source = In_channel.with_open_bin (repo_file "docs/examples/lane-addons/theme-studio.toml") In_channel.input_all in
  write path source;
  let installed = unwrap (load_declaration ~path) in
  check (list string) "one Exact output under the installation"
    ["palette"] (List.map (fun (output : Lane_addon_types.exact_output) -> output.name) installed.package.exact_outputs);
  check bool "operator declaration" true (installed.authority = Config.Operator_marked);
  let visibility = unwrap (Lane_addon_binding_visibility.declaration_desired_visibility [installed] installed.id) in
  check bool "a shared reader cannot spend the model order" true (visibility = Lane_addon_visibility.Operator_only);
  check int "no records granted" 0
    (List.length (unwrap (Lane_addon_records.grants ~operator_owned:true installed.binding)));
  check bool "manual attach cannot assume the declaration's authority" true
    (Result.is_error (Lane_addon_records.grants ~operator_owned:false installed.binding));
  let prefix = String.split_on_char '\n' source
    |> List.filter (fun line -> line <> "records = []") |> String.concat "\n" in
  List.iter (fun (label, extra) ->
      write path (prefix ^ "\n" ^ extra);
      check bool label true (Result.is_error (load_declaration ~path)))
    [ "an installation with shared visibility is refused", "";
      "a nonempty grant is refused", "[[binding.records]]\nsource_id = \"notes\"\nkind = \"wiki\"\n" ])

(* The operator quiz example names the carried package too. Its worker keeps
   the quiz log in the state folder the host hands it, and the example's record
   grants parse as operator-owned grants. *)
let shipped_operator_quiz_package () = with_directory (fun _root packages directory ->
  let path = Filename.concat directory "operator-quiz.toml" in
  write path (In_channel.with_open_bin (repo_file "docs/examples/lane-addons/operator-quiz.toml") In_channel.input_all);
  (match load_declaration ~path with
   | Ok _ -> fail "an operator-quiz package that is not installed was accepted"
   | Error message ->
       check bool "the refusal names the setup" true (contains message "masc carried-addon-setup writes it"));
  ignore (place_carried packages Lane_addon_carried.Operator_quiz);
  let loaded = load_declaration ~path |> unwrap in
  let package = loaded.package in
  check string "operator-quiz package identity" "operator-quiz" package.id;
  check (list string) "the package declares the author and grade outputs"
    ["author"; "grade"]
    (List.sort String.compare
       (List.map (fun (output : Lane_addon_types.exact_output) -> output.name) package.exact_outputs));
  check bool "the package asks the operator" true package.operator_asks;
  check bool "the quiz log lives on persistent state" true (package.state_storage = Lane_addon_types.Persistent);
  check (option string) "compose, dispute and export arrive through lane_act" (Some "lane_act") package.action_tool;
  check (list string) "the worker is masc-addon-worker with its state folder"
    ["masc-addon-worker"; "operator-quiz"; "--state-dir"; Lane_addon_types.state_directory_placeholder]
    package.command;
  check bool "looked up beside MASC" true (match package.execution with
    | Lane_addon_types.Host_process { command_lookup; _ } -> command_lookup = Lane_addon_types.Beside_masc
    | Lane_addon_types.Container _ -> false);
  check int "the example grants a Board and a repository" 2
    (List.length (unwrap (Lane_addon_records.grants ~operator_owned:true loaded.binding))))

(* The host checks the quiz's record grants and clock before starting its worker. *)
let operator_quiz_binding_contract () = with_directory (fun workspace packages directory ->
  ignore (place_carried packages Lane_addon_carried.Operator_quiz);
  let file_name = "quiz.toml" in
  let path = Filename.concat directory file_name in
  let source binding = Printf.sprintf {|id = "quiz"
run_id = "quiz"
operator_authority = true
package = "operator-quiz"

[binding]
sources = []
language = "ko"
%s
[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public"]
|} binding in
  let declaration binding = write path (source binding) in
  let module Editor = Lane_addon_declaration in
  let edited = function Ok result -> result | Error error -> fail error.Editor.message in
  let save ?revision zone =
    let mode, fields = match revision with
      | None -> "create", []
      | Some value -> "save", ["expected_source_revision", `String (Agent_core_sha256.to_hex value)] in
    let bytes = source (Printf.sprintf "timezone = %S\n" zone) in
    Editor.write_request (`Assoc (["mode", `String mode; "file_name", `String file_name;
                                   "source_text", `String bytes] @ fields))
    |> edited |> Editor.write ~packages ~workspace ~directory in
  let refuses_zone = function
    | Error { Editor.code = Invalid_declaration; message; _ } ->
        check bool "the operator can identify the field" true (contains message "binding.timezone")
    | Error error -> fail error.message
    | Ok _ -> fail "an unreadable time zone reached the stored declaration" in
  refuses_zone (save "Seoul");
  check bool "a bad clock publishes no installation" false (Sys.file_exists path);
  let created = edited (save "UTC") in
  let revision = created.document.source_revision in
  let is_stored expected =
    Agent_core_sha256.equal expected (unwrap (load_declaration ~path)).source_revision in
  refuses_zone (save ~revision "Asia/Missing");
  check bool "a refused edit leaves the active declaration intact" true (is_stored revision);
  let corrected = edited (save ~revision "Asia/Seoul") in
  check bool "a corrected zone can be saved with the same revision" true
    (is_stored corrected.document.source_revision);
  declaration "timezone = \"Asia/Seoul\"\n\n[[binding.records]]\nsource_id = \"wiki\"\nkind = \"wiki\"\n\n\
               [[binding.records]]\nsource_id = \"prs\"\nkind = \"github_pulls\"\nrepository_id = \"masc\"\n";
  check int "the binding also takes wiki and github_pulls grants" 3
    (List.length (unwrap (Lane_addon_records.grants ~operator_owned:true (unwrap (load_declaration ~path)).binding)));
  declaration {|timezone = "Asia/Seoul"

[[binding.records]]
source_id = "publications"
kind = "artifacts"
visibilities = ["shared"]

[[binding.records]]
source_id = "backlog"
kind = "tasks"

[[binding.records]]
source_id = "targets"
kind = "goals"

[[binding.records]]
source_id = "memory"
kind = "world_memory"
|};
  let binding = (unwrap (load_declaration ~path)).binding in
  let grants = unwrap (Lane_addon_records.grants ~operator_owned:true binding) in
  let open Lane_addon_records_world in
  let allowed source_id source =
    List.mem (Lane_addon_records.World { source_id; source }) grants in
  check bool "only shared publications" true (allowed "publications" (Artifacts Shared));
  check bool "no private publications" false (allowed "publications" (Artifacts Private));
  check bool "the worker can read task changes" true (allowed "backlog" Tasks);
  check bool "the worker can read goal changes" true (allowed "targets" Goals);
  check bool "the worker can read shared claims" true (allowed "memory" World_memory);
  check bool "only the operator grants access" true
    (Result.is_error (Lane_addon_records.grants ~operator_owned:false binding));
  (* The schema names the field that does not fit. *)
  declaration "";
  check_refusal "a missing time zone is named" path "\"value/timezone\": MISSING";
  declaration "timezone = \"Asia/Seoul\"\nwindow = 3\n";
  check_refusal "a key the package does not read is named" path "\"value/window\": unsupported field";
  (* The quiz follows no lesson, so it reads no since and no source. *)
  declaration "timezone = \"Asia/Seoul\"\nsince = 1794441600\n";
  check_refusal "since is not read" path "\"value/since\": unsupported field";
  write path {|id = "quiz"
run_id = "quiz"
package = "operator-quiz"

[binding]
language = "ko"
timezone = "Asia/Seoul"

[[binding.sources]]
source_id = "lesson"
kind = "lane_output"
installation_id = "lesson"
output_id = "scenes"
selection = "latest_completed"

[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public"]
|};
  check_refusal "an output of another installation is not read: the schema refuses the source" path
    "\"value/sources";
  write path {|id = "quiz"
run_id = "quiz"
package = "operator-quiz"

[binding]
language = "ko"
timezone = "Asia/Seoul"

[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public"]
|};
  check_refusal "a binding without sources = [] is refused" path
    "binding.sources requires an array of observation sources";
  (* Then each record grant (#52373). The schema asks a grant for source_id
     and kind only, so before the host read grants here a Board grant
     without visibilities was saved and refused only when its worker was
     attached. *)
  let grant fields = declaration ("timezone = \"Asia/Seoul\"\n\n[[binding.records]]\n" ^ fields) in
  grant "source_id = \"notes\"\nkind = \"board\"\n";
  check_refusal "a Board grant without visibilities is refused" path
    "binding.records: record grant fields mismatch (missing=[visibilities])";
  grant "source_id = \"wiki\"\nkind = \"wiki\"\npaths = [\"docs/\"]\n";
  check_refusal "a wiki grant with paths is refused" path
    "binding.records: record grant fields mismatch (unknown=[paths])";
  grant "source_id = \"board\"\nkind = \"wiki\"\n";
  check_refusal "a second grant under a granted source_id is refused" path
    "binding.records: records names the same source_id twice")

(* The operator quiz worker itself, read with the host's own decoders: the
   action schema the worker start checks, the observation packet, and the
   host request listing after a compose. The worker is the built
   masc-addon-worker that test/dune copies beside this executable. *)
let operator_quiz_worker_speaks_the_host_contract () = with_directory (fun _root packages directory ->
  (* One JSON-RPC message per line, so no literal here spans two lines. *)
  let binding = {|{"sources": [], "language": "ko", "timezone": "Asia/Seoul", |}
    ^ {|"records": [{"source_id": "board", "kind": "board", "visibilities": ["public"]}]}|} in
  let context = {|{"instance_id": "quiz-1", "incarnation": "quiz-1"}|} in
  let calls = [
    {|"initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}|};
    {|"tools/list", "params": {}|};
    Printf.sprintf {|"tools/call", "params": {"name": "lane_observe", "arguments": {"context": %s, "binding": %s, "sources": []}}|} context binding;
    Printf.sprintf {|"tools/call", "params": {"name": "lane_act", "arguments": {"context": %s, "request_id": "act-1", "action": {"kind": "compose", "questions": 2}}}|} context;
    {|"tools/call", "params": {"name": "lane_host_requests", "arguments": {}}|};
    {|"tools/call", "params": {"name": "lane_operator", "arguments": {"kind":"study_page","revision":"old","offset":0}}|}] in
  let input = String.concat "" (List.mapi (fun index call ->
    Printf.sprintf {|{"jsonrpc": "2.0", "id": %d, "method": %s}|} (index + 1) call ^ "\n") calls) in
  let state = Filename.concat directory "state" in
  let worker = Filename.concat (Filename.dirname Sys.executable_name) "masc-addon-worker" in
  let output, input_channel = Unix.open_process_args worker
    [|worker; "operator-quiz"; "--state-dir"; state|] in
  output_string input_channel input;
  close_out input_channel;
  let lines = In_channel.input_lines output in
  (match Unix.close_process (output, input_channel) with
   | Unix.WEXITED 0 -> ()
   | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail "the quiz worker did not exit cleanly");
  let result position = Yojson.Safe.Util.(List.nth lines position |> Yojson.Safe.from_string |> member "result") in
  let structured position = Yojson.Safe.Util.member "structuredContent" (result position) in
  let tools = Yojson.Safe.Util.(result 1 |> member "tools" |> to_list) in
  let tool name = List.find (fun tool -> Yojson.Safe.Util.(member "name" tool) = `String name) tools in
  let name = Lane_addon_types.operator_tool in
  let schema = Yojson.Safe.Util.member "inputSchema" (tool name) in
  ignore (unwrap (Lane_addon_action.validate_value_schema schema));
  let read extra = Lane_addon_action.validate_input ~name ~schema
      (`Assoc (["kind", `String "study_page"; "revision", `String "old"] @ extra)) in
  ignore (unwrap (read ["offset", `Int 0]));
  ignore (unwrap (read ["offset", `Int 3; "ask_id", `String "q"]));
  check bool "the private port refuses negative offsets" true (Result.is_error (read ["offset", `Int (-1)]));
  check bool "a missing snapshot never retires the worker" true
    (Yojson.Safe.Util.member "isError" (result 5) = `Bool false
     && Yojson.Safe.Util.member "kind" (structured 5) = `String "study_unavailable");
  let schema = Yojson.Safe.Util.member "inputSchema" (tool "lane_act") in
  ignore (unwrap (Lane_addon_action.validate_schema schema));
  (* Each kind is its own closed alternative, so the host refuses a member
     another kind uses before the worker sees the action. *)
  let send action = Lane_addon_action.validate ~schema ~name:"lane_act"
    (`Assoc [ "context", Yojson.Safe.from_string context; "request_id", `String "act-2";
              "action", Yojson.Safe.from_string action ]) in
  List.iter (fun (label, action) -> check bool label true (Result.is_ok (send action)))
    [ "a compose with a count", {|{"kind":"compose","questions":2}|};
      "quick questions on the past day", {|{"kind":"compose","questions":2,"mode":"quick","initial_window_hours":24}|};
      "review a miss", {|{"kind":"compose","questions":1,"mode":"review"}|};
      "a dispute with its three members", {|{"kind":"dispute","ask_id":"a","question_id":"q1","note":"n"}|};
      "an export alone", {|{"kind":"export"}|} ];
  List.iter (fun (label, action) -> check bool label true (Result.is_error (send action)))
    [ "a dispute that names questions",
      {|{"kind":"dispute","ask_id":"a","question_id":"q1","note":"n","questions":1}|};
      "a compose without a count", {|{"kind":"compose"}|};
      "unknown mode", {|{"kind":"compose","questions":1,"mode":"unknown"}|};
      "zero hours", {|{"kind":"compose","questions":1,"initial_window_hours":0}|};
      "a dispute without a note", {|{"kind":"dispute","ask_id":"a","question_id":"q1"}|} ];
  (* The shipped dispute row action is offered on the Dispute alternative of
     the schema this worker advertises, and leaves only the note. *)
  let manifest = Filename.concat (place_carried packages Lane_addon_carried.Operator_quiz) "lane.toml" in
  let package = unwrap (Lane_addon_manifest.load ~path:manifest |> Result.map_error Lane_addon_manifest.error_to_string) in
  (match package.action_tool, package.presentation.Lane_addon_presentation.actions with
   | Some tool_name, [ action ] ->
       (match Lane_addon_row_action.judge ~tool_name ~tool_schema:schema action with
        | Lane_addon_row_action.Offered
            { branch = Some 1; human = [ { Lane_addon_row_action.name = "note"; required = true } ] } -> ()
        | Lane_addon_row_action.(Offered _ | Refused _) ->
            fail "the dispute row action is offered on the Dispute alternative and leaves the note")
   | (Some _ | None), _ -> fail "the quiz declares one row action and its action tool");
  ignore (unwrap (Lane_addon_packet.decode (structured 2)));
  check string "compose is confirmed" "confirmed" Yojson.Safe.Util.(structured 3 |> member "status" |> to_string);
  (match unwrap (Lane_addon_host_request.listing_of_json (structured 4)) with
   (* No session has asked yet, so the first read starts at the time the
      quiz began, not at the start of the Board (#44537). *)
   | [Lane_addon_host_request.Read_records {source_id = "board"; start = Lane_addon_records.Since _; _}] -> ()
   | _ -> fail "the first request of a session reads the granted Board since the quiz began"))

(* The signal-triggers example names the carried package too; its worker is
   masc-addon-worker, looked up beside MASC. *)
let shipped_signal_triggers_package_and_catalog () = with_directory (fun root packages directory ->
  let path = Filename.concat directory "signal-triggers.toml" in
  write path (In_channel.with_open_bin (repo_file "docs/examples/lane-addons/signal-triggers.toml") In_channel.input_all);
  (match load_declaration ~path with
   | Ok _ -> fail "a signal-triggers package that is not installed was accepted"
   | Error message ->
       check bool "the refusal names the setup" true (contains message "masc carried-addon-setup writes it"));
  let folder = place_carried packages Lane_addon_carried.Signal_triggers in
  let declaration = load_declaration ~path |> unwrap in
  check string "signal-triggers package identity" "signal-triggers" declaration.package.id;
  check (list string) "the worker is masc-addon-worker" ["masc-addon-worker"; "signal-triggers"]
    declaration.package.command;
  check bool "looked up beside MASC" true (match declaration.package.execution with
    | Lane_addon_types.Host_process { command_lookup; _ } -> command_lookup = Lane_addon_types.Beside_masc
    | Lane_addon_types.Container _ -> false);
  check bool "signal-triggers is dynamic port package" true
    (Lane_webhook_config.is_dynamic_port_package declaration.package.id);
  check (option string) "signal-triggers send action" (Some "send") declaration.package.action_tool;
  check (list string) "signal-triggers declares all 22 transport outputs"
    [
      "audio_freq"; "bluetooth"; "call_poke"; "cron_pulse"; "fs_watch";
      "git_watch"; "http_poll"; "midi"; "mqtt"; "net_presence"; "osc";
      "port_knock"; "power_battery"; "process_watch"; "serial_uart";
      "sse"; "stdin_pipe"; "tcp"; "thunderbolt_usb"; "udp"; "unix";
      "websocket";
    ]
    (List.map fst declaration.package.outputs |> List.sort String.compare);
  check bool "the carried folder is signal-triggers-0.2.0-<digest>" true
    (String.starts_with ~prefix:"signal-triggers-0.2.0-" (Filename.basename folder));
  let catalog = Lane_addon_catalog.discover ~base_path:root ~root:packages ~load_package:(fun ~path ->
    Lane_addon_manifest.load ~path |> Result.map Lane_addon_catalog.metadata_of_package
    |> Result.map_error Lane_addon_manifest.error_to_string) |> unwrap in
  match catalog.entries with
  | [Lane_addon_catalog.Package {metadata;image;_}] ->
      check string "installed signal-triggers folder is discoverable" "signal-triggers" metadata.id;
      check bool "signal-triggers host process needs no image receipt" true (image=None)
  | _ -> fail "installed signal-triggers manifest must be the one catalog package")

(* The signal-triggers worker, read with the host's own checks: the action
   schema the worker start checks for the manifest's action tool
   (Lane_addon_worker_protocol), the arguments the host validates before it
   dispatches, the observation packet, and the result of a direct send. The
   worker is the built masc-addon-worker that test/dune copies beside this
   executable. *)
let signal_triggers_worker_speaks_the_host_contract () = with_directory (fun root packages _directory ->
  let manifest = Filename.concat (place_carried packages Lane_addon_carried.Signal_triggers) "lane.toml" in
  let package = unwrap (Lane_addon_manifest.load ~path:manifest |> Result.map_error Lane_addon_manifest.error_to_string) in
  let action_tool = match package.action_tool with
    | Some name -> name
    | None -> fail "the signal-triggers manifest names its action tool" in
  let send action =
    Lane_addon_action.arguments ~instance_id:"signal-hub" ~request_id:"send-1" ~action in
  let call name arguments =
    "tools/call", `Assoc [ "name", `String name; "arguments", arguments ] in
  let calls = [
    "initialize", `Assoc [ "protocolVersion", `String "2025-06-18"; "capabilities", `Assoc [];
                           "clientInfo", `Assoc [ "name", `String "t"; "version", `String "1" ] ];
    "tools/list", `Assoc [];
    call "lane_observe" (`Assoc [ "context", Lane_addon_action.context "signal-hub";
                                  "binding", `Assoc [ "sources", `List [] ]; "sources", `List [] ]);
    call action_tool (send (`Assoc [])) ] in
  (* One JSON-RPC message per line. *)
  let input = String.concat "" (List.mapi (fun index (meth, params) ->
    Yojson.Safe.to_string (`Assoc [ "jsonrpc", `String "2.0"; "id", `Int (index + 1);
                                    "method", `String meth; "params", params ]) ^ "\n") calls) in
  let worker = Filename.concat (Filename.dirname Sys.executable_name) "masc-addon-worker" in
  let output, input_channel = Unix.open_process_args worker [|worker; "signal-triggers"|] in
  output_string input_channel input;
  close_out input_channel;
  let lines = In_channel.input_lines output in
  (match Unix.close_process (output, input_channel) with
   | Unix.WEXITED 0 -> ()
   | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail "the signal-triggers worker did not exit cleanly");
  let result position = Yojson.Safe.Util.(List.nth lines position |> Yojson.Safe.from_string |> member "result") in
  let structured position = Yojson.Safe.Util.member "structuredContent" (result position) in
  let tools = Yojson.Safe.Util.(result 1 |> member "tools" |> to_list) in
  check (list string) "the worker advertises observe and the manifest's action tool"
    [ "lane_observe"; action_tool ]
    (List.map (fun tool -> Yojson.Safe.Util.(member "name" tool |> to_string)) tools);
  let schema = Yojson.Safe.Util.member "inputSchema"
      (List.find (fun tool -> Yojson.Safe.Util.(member "name" tool) = `String action_tool) tools) in
  ignore (unwrap (Lane_addon_action.validate_schema schema));
  ignore (unwrap (Lane_addon_action.validate ~schema ~name:action_tool (send (`Assoc []))));
  check bool "the host refuses an action with a member before dispatch" true
    (Result.is_error (Lane_addon_action.validate ~schema ~name:action_tool
       (send (`Assoc [ "destination", `String "udp://untrusted.example:9" ]))));
  ignore (unwrap (Lane_addon_packet.decode (structured 2)));
  let store = Lane_addon_store.create ~root:(Filename.concat root "store") in
  let sent = unwrap (Lane_addon_action.decode_result ~store (structured 3)) in
  check bool "a direct send fails before effect" true
    (sent.status = Lane_addon_action.Package_failed_before_effect))

let replacement_check_requires_declared_tools () = with_directory (fun _ packages _ ->
  let path = Filename.concat packages "lane.toml" in
  let load ~mode ~invocation tools =
    write path (package () ^ Printf.sprintf {|
[world.state]
mode = %S
[world.tools]
invocation = %S
export = ["status","send"]
replacement_check = {read="status", scope="channel", revision="version", tools=%s}
|} mode invocation tools);
    Lane_addon_manifest.load ~path in
  let persistent = load ~mode:"persistent" ~invocation:"host_context" in
  let installed = persistent {|["send"]|} |> Result.map_error Lane_addon_manifest.error_to_string
    |> function Ok p -> p | Error detail -> fail detail in
  check bool "check is part of the execution contract" false
    (Lane_addon_types.same_execution_package installed {installed with replacement_check=None});
  List.iter (fun result ->
    check bool "invalid replacement contract is refused" true (Result.is_error result))
    [persistent {|["other"]|};persistent {|["status"]|};persistent {|["send","send"]|};
     persistent "[]";persistent "[42]";
     load ~mode:"ephemeral" ~invocation:"host_context" {|["send"]|};
     load ~mode:"persistent" ~invocation:"direct" {|["send"]|}])

let read_tools_are_exported_tools () = with_directory (fun _ packages _ ->
  let path = Filename.concat packages "lane.toml" in
  let load line =
    write path (package () ^ Printf.sprintf {|
[world.tools]
export = ["status","send"]
%s
|} line);
    Lane_addon_manifest.load ~path in
  let loaded line = match load line with
    | Ok package -> package
    | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  let none = loaded "" and named = loaded {|read_tools = ["status"]|} in
  check bool "the package holds the file's list" true (named.read_tools = ["status"]);
  check bool "a named read is part of the execution contract" false
    (Lane_addon_types.same_execution_package none named);
  check bool "an empty list says what no list says" true
    (Lane_addon_types.same_execution_package none (loaded "read_tools = []"));
  List.iter (fun line -> check bool line true (Result.is_error (load line)))
    [{|read_tools = ["other"]|};{|read_tools = ["status","status"]|};
     {|read_tools = "status"|};"read_tools = [42]"])

let tool_callers_policy_is_declared_and_revisioned () = with_directory (fun _ packages _ ->
  let path = Filename.concat packages "lane.toml" in
  let load line =
    write path (package () ^ Printf.sprintf {|
[world.tools]
export = ["status"]
%s
|} line);
    Lane_addon_manifest.load ~path in
  let loaded line = match load line with
    | Ok package -> package
    | Error error -> fail (Lane_addon_manifest.error_to_string error) in
  let omitted = loaded "" and any_caller = loaded {|callers = "any"|}
  and keeper_only = loaded {|callers = "keeper"|}
  and with_mac_apps = loaded {|callers = "keeper_with_mac_apps"|} in
  check bool "default callers policy is Any_caller" true
    (omitted.tool_callers = Lane_addon_types.Any_caller);
  check bool "explicit any matches omitted revision" true
    (Lane_addon_types.same_execution_package omitted any_caller);
  check bool "omitted callers is absent from serialized package" true
    (Yojson.Safe.Util.member "tool_callers" (Lane_addon_types.package_to_json omitted) = `Null);
  check bool "keeper callers parses to Keeper_only" true
    (keeper_only.tool_callers = Lane_addon_types.Keeper_only);
  check bool "keeper callers changes execution revision" false
    (Lane_addon_types.same_execution_package omitted keeper_only);
  check bool "keeper callers serializes explicitly" true
    (Yojson.Safe.Util.member "tool_callers" (Lane_addon_types.package_to_json keeper_only)
     = `String "keeper");
  check bool "only the Keepers with Mac apps" true
    (with_mac_apps.tool_callers = Lane_addon_types.Keeper_with_mac_apps);
  check bool "a package that opens to every Keeper is another one" false
    (Lane_addon_types.same_execution_package with_mac_apps keeper_only);
  List.iter (fun line -> check bool line true (Result.is_error (load line)))
    [{|callers = "operator"|};{|callers = true|};{|callers = ["keeper"]|};"callers = 42"])

(* Both versions are valid at every instant. During replacement a reader
   may detect a change or read either whole version. Check stable reads at
   both ends independently, without making an assertion about scheduling. *)
let check_exchange ?(before="one") ?(after="two") left right read =
  let exchange () = Fs_compat.exchange_paths left right in
  check string "original package" before (unwrap (read ()));
  exchange ();
  check string "replacement package" after (unwrap (read ()));
  let running = Atomic.make true in
  let worker = Domain.spawn (fun () -> while Atomic.get running do exchange () done) in
  Fun.protect ~finally:(fun () -> Atomic.set running false; Domain.join worker)
    (fun () -> for _ = 1 to 100 do ignore (read ()) done);
  ignore (unwrap (read ()))

let output_file path tag =
  write path (Printf.sprintf {|{"type":"object","properties":{"%s":{"type":"string"}},"additionalProperties":false}|} tag)

let shared_package_refusal change () =
  with_directory (fun workspace packages directory ->
    let other = Filename.concat workspace "next" in
    let absent name = Unix.mkdir other 0o700; name, other in
    let replacing path contents = write other contents; path, other in
    let declare bytes = List.iter (fun id ->
      write (Filename.concat directory (id ^ ".toml")) (bytes id)) ["left"; "right"] in
    let original, replacement = match change with
      | (`Worker | `Installation) as carried ->
          let id = Lane_addon_carried.Webhook in
          let folder = place_carried packages id in
          declare (fun id -> Printf.sprintf
            "id=%S\nrun_id=\"run\"\npackage=\"webhook\"\n[binding]\nsources=[]\n" id);
          (match carried with
           | `Installation -> absent packages
           | `Worker -> replacing (Filename.concat folder (Lane_addon_carried.manifest_name id)) "wrong")
      | (`Selection | `Manifest | `Schema | `No_schema | `No_manifest | `Directory) as external_package ->
          let manifest = Filename.concat packages "lane.toml" in
          let nested = Filename.concat packages "schemas/current" in
          Fs_compat.mkdir_p nested;
          let schema = Filename.concat nested "plan.json" in
          write manifest (package () ^
            "\n[world]\nexact_protocol=1\n[world.exact_outputs.plan]\nschema=\"schemas/current/plan.json\"\n");
          output_file schema "result";
          declare (fun id -> declaration ~id ~extra:{|exact_outputs = ["plan"]|} msx_binding);
          (match external_package with
           | `Selection -> replacing manifest (package ())
           | `Manifest -> replacing manifest "unclosed = ["
           | `Schema -> replacing schema "{"
           | `Directory -> absent schema
           | `No_schema -> absent nested
           | `No_manifest -> absent packages) in
    check_exchange ~before:"accepted" ~after:"rejected" original replacement (fun () ->
      let s = Config.load ~packages ~workspace ~directory in
      if not s.complete then Error "changed inputs" else
      match s.declarations, s.issues with
      | [_; _], [] -> Ok "accepted"
      | [], [{kind = Invalid_declaration; _}; {kind = Invalid_declaration; _}] -> Ok "rejected"
      | _ -> fail "the same shared package produced incompatible deployment decisions"))

let output_tag (output : Lane_addon_types.exact_output) =
  match Yojson.Safe.Util.member "properties" output.schema with
  | `Assoc [field, _] -> field
  | _ -> fail "missing schema field"

let with_swapped_packages ?(nested = false) load = with_directory (fun root left right ->
  let place folder tag =
    let folder = if nested then (
      let child = Filename.concat folder "pkg" in Unix.mkdir child 0o700; child)
      else folder in
    write (Filename.concat folder "lane.toml")
      (package ~title:tag () ^
       "\n[world]\nexact_protocol=1\n[world.exact_outputs.sample]\nschema=\"sample.json\"\n");
    output_file (Filename.concat folder "sample.json") tag;
    write (Filename.concat folder "installation.toml")
      (Printf.sprintf "id=%S\nrun_id=\"game\"\nmanifest_path=\"lane.toml\"\n%s" tag msx_binding);
    folder
  in
  let packages = place left "one" in
  ignore (place right "two");
  check_exchange left right (fun () ->
    Result.map (fun (pkg : Lane_addon_types.package) ->
      match pkg.exact_outputs with
      | [output] -> check string "schema and manifest" pkg.title (output_tag output); pkg.title
      | _ -> fail "missing exact output") (load ~root ~packages)))

let manifest_and_schema_move_together () =
  List.iter (fun nested ->
    with_swapped_packages ~nested (fun ~root:_ ~packages ->
      Lane_addon_manifest.load ~path:(Filename.concat packages "lane.toml")
      |> Result.map_error Lane_addon_manifest.error_to_string)) [false; true]

let check_schema_group ?(alternate = false) ?(mixed = false) ?(linked_schema = false) ~linked ~indirect () = with_directory (fun _root packages _other ->
  let schemas = Filename.concat packages "schemas" in
  Unix.mkdir schemas 0o700;
  let group name tag =
    let slot = Filename.concat schemas name in
    let linked = linked && (not mixed || String.equal name "next") in
    let path = if linked then Filename.concat schemas tag else slot in
    Unix.mkdir path 0o700;
    List.iter (fun group ->
      let dir = Filename.concat path group in
      Unix.mkdir dir 0o700;
      let schema = Filename.concat dir "schema.json" in
      if linked_schema && linked then begin
        let physical = Filename.concat schemas (tag ^ "-" ^ group ^ ".json") in
        output_file physical tag;
        Unix.symlink physical schema
      end else output_file schema tag) ["x"; "y"];
    if linked then Unix.symlink tag slot;
    slot
  in
  let left = group "current" "one" and right = group "next" "two" in
  let output name =
    let slot =
      if alternate && Sys.file_exists (Filename.concat schemas "Current") then
        (if String.equal name "x" then "CURRENT" else "Current")
      else "current" in
    let raw = "schemas/" ^ slot ^ "/" ^ name ^ "/schema.json" in
    if not indirect then raw
    else (
      let leaf = name ^ ".json" in
      Unix.symlink raw (Filename.concat packages leaf);
      leaf)
  in
  let path = Filename.concat packages "lane.toml" in
  write path (package () ^ Printf.sprintf {|
[world]
exact_protocol = 1
[world.exact_outputs.x]
schema = %S
[world.exact_outputs.y]
schema = %S
|} (output "x") (output "y"));
  check_exchange left right (fun () ->
    Lane_addon_manifest.load ~path
    |> Result.map_error Lane_addon_manifest.error_to_string
    |> Result.map (fun (pkg : Lane_addon_types.package) ->
        match pkg.exact_outputs with
        | [x; y] ->
            let tag = output_tag x in
            check string "shared schema folder" tag (output_tag y);
            tag
        | _ -> fail "missing exact outputs")))

let declaration_moves_with_package () =
  List.iter (fun nested ->
    with_swapped_packages ~nested (fun ~root ~packages ->
      Config.load_file ~packages ~workspace:root ~path:(Filename.concat packages "installation.toml")
      |> Result.map (fun (d : Config.declaration) ->
          check string "declaration and manifest" d.id d.package.title;
          d.package))) [true; false]

(* The parent was physical when its name was resolved. Replace it with
   a link before looking up the child. Even a successful path-based
   readlink of the child would now describe the wrong directory. *)
let link_below_replaced_directory () = with_directory (fun _root packages _ ->
  let module Chain = Fs_compat_internal.Directory_descriptor in
  let packages = Unix.realpath packages in
  let make name contents =
    let dir = Filename.concat packages name in
    Unix.mkdir dir 0o700;
    let target = Filename.concat dir "file" in
    write target contents;
    Unix.symlink target (Filename.concat dir "leaf");
    dir, target in
  let dir, original = make "current" "one" in
  let second, replacement = make "second" "two" in
  let next = Filename.concat packages "next" in
  Unix.symlink second next;
  let leaf = Filename.concat dir "leaf" in
  let other_spelling = Filename.concat dir "LEAF" in
  let requested =
    if Sys.file_exists other_spelling
       && String.equal (Unix.realpath (Filename.concat dir "FILE")) original
    then other_spelling else leaf in
  let parents, target = Chain.read_alias ~resolved:original requested in
  (match target with
   | Chain.Link {name; destination} ->
       check string "stored leaf" "leaf" name;
       check string "original destination" original destination
   | Chain.Same_entry -> fail "a link was treated as an alternate spelling");
  check int "held directory" (Unix.stat dir).st_ino (List.assoc dir parents).st_ino;
  Fs_compat.exchange_paths dir next;
  check string "pathname now reaches the other link" replacement (Unix.readlink leaf);
  match Chain.read_alias ~resolved:original leaf with
  | _ -> fail "link lookup followed a replaced directory"
  | exception Unix.Unix_error ((Unix.ENOTDIR | Unix.ELOOP), _, _) -> ())

let alternate_package_spelling () = with_directory (fun _root packages declarations ->
  let module Chain = Fs_compat_internal.Directory_descriptor in
  let path = Filename.concat (Unix.realpath packages) in
  let original = path "quiz/lane.toml" in
  Unix.mkdir (path "quiz") 0o700;
  let manifest = package ~title:"original" () in
  write original manifest;
  Unix.symlink "quiz" (path "link");
  let read name expected =
    let observed, bytes = Lane_addon_package_files.read (path name) in
    check string name expected bytes;
    check bool "reusable" true (Lane_addon_package_files.current [observed]) in
  (* Ask the filesystem whether the other spelling is the same entry. *)
  let same = Sys.file_exists (path "quiz/Lane.toml") in
  if same then (
    read "Quiz/lane.toml" manifest;
    read "link/Lane.toml" manifest)
  else write (path "quiz/Lane.toml") (package ~title:"second" ());
  read "quiz/lane.toml" manifest;
  let declaration = Filename.concat declarations "installation.toml" in
  write declaration (Printf.sprintf
    "id=\"demo\"\nrun_id=\"game\"\noperator_authority=true\nmanifest_path=\"../packages/quiz/Lane.toml\"\n%s"
    msx_binding);
  let loaded = unwrap (load_declaration ~path:declaration) in
  check string "operator manifest" (if same then "original" else "second") loaded.package.title;
  let refused label ~resolved candidate =
    match Chain.read_alias ~resolved candidate with
    | _ -> fail label
    | exception Unix.Unix_error (Unix.EINVAL, _, _) -> () in
  write (path "quiz/other") manifest;
  refused "different file in the same parent" ~resolved:original (path "quiz/other");
  Unix.link original (path "lane.toml");
  refused "same inode in another parent" ~resolved:original (path "lane.toml"))

let renamed_alias_parent () = with_directory (fun root packages _ ->
  let module Files = Lane_addon_package_files in
  let root = Unix.realpath root and packages = Unix.realpath packages in
  let path name = Filename.concat packages name in
  write (path "x") "one";
  write (path "y") "two";
  Unix.symlink "y" (path "current");
  let first, _ = Files.read (path "x") in
  let old_link, _ = Files.read (path "current") in
  write (Filename.concat root "unrelated") "outside";
  check bool "another ancestor can change" true (Files.current [first; old_link]);
  Unix.rename (path "current") (path "Current");
  (* Distinguish directory versions even on a coarse clock. *)
  let previous = (Unix.stat packages).st_mtime in
  Unix.utimes packages previous (previous -. 1.);
  let link, _ = Files.read (path "Current") in
  check bool "each physical file still matches" true (Files.current [first] && Files.current [link]);
  check bool "one spelling changed between reads" false (Files.current [first; link]);
  check bool "read order does not matter" false (Files.current [link; first]);
  let fresh, _ = Files.read (path "x") in
  check bool "both under the new name" true (Files.current [link; fresh]))

let directory_left_by_dotdot () = with_directory (fun _root packages _ ->
  let path = Filename.concat packages "entry" in
  let slot = Filename.concat packages "current" in
  let original = Filename.concat packages "original" in
  Unix.mkdir slot 0o700;
  write (Filename.concat packages "value") "same file";
  Unix.symlink "current/../value" path;
  let file, bytes = Lane_addon_package_files.read path in
  check bool "stable before replacement" true (Lane_addon_package_files.current [file]);
  Unix.rename slot original;
  Unix.mkdir slot 0o700;
  let other, again = Lane_addon_package_files.read path in
  check string "the final file is unchanged" bytes again;
  check bool "replacement is independently valid" true (Lane_addon_package_files.current [other]);
  check bool "different directories were traversed" false
    (Lane_addon_package_files.current [file; other]))

let parent_of_link_target () = with_directory (fun _root packages directory ->
  let nested = Filename.concat packages "nested" in
  Unix.mkdir nested 0o700;
  Unix.symlink "../packages/nested" (Filename.concat directory "current");
  write (Filename.concat packages "file") "resolved";
  write (Filename.concat directory "file") "lexical";
  let path = Filename.concat directory "current/./../file" in
  let input, data = Lane_addon_package_files.read path in
  check string "parent reached after following the link" "resolved" data;
  check bool "a stable path is reusable" true (Lane_addon_package_files.current [input]);
  Unix.unlink (Filename.concat directory "current");
  Unix.symlink "other" (Filename.concat directory "current");
  Unix.mkdir (Filename.concat directory "other") 0o700;
  check bool "a different parent invalidates the read" false (Lane_addon_package_files.current [input]))

let observed_operator_path () = with_directory (fun root packages directory ->
  let path = Filename.concat directory "installation.toml" in
  let link = Filename.concat packages "current" in
  let first = Filename.concat packages "one.toml" in
  let second = Filename.concat packages "two.toml" in
  write first (package ~title:"one" ());
  write second (package ~title:"two" ());
  Unix.symlink "one.toml" link;
  let bytes = Printf.sprintf
    "id=\"demo\"\nrun_id=\"game\"\noperator_authority=true\nmanifest_path=\"../packages/current\"\n%s"
    msx_binding in
  write path bytes;
  let read () = unwrap (Config.load_file ~packages ~workspace:directory ~path) in
  let initial = read () in
  check string "operator path resolves" (Unix.realpath first) initial.manifest_path;
  check bool "a caller may still confine this operator" true
    (Result.is_error (Config.load_source ~packages ~manifest_scope:(Config.Within_workspace directory)
       ~source_path:path ~source_text:bytes));
  check string "stable spelling" initial.revision (read ()).revision;
  let observation = unwrap (Lane_addon_manifest.observe ~path:link
      |> Result.map_error Lane_addon_manifest.error_to_string) in
  Unix.unlink link;
  Unix.symlink "two.toml" link;
  check bool "a retargeted link invalidates the original" false
    (Lane_addon_package_files.current observation.files);
  let next = read () in
  check string "new operator target" "two" next.package.title;
  check string "new canonical path" (Unix.realpath second) next.manifest_path;
  let confined = unwrap (Config.load_file ~packages ~workspace:root ~path) in
  check string "canonical revision" next.revision confined.revision)

let add_sibling parent =
  let previous = (Unix.stat parent).st_mtime in
  write (Filename.concat parent "sibling") "";
  (* Ensure a distinct timestamp on filesystems with coarse clocks too. *)
  Unix.utimes parent previous (previous -. 1.)

let cached_installation_before_linked_source () = with_directory (fun root physical sources ->
  let data = Filename.concat root "data" in
  let host = Filename.concat data "masc" in
  let packages = Filename.concat host "packages" and lanes = Filename.concat data "lanes" in
  Unix.mkdir data 0o700;
  Unix.mkdir host 0o700;
  Unix.symlink physical packages;
  Unix.symlink sources lanes;
  let module C = Lane_addon_carried in
  let id = C.Candle_appraiser in
  ignore (place_carried physical id);
  let path = Filename.concat lanes "appraiser.toml" in
  write path "id=\"appraiser\"\nrun_id=\"memory\"\npackage=\"candle-appraiser\"\n[binding]\nsources=[]\n";
  ignore (C.installed_manifest ~packages id |> Result.map_error (C.installation_error_to_string id) |> unwrap);
  (* The installation saw data/ on the way to masc/packages. Only the
     declaration uses a link immediately inside data/. *)
  add_sibling data;
  let check_again () =
    let found = unwrap (Config.load_file ~packages ~workspace:root ~path) in
    check string "installed package through independent links" (C.name id) found.package.id in
  check_again ();
  check_again ())

let cached_before_alias ~inventory () = with_directory (fun root packages directory ->
  let declare id folder =
    let path = Filename.concat directory (id ^ ".toml") in
    write path (Printf.sprintf "id=%S\nrun_id=%S\nmanifest_path=%S\n%s" id id
      ("../packages/" ^ folder ^ "/lane.toml") msx_binding);
    path in
  let make name =
    let folder = Filename.concat packages name in
    Unix.mkdir folder 0o700;
    write (Filename.concat folder "lane.toml") (package ~title:name ()) in
  make "one";
  make "two";
  let read path = unwrap (Config.load_file ~packages ~workspace:root ~path) in
  let first = declare "first" "one" in
  let held = read first in
  let folder = if inventory then "two" else "one" in
  Unix.symlink folder (Filename.concat packages "current");
  let previous = (Unix.stat packages).st_mtime in
  Unix.utimes packages previous (previous -. 1.);
  let second = declare "second" "current" in
  check bool "a standalone read can reuse the original declaration" true (read first == held);
  let check_again () =
    if inventory then (
      let snapshot = Config.load ~packages ~workspace:root ~directory in
      check bool "both declarations can be reconciled" true snapshot.complete;
      check int "no transient refusal" 0 (List.length snapshot.issues);
      check (list string) "old physical name and new alias" ["one"; "two"]
        (List.map (fun (d : Config.declaration) -> d.package.title) snapshot.declarations))
    else check string "new alias can use the same manifest" folder (read second).package.title in
  check_again ();
  check_again ();
  (* Keep both ephemeron keys alive to test actual cache reuse. *)
  check string "previous value" "one" (Sys.opaque_identity held).package.title;
  ignore (Sys.opaque_identity first))

let cached_package_under_new_parent () = with_directory (fun root packages _ ->
  let live = Filename.concat packages "live" and old = Filename.concat packages "old" in
  let tree path = Filename.concat path "tree" in
  let pkg = Filename.concat (tree live) "pkg" in
  Fs_compat.mkdir_p pkg;
  write (Filename.concat pkg "lane.toml") (package ~title:"same" ());
  let config = Filename.concat live "config" in
  let path = Filename.concat config "installation.toml" in
  let declare id =
    Unix.mkdir config 0o700;
    write path (Printf.sprintf
      "id=%S\nrun_id=\"game\"\nmanifest_path=\"../tree/pkg/lane.toml\"\n%s" id msx_binding)
  in
  let read () = (unwrap (Config.load_file ~packages ~workspace:root ~path)).id in
  declare "old";
  check string "first deployment" "old" (read ());
  Unix.rename live old;
  Unix.mkdir live 0o700;
  Unix.rename (tree old) (tree live);
  declare "current";
  check string "reused package under a new parent" "current" (read ());
  check string "stable after reloading" "current" (read ()))

let cached_deployment_rechecks_workspace () =
  with_directory (fun root packages directory ->
    let workspace = Filename.concat root "workspace" in
    let path = Filename.concat directory "lane.toml" in
    let manifest = install_package packages in
    write path (declaration msx_binding);
    Unix.symlink root workspace;
    let read () = Config.load ~packages ~workspace ~directory in
    let one () = Config.load_file ~packages ~workspace ~path in
    let first = only_declaration (read ()) in
    check string "same revision through the editor" first.revision (unwrap (one ())).revision;
    Unix.unlink workspace;
    Unix.symlink directory workspace;
    check bool "the editor observes narrower scope" true (Result.is_error (one ()));
    let limited = read () in
    check bool "the directory cannot keep the previous approval" true
      (limited.complete && limited.declarations = [] && List.length limited.issues = 1);
    Unix.unlink workspace;
    Unix.symlink root workspace;
    check string "restored owner" first.revision (only_declaration (read ())).revision;
    write manifest (package ~title:"Updated" ());
    check string "changed manifest" "Updated" (only_declaration (read ())).package.title;
    let other = Filename.concat directory "new.toml" in
    write other (declaration ~id:"other" msx_binding);
    check int "an added deployment invalidates an otherwise identical snapshot" 2
      (List.length (read ()).declarations);
    Unix.unlink path;
    check string "a removed declaration cannot be retained" "other" (only_declaration (read ())).id)

let search_only_parent () = with_directory (fun root packages _ ->
  let path = Filename.concat packages "lane.toml" in
  write path (package ());
  Unix.chmod root 0o111;
  Fun.protect ~finally:(fun () -> Unix.chmod root 0o700) (fun () ->
    ignore (unwrap (Lane_addon_manifest.load ~path
      |> Result.map_error Lane_addon_manifest.error_to_string))))

let () = run "Lane Add-on declarative composition"
  ["configuration",
    [test_case "a replacement cannot lose a shared installation" `Quick replaced_configuration_directory;
     test_case "cached approval follows the deployment root" `Quick cached_deployment_rechecks_workspace;
     test_case "shared installation appears" `Quick (shared_package_refusal `Installation);
     test_case "shared worker is repaired" `Quick (shared_package_refusal `Worker);
     test_case "nested schema replaces a directory" `Quick (shared_package_refusal `Directory);
     test_case "shared nested schema appears" `Quick (shared_package_refusal `No_schema);
     test_case "shared manifest appears" `Quick (shared_package_refusal `No_manifest);
     test_case "shared selection changes" `Quick (shared_package_refusal `Selection);
     test_case "shared manifest becomes invalid" `Quick (shared_package_refusal `Manifest);
     test_case "shared schema becomes invalid" `Quick (shared_package_refusal `Schema);
     test_case "missing child of an unavailable root" `Quick missing_below_a_link;
     test_case "broken directory link is not empty" `Quick broken_directory_link_is_not_empty;
     test_case "indirect link and folder cannot share a name" `Quick
       (check_schema_group ~linked:true ~mixed:true ~indirect:true);
     test_case "unreadable worker prevents deletion" `Quick unreadable_worker_defers_reconciliation;
     test_case "a child link cannot hide a shared folder change" `Quick
       (check_schema_group ~linked:true ~mixed:true ~linked_schema:true ~indirect:false);
     test_case "alternate spellings share the same directory or link" `Quick
       (check_schema_group ~linked:true ~mixed:true ~alternate:true ~indirect:true);
     test_case "a shared name cannot be a folder and a link" `Quick
       (check_schema_group ~linked:true ~mixed:true ~indirect:false);
     test_case "two incomplete workers cannot form one installation" `Quick two_incomplete_workers_never_make_one_package;
     test_case "cached manifest before a new alias" `Quick (cached_before_alias ~inventory:false);
     test_case "cached declaration before a new alias" `Quick (cached_before_alias ~inventory:true);
     test_case "cached installation before a linked source" `Quick cached_installation_before_linked_source;
     test_case "cached package moves under a new parent" `Quick cached_package_under_new_parent;
     test_case "declaration agrees with package after replacement" `Quick declaration_moves_with_package;
     test_case "a link cannot replace its previously resolved parent" `Quick link_below_replaced_directory;
     test_case "alternate package spelling is decided by the filesystem" `Quick alternate_package_spelling;
     test_case "shared parent changes spelling between inputs" `Quick renamed_alias_parent;
     test_case "a directory left by .. is still an input" `Quick directory_left_by_dotdot;
     test_case "dot components follow the link target" `Quick parent_of_link_target;
     test_case "operator path changes retain the caller's scope" `Quick observed_operator_path;
     test_case "schemas agree on their shared folder" `Quick (check_schema_group ~linked:false ~indirect:false);
     test_case "schemas agree on a shared link" `Quick (check_schema_group ~linked:true ~indirect:false);
     test_case "separate links agree on a shared link" `Quick (check_schema_group ~linked:true ~indirect:true);
     test_case "reading does not require listing every parent" `Quick search_only_parent;
     test_case "a schema belongs to the observed package" `Quick manifest_and_schema_move_together;
     test_case "replacement checks require compatible declared tools" `Quick replacement_check_requires_declared_tools;
     test_case "a named read is an exported tool" `Quick read_tools_are_exported_tools;
     test_case "tool callers policy is declared and revisioned" `Quick tool_callers_policy_is_declared_and_revisioned;
     test_case "webhook declaration requires the plugin's actual named Patchbay jack" `Quick webhook_connections_name_real_jacks;
     test_case "webhook package installs through normal declaration and catalog" `Quick shipped_webhook_package_and_catalog;
     test_case "a manifest stands for its carried package" `Quick a_manifest_stands_for_its_carried_package;
     test_case "camera example names the carried package" `Quick shipped_camera_package;
     test_case "a declaration gives arguments" `Quick declared_arguments;
     test_case "VST Phrase resolves a required snapshot path" `Quick shipped_vst_phrase_package;
     test_case "theme studio accepts only a private installation with no grants" `Quick shipped_theme_studio_package;
     test_case "operator quiz example names the carried package" `Quick shipped_operator_quiz_package;
     test_case "signal-triggers package installs through normal declaration and catalog" `Quick shipped_signal_triggers_package_and_catalog;
     test_case "the signal-triggers worker speaks the host contract" `Quick signal_triggers_worker_speaks_the_host_contract;
     test_case "Ego installation Space is typed before publication and revisioned" `Quick ego_installation_space_is_validated_and_revisioned;
     test_case "UI category is strict metadata outside worker identity" `Quick ui_category_is_strict_display_metadata;
     test_case "exact in-flight count is read and stays outside worker identity" `Quick exact_in_flight_count_is_outside_worker_identity;
     test_case "browser service is explicit and names only supported capabilities" `Quick browser_service_is_explicit;
      test_case "native execution declares no container isolation" `Quick native_execution_has_no_container_claims;
      test_case "runtime resources name only enforceable limits" `Quick runtime_selects_enforceable_resources;
     test_case "persistent state is explicit and revisioned" `Quick persistent_state_is_explicit_and_revisioned;
     test_case "tool exports are explicit and revisioned" `Quick tool_exports_are_explicit_and_revisioned;
     test_case "alternative probes do not observe tool calls" `Quick alternative_probes_do_not_observe_tool_calls;
     test_case "model access is explicit and changes configuration identity" `Quick model_access_is_explicit_and_revisioned;
     test_case "tool hooks are selectable per installation and revisioned" `Quick tool_hooks_are_selected_and_revisioned;
     test_case "exact outputs are package schemas in the configuration identity" `Quick exact_outputs_are_package_schemas;
     test_case "operator asks are a package declaration" `Quick operator_asks_are_a_package_declaration;
     test_case "host request pages are a package declaration" `Quick host_request_pages_are_a_package_declaration;
     test_case "exact protocol is the one this server speaks" `Quick exact_protocol_is_the_one_this_server_speaks;
     test_case "carried packages are complete manifests" `Quick carried_packages_are_complete_manifests;
     test_case "package and image identities retain their recorded encoding" `Quick carried_digest_format;
     test_case "a changed byte names another carried folder" `Quick a_changed_byte_names_another_folder;
     test_case "a declaration names a carried package" `Quick a_declaration_names_a_carried_package;
     test_case "a declaration names a carried host package" `Quick a_declaration_names_a_carried_host_package;
     test_case "exact outputs are selectable independently from tool hooks" `Quick exact_outputs_are_selected_independently;
     test_case "the shipped DOS world declares an enforceable binding contract" `Quick shipped_dos_world_declares_its_binding_contract;
     test_case "a persistent host process receives its state directory as one argument" `Quick native_persistent_state_is_a_declared_argument;
     test_case "a worker receives its reply limit as an argument" `Quick a_worker_receives_its_reply_limit_as_an_argument;
     test_case "review join takes one complete register" `Quick review_join_takes_one_register;
     test_case "the DOS and MSX host manifests differ only in execution and state argument" `Quick machine_host_manifests_differ_only_in_execution_and_state_argument;
     test_case "the operator quiz binding contract" `Quick operator_quiz_binding_contract;
     test_case "the operator quiz worker speaks the host contract" `Quick operator_quiz_worker_speaks_the_host_contract;
     test_case "refresh suppression is an explicit package contract" `Quick refresh_policy_is_explicit;
     test_case "a browser document source names its browser installation" `Quick browser_document_names_its_browser_installation;
     test_case "package interface validates bindings before installation" `Quick package_interface;
     test_case "a binding can name the host clock its worker uses" `Quick binding_clock_format;
     test_case "output ports have exact selections and semantic revisions" `Quick output_ports_are_typed_and_revisioned;
     test_case "relative package and source preserve typed bindings" `Quick relative_package_and_source;
     test_case "comments, rename and key order preserve identity" `Quick comments_rename_and_key_order;
     test_case "meaningful configuration and package changes alter revision" `Quick meaningful_changes;
     test_case "invalid values remain errors" `Quick reject_invalid_values;
     test_case "optional and nested constraints are readable at declaration" `Quick
       invalid_bounds_refused_at_declaration;
     test_case "hook preparation checks property descriptions" `Quick
       invalid_property_descriptions_refused_before_admission;
     test_case "prepared hooks enforce nested branches and siblings" `Quick
       prepared_hooks_check_nested_alternatives_and_siblings;
     test_case "union schema messages name constraints, not values" `Quick union_schema_messages_name_constraints_not_values;
     test_case "resources are checked where they are read" `Quick resources_are_checked_where_they_are_read;
     test_case "malformed files retain membership and identity" `Quick invalid_files_remain_visible;
     test_case "duplicate identities do not elect a winner" `Quick duplicates_have_no_winner;
     test_case "missing and unreadable configuration are distinct" `Quick directory_and_read_failures]]
