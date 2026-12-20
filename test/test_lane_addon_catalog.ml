(** Real manifest loader integration, and the engine's image answers kept on
    the rows and on the wire; no engine, image inspection or worker startup. *)
open Alcotest
module Catalog = Masc.Lane_addon_catalog
let ok = function Ok value -> value | Error message -> fail message
let load_package ~path = Masc.Lane_addon_manifest.load ~path
  |> Result.map_error Masc.Lane_addon_manifest.error_to_string
  |> Result.map (fun (package : Masc.Lane_addon_types.package) -> Catalog.{id=package.id;title=package.title;
      revision=package.revision;description=package.presentation.description;ui_category=package.ui_category})
let manifest = {|id = "independent-package"
revision = "revision-2"
title = "A manifest-defined title"
image = "fixture/image"
command = ["observer"]
contributions = ["observe"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|}
let write path text = Out_channel.with_open_bin path (fun c -> output_string c text)
let rec rm_rf path =
  if Sys.file_exists path then
    if (Unix.lstat path).Unix.st_kind = Unix.S_DIR then begin
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path
    end else Sys.remove path
let names catalog = List.map (function
  | Catalog.Package {metadata; _} -> "package " ^ metadata.Catalog.id
  | Catalog.Issue {path; _} -> "issue " ^ Filename.basename (Filename.dirname path)) catalog.Catalog.entries
let map_package_entries value = function
  | `Assoc (("kind",`String "package")::_ as fields) -> `Assoc (value fields)
  | entry -> entry
let set_category value fields = ("ui_category",value)::List.remove_assoc "ui_category" fields
let add_category value fields = ("ui_category",value)::fields
let with_entries fn json = match json with
  | `Assoc fields -> `Assoc (List.map (function
      | "entries",`List entries -> "entries",`List (List.map fn entries)
      | field -> field) fields)
  | _ -> fail "catalog did not encode an object"
let yojson = testable (fun ppf value -> Format.pp_print_string ppf (Yojson.Safe.to_string value)) ( = )
(* The engine's answers about pinned images are recorded by position, one per
   package row, and travel on the wire as the reason a reader sees before
   Attach (#57273). No engine runs here: the answers are the test's own. *)
let images () =
  let base = Filename.temp_file "masc-catalog-images-" "" in
  Sys.remove base; Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () ->
    let root = Filename.concat base "packages" in
    Unix.mkdir root 0o700;
    List.iter (fun name ->
      let folder = Filename.concat root name in
      Unix.mkdir folder 0o700;
      write (Filename.concat folder "lane.toml") manifest) ["pinned"; "host"];
    let broken = Filename.concat root "broken" in
    Unix.mkdir broken 0o700;
    write (Filename.concat broken "lane.toml") "id = [";
    let catalog = Catalog.discover ~base_path:base ~root ~load_package |> ok in
    let answers value = List.filter_map (function
      | Catalog.Package {image; _} -> Some image
      | Catalog.Issue _ -> None) value.Catalog.entries in
    check bool "discovery reads manifests only and asks no engine" true (answers catalog = [None; None]);
    let reason = "Add-on Docker image inspect failed: exit 1: Error response from daemon: No such image: sha256:387013b9…" in
    let recorded = Catalog.record_images [Some (Catalog.Image_unverified reason); None] catalog in
    check bool "answers stay on the package rows in order, one per package row" true
      (answers recorded = [Some (Catalog.Image_unverified reason); None]);
    check bool "issue rows keep their place between the answered rows" true (names recorded = names catalog);
    check bool "record_images refuses an answer count that is not the package row count" true
      (try ignore (Catalog.record_images [Some Catalog.Image_available] catalog); false with Invalid_argument _ -> true);
    let package_images json = match json with
      | `Assoc fields -> (match List.assoc_opt "entries" fields with
          | Some (`List entries) -> List.filter_map (function
              | `Assoc (("kind",`String "package")::_ as fields) -> Some (List.assoc_opt "image" fields)
              | _ -> None) entries
          | _ -> fail "entries")
      | _ -> fail "catalog did not encode an object" in
    let encoded = Catalog.to_json recorded in
    check (list (option yojson)) "the wire carries a missing image's reason and nothing for a row nobody asked about"
      [Some (`Assoc ["state",`String "unverified";"detail",`String reason]); None] (package_images encoded);
    check (list (option yojson)) "a confirmed image is one state field"
      [Some (`Assoc ["state",`String "available"]); Some (`Assoc ["state",`String "available"])]
      (package_images (Catalog.to_json (Catalog.record_images [Some Catalog.Image_available; Some Catalog.Image_available] catalog)));
    check bool "the codec preserves the answers" true (Catalog.of_json encoded |> ok = recorded);
    let set_image value fields = ("image",value) :: List.remove_assoc "image" fields in
    let broken_image value = Catalog.of_json (with_entries (map_package_entries (set_image value)) encoded) in
    check bool "an unknown image state is refused" true (Result.is_error (broken_image (`Assoc ["state",`String "maybe"])));
    check bool "an unverified image without its reason is refused" true
      (Result.is_error (broken_image (`Assoc ["state",`String "unverified"])));
    check bool "an image that is not an object is refused" true (Result.is_error (broken_image (`String "available")));
    check bool "a duplicate image is refused" true
      (Result.is_error (Catalog.of_json (with_entries (map_package_entries (fun fields ->
        ("image",`Assoc ["state",`String "available"]) :: set_image (`Assoc ["state",`String "available"]) fields)) encoded)));
    check bool "a catalog written before the engine was asked still decodes to the same rows" true
      (Catalog.of_json (with_entries (map_package_entries (fun fields -> List.remove_assoc "image" fields)) encoded) |> ok = catalog))
let real_manifests () =
  let base = Filename.temp_file "masc-manifest-catalog-" "" in
  Sys.remove base; Unix.mkdir base 0o700;
  let outside = Filename.temp_file "masc-manifest-outside-" "" in
  Sys.remove outside; Unix.mkdir outside 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base; rm_rf outside) (fun () ->
    let root = Filename.concat base "packages" in
    Unix.mkdir root 0o700;
    (* The workspace root carries its own folder and manifest; neither may appear. *)
    Unix.mkdir (Filename.concat base "workspace-notes") 0o700;
    write (Filename.concat base "lane.toml") manifest;
    let package = Filename.concat root "independent-package" in
    Unix.mkdir package 0o700;
    let path = Filename.concat package "lane.toml" in
    write path ("ui_category = \"analysis\"\n" ^ manifest);
    (* A sibling without a manifest and a plain file are not packages. *)
    Unix.mkdir (Filename.concat root "notes") 0o700;
    write (Filename.concat root "README.md") "not a package";
    (* A refused manifest is an issue row grouped beside the packages. *)
    let broken = Filename.concat root "broken" in
    Unix.mkdir broken 0o700;
    write (Filename.concat broken "lane.toml") "id = [";
    (* A manifest that resolves outside the workspace is refused, not listed. *)
    write (Filename.concat outside "lane.toml") manifest;
    Unix.symlink outside (Filename.concat root "outside-link");
    let read () = Catalog.discover ~base_path:base ~root ~load_package |> ok in
    let original = read () in
    let resolved = Unix.realpath root in
    check string "catalog root is the packages folder" resolved original.Catalog.root;
    check (list string) "only packages and refused manifests are rows, packages first"
      ["package independent-package"; "issue broken"; "issue outside-link"] (names original);
    check bool "no row points at the workspace root" true
      (List.for_all (function
        | Catalog.Package {manifest_path; _} -> Filename.dirname (Filename.dirname manifest_path) = resolved
        | Catalog.Issue {path; _} -> Filename.dirname (Filename.dirname path) = resolved) original.Catalog.entries);
    (match original.Catalog.entries with
     | [Catalog.Package {metadata; _}; Catalog.Issue {path=broken_path; _}; Catalog.Issue {path=outside_path; message}] ->
         check string "refused manifest keeps its path" (Filename.concat resolved "broken/lane.toml") broken_path;
         check string "outside manifest path stays on the link" (Filename.concat resolved "outside-link/lane.toml") outside_path;
         check bool "outside manifest is refused with a reason" true (message = "Manifest points outside the packages folder");
         check string "title comes from manifest" "A manifest-defined title" metadata.title;
         check string "revision comes from manifest" "revision-2" metadata.revision;
         check string "id comes from manifest" "independent-package" metadata.id;
         check bool "current category comes from the actual manifest" true
           (metadata.ui_category=Some Masc.Lane_addon_category.Analysis)
     | _ -> fail "valid manifest did not become a selectable package");
    check bool "catalog codec preserves typed category and original metadata" true
      (Catalog.of_json (Catalog.to_json original) |> ok = original);
    let changed value = with_entries (map_package_entries (set_category value)) (Catalog.to_json original) in
    List.iter (fun value -> check bool "invalid declared catalog category is not unclassified" true
      (Result.is_error (Catalog.of_json (changed value))))
      [`String "unsupported";`String "";`Null;`Bool true;`List [`String "analysis"]];
    check bool "duplicate declared catalog category is refused" true
      (Result.is_error (Catalog.of_json (with_entries (map_package_entries (add_category (`String "browser"))) (Catalog.to_json original))));
    check bool "a package row without its id is refused" true
      (Result.is_error (Catalog.of_json (with_entries (map_package_entries List.(fun entry -> remove_assoc "id" entry)) (Catalog.to_json original))));
    check bool "a folder row is no longer a catalog entry" true
      (Result.is_error (Catalog.of_json (`Assoc ["root",`String root;
        "entries",`List [`Assoc ["kind",`String "folder";"path",`String "/"]]])));
    write path ("ui_category = \"voice_media\"\n" ^ manifest);
    (match (read ()).Catalog.entries with
     | [Catalog.Package {metadata; _}; Catalog.Issue _; Catalog.Issue _] -> check bool "catalog observes a category edit without starting a worker" true
         (metadata.ui_category=Some Masc.Lane_addon_category.Voice_and_media)
     | _ -> fail "updated category disappeared from catalog");
    write path ("ui_category = \"unsupported\"\n" ^ manifest);
    check bool "unsupported manifest category remains a visible package issue" true
      (match (read ()).Catalog.entries with
       | [Catalog.Issue _; Catalog.Issue _; Catalog.Issue _] -> true | _ -> false);
    write path manifest;
    (match (read ()).Catalog.entries with
     | [Catalog.Package {metadata; _}; Catalog.Issue _; Catalog.Issue _] -> check bool "omitted category alone means unclassified" true
         (metadata.ui_category=None)
     | _ -> fail "unclassified manifest disappeared from catalog");
    write path "id = [";
    check bool "malformed manifest becomes an explicit issue" true (match (read ()).Catalog.entries with
      | [Catalog.Issue _; Catalog.Issue _; Catalog.Issue _] -> true | _ -> false);
    check bool "a workspace without a packages folder has an empty catalog" true
      (match (Catalog.discover ~base_path:base ~root:(Filename.concat base "none") ~load_package |> ok).Catalog.entries with
       | [] -> true | _ -> false);
    check bool "a packages folder outside the workspace is refused" true
      (Result.is_error (Catalog.discover ~base_path:base ~root:outside ~load_package)))
let hidden_host_manifest_and_duplicates () =
  let base = Filename.temp_file "masc-catalog-host-" "" in
  Sys.remove base; Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () ->
    let root = Filename.concat base "packages" in
    Unix.mkdir root 0o700;
    (* Hidden staging/OS entries are skipped whether files or dirs with manifests. *)
    write (Filename.concat root ".DS_Store") "ignored";
    List.iter (fun (name, body) ->
      let folder = Filename.concat root name in
      Unix.mkdir folder 0o700;
      write (Filename.concat folder "lane.toml") body)
      [".radio.published", manifest; ".radio.previous", "id = ["; ".camera.published", manifest];
    (* Host-only packages carry lane.host.toml when lane.toml is absent. *)
    let host_only = Filename.concat root "dos-machine-host-0.2.8" in
    Unix.mkdir host_only 0o700;
    write (Filename.concat host_only "lane.host.toml") manifest;
    let broken_host = Filename.concat root "msx-broken" in
    Unix.mkdir broken_host 0o700;
    write (Filename.concat broken_host "lane.host.toml") "id = [";
    (* When both exist, lane.toml wins and is not masked by lane.host.toml. *)
    let both_broken = Filename.concat root "both-broken" in
    Unix.mkdir both_broken 0o700;
    write (Filename.concat both_broken "lane.toml") "id = [";
    write (Filename.concat both_broken "lane.host.toml") manifest;
    (* Distinct version directories sharing the same package id stay ordered and addressable. *)
    let v1 = Filename.concat root "independent-0.1.0" in
    let v2 = Filename.concat root "independent-0.2.0" in
    Unix.mkdir v1 0o700; Unix.mkdir v2 0o700;
    write (Filename.concat v1 "lane.toml") manifest;
    write (Filename.concat v2 "lane.toml") manifest;
    let catalog = Catalog.discover ~base_path:base ~root ~load_package |> ok in
    let resolved = Unix.realpath root in
    check (list string) "hidden entries skipped, host manifests discovered, issues grouped after packages"
      ["package independent-package"; "package independent-package"; "package independent-package";
       "issue both-broken"; "issue msx-broken"] (names catalog);
    let package_paths = List.filter_map (function
      | Catalog.Package {manifest_path; _} -> Some manifest_path
      | Catalog.Issue _ -> None) catalog.Catalog.entries in
    check (list string) "package rows stay in sorted folder order with exact manifest paths"
      [Filename.concat resolved "dos-machine-host-0.2.8/lane.host.toml";
       Filename.concat resolved "independent-0.1.0/lane.toml";
       Filename.concat resolved "independent-0.2.0/lane.toml"] package_paths;
    let issue_paths = List.filter_map (function
      | Catalog.Package _ -> None
      | Catalog.Issue {path; _} -> Some path) catalog.Catalog.entries in
    check (list string) "lane.toml failure is not masked by lane.host.toml"
      [Filename.concat resolved "both-broken/lane.toml";
       Filename.concat resolved "msx-broken/lane.host.toml"] issue_paths)
let () = run "Package catalog manifest integration" ["manifest",[
  test_case "real parser controls selectable metadata" `Quick real_manifests;
  test_case "hidden dot-entries skipped, lane.host.toml discovered, duplicate ids ordered" `Quick
    hidden_host_manifest_and_duplicates];
  "images",[
  test_case "engine answers stay on the package rows and travel as the reason on the wire" `Quick images]]
