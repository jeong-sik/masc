(** Real manifest loader integration; no image inspection or worker startup. *)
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
    write ("ui_category = \"analysis\"\n" ^ manifest) path;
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
     | [Catalog.Package package; Catalog.Issue {path=broken_path; _}; Catalog.Issue {path=outside_path; message}] ->
         check string "refused manifest keeps its path" (Filename.concat resolved "broken/lane.toml") broken_path;
         check string "outside manifest path stays on the link" (Filename.concat resolved "outside-link/lane.toml") outside_path;
         check bool "outside manifest is refused with a reason" true (message = "Manifest points outside the workspace");
         check string "title comes from manifest" "A manifest-defined title" package.Catalog.metadata.Catalog.title;
         check string "revision comes from manifest" "revision-2" package.Catalog.metadata.Catalog.revision;
         check string "id comes from manifest" "independent-package" package.Catalog.metadata.Catalog.id;
         check bool "current category comes from the actual manifest" true
           (package.Catalog.metadata.Catalog.ui_category=Some Masc.Lane_addon_category.Analysis)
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
    write ("ui_category = \"voice_media\"\n" ^ manifest) path;
    (match (read ()).Catalog.entries with
     | [Catalog.Package package; Catalog.Issue _; Catalog.Issue _] -> check bool "catalog observes a category edit without starting a worker" true
         (package.Catalog.metadata.Catalog.ui_category=Some Masc.Lane_addon_category.Voice_and_media)
     | _ -> fail "updated category disappeared from catalog");
    write ("ui_category = \"unsupported\"\n" ^ manifest) path;
    check bool "unsupported manifest category remains a visible package issue" true
      (match (read ()).Catalog.entries with
       | [Catalog.Issue _; Catalog.Issue _; Catalog.Issue _] -> true | _ -> false);
    write manifest path;
    (match (read ()).Catalog.entries with
     | [Catalog.Package package; Catalog.Issue _; Catalog.Issue _] -> check bool "omitted category alone means unclassified" true
         (package.Catalog.metadata.Catalog.ui_category=None)
     | _ -> fail "unclassified manifest disappeared from catalog");
    write "id = [" path;
    check bool "malformed manifest becomes an explicit issue" true (match (read ()).Catalog.entries with
      | [Catalog.Issue _; Catalog.Issue _; Catalog.Issue _] -> true | _ -> false);
    check bool "a workspace without a packages folder has an empty catalog" true
      (match (Catalog.discover ~base_path:base ~root:(Filename.concat base "none") ~load_package |> ok).Catalog.entries with
       | [] -> true | _ -> false);
    check bool "a packages folder outside the workspace is refused" true
      (Result.is_error (Catalog.discover ~base_path:base ~root:outside ~load_package)))
let () = run "Package catalog manifest integration" ["manifest",[
  test_case "real parser controls selectable metadata" `Quick real_manifests]]
