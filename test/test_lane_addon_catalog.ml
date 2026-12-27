(** Real manifest loader integration, and the engine's image answers kept on
    the rows and on the wire; no engine, image inspection or worker startup. *)
open Alcotest
module Catalog = Masc.Lane_addon_catalog
let ok = function Ok value -> value | Error message -> fail message
let load_package ~path = Masc.Lane_addon_manifest.load ~path
  |> Result.map_error Masc.Lane_addon_manifest.error_to_string
  |> Result.map Catalog.metadata_of_package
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
let names catalog = List.map (function
  | Catalog.Package {metadata; _} -> "package " ^ metadata.Catalog.id
  | Catalog.Issue {path; _} -> "issue " ^ Filename.basename (Filename.dirname path)) catalog.Catalog.entries
let yojson = testable (fun ppf value -> Format.pp_print_string ppf (Yojson.Safe.to_string value)) ( = )
(* The engine's answers about pinned images are recorded by position, one per
   package row, and travel on the wire as the reason a reader sees before
   Attach (#57273). No engine runs here: the answers are the test's own. *)
let images () =
  let base = Filename.temp_file "masc-catalog-images-" "" in
  Sys.remove base; Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    let render = Catalog.to_json ~studio_arguments:(lazy (fail "unrelated package requested the Studio folder")) in
    let encoded = render recorded in
    check (list (option yojson)) "the wire carries a missing image's reason and nothing for a row nobody asked about"
      [Some (`Assoc ["state",`String "unverified";"detail",`String reason]); None] (package_images encoded);
    check (list (option yojson)) "a confirmed image is one state field"
      [Some (`Assoc ["state",`String "available"]); Some (`Assoc ["state",`String "available"])]
      (package_images (render (Catalog.record_images [Some Catalog.Image_available; Some Catalog.Image_available] catalog))))

let registration_defaults () =
  let module Carried = Masc.Lane_addon_carried in
  let row id carried =
    let metadata : Catalog.metadata =
      { id; title = id; revision = "1"; description = None; ui_category = None; carried } in
    Catalog.Package { manifest_path = id ^ "/lane.toml"; metadata; image = None } in
  let table = Carried.name Carried.Trpg_table and studio = Carried.name Carried.Music_studio in
  let catalog : Catalog.t = { root = "packages"; entries = [
    row table (Some Carried.Trpg_table); row studio (Some Carried.Music_studio);
    row studio None; row (Carried.name Carried.Camera) (Some Carried.Camera)] } in
  let arguments = ["--project-root"; "/workspace with spaces/.masc/music/projects"] in
  let render () = Catalog.to_json ~studio_arguments:(lazy arguments) catalog in
  let open Yojson.Safe.Util in
  let registration = member "registration" in
  let design = Carried.name Carried.Design_studio in
  let design_only = { catalog with entries = [row design (Some Carried.Design_studio)] } in
  let design_row =
    Catalog.to_json
      ~studio_arguments:(lazy (fail "Design Studio asked for the music project folder"))
      design_only
    |> member "entries" |> index 0 in
  check string "Design Studio is a carried package" design
    (member "carried" design_row |> to_string);
  check bool "the operator chooses the design run and any shared folder" false
    (List.mem_assoc "registration" (to_assoc design_row));
  match render () |> member "entries" |> to_list with
  | [game; music; file; other] ->
    check string "preset run" table (registration game |> member "run_id" |> to_string);
    check (list string) "no Studio arguments for a table" []
      (registration game |> member "arguments" |> to_list |> List.map to_string);
    check string "Studio run" studio (registration music |> member "run_id" |> to_string);
    check (list string) "the workspace supplies the Studio argument vector" arguments
      (registration music |> member "arguments" |> to_list |> List.map to_string);
    check yojson "a name alone supplies no host arguments" `Null (registration file);
    check yojson "other packages leave the run to the operator" `Null (registration other)
  | _ -> fail "catalog entries changed while rendering suggestions"

let real_manifests () =
  let base = Filename.temp_file "masc-manifest-catalog-" "" in
  Sys.remove base; Unix.mkdir base 0o700;
  let outside = Filename.temp_file "masc-manifest-outside-" "" in
  Sys.remove outside; Unix.mkdir outside 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base; Fs_compat.remove_tree outside) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
let carried_selection () =
  let module Carried = Masc.Lane_addon_carried in
  let base = Filename.temp_file "masc-catalog-carried-" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let root = Filename.concat (Unix.realpath base) "packages" in
    Unix.mkdir root 0o700;
    let installed, _ = Carried.install ~packages:root Carried.Webhook
      |> Result.map_error (Carried.install_error_to_string Carried.Webhook) |> ok in
    let copy = Filename.concat root "another-build" in
    Unix.mkdir copy 0o700;
    let copied = Filename.concat copy "lane.toml" in
    write copied (In_channel.with_open_bin installed In_channel.input_all);
    let choices () =
      let catalog = Catalog.discover ~base_path:base ~root ~load_package |> ok in
      List.filter_map (function
        | Catalog.Package {manifest_path; metadata; _} ->
            Some (manifest_path, Option.map Carried.name metadata.carried)
        | Catalog.Issue _ -> None) catalog.entries in
    check (list (pair string (option string))) "registration opens the selected package"
      [installed, Some (Carried.name Carried.Webhook)] (choices ());
    write (Filename.concat (Filename.dirname installed) "unowned") "different files";
    check (list (pair string (option string))) "a refused build has no selectable copy"
      [] (choices ()))

let installation_connections () =
  let module Config = Masc.Lane_addon_config in
  let module Impact = Masc.Lane_addon_impact in
  let root = Filename.temp_dir "masc-addon-connections-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let packages = Filename.concat root "packages" in
    Unix.mkdir packages 0o700;
    let path = Filename.concat packages "lane.toml" in
    write path (manifest ^ {|
[world.outputs.counters]
all_lanes = true
[interface]
presentation = '''{"readings":[
  {"lane_id":"stats","label":"Packets","path":["count"],"format":"number"},
  {"lane_id":"stats","label":"Status","path":["url"],"format":"url"}
]}'''
|});
    let declare id run sources =
      let source_text = Printf.sprintf
        "id=%S\nrun_id=%S\nmanifest_path=%S\n[binding]\nsources=[%s]\n"
        id run path sources in
      Config.load_source ~packages ~manifest_scope:(Config.Declared_authority root)
        ~source_path:(Filename.concat root (id ^ ".toml")) ~source_text |> ok in
    let declaration = declare "meter" "hall" "" in
    let input owner = Printf.sprintf
      {|{source_id="feed",kind="lane_output",selection="latest_completed",installation_id=%S,output_id="counters"}|} owner in
    let peers = [declare "display" "hall" (input "meter");
                 declare "other-run" "kiosk" (input "meter");
                 declare "other-install" "hall" (input "second-meter")] in
    let subscription run_id keeper_name : Masc.Lane_addon_subscription.subscription =
      { run_id; keeper_name; installation_id="meter"; output_id="counters"; wake=false } in
    let patchbay : Masc.Patchbay_addon_impact.t =
      {inputs=[];outputs=[];references=[];complete=false} in
    let row worker address : Masc.Lane_addon_types.row =
      { id=worker; lane_id=worker ^ "/stats"; kind=Value; title="result"; observed_at=0.;
        subject_id="sample"; clock=None; actor=None; fields=["url", `String address];
        evidence=[]; related_ids=[] } in
    let status = "https://example.org/status" in
    let latest = { (row "selected" status) with observed_at = 5. } in
    let project rows = Impact.installation ~declaration ~peers ~patchbay ~operator:true
        ~observation:(Some ("selected", {rows; coverage=[]}))
        ~subscriptions:[subscription "hall" "reader";subscription "kiosk" "another"]
        ~schedules:["hourly"] ~complete:true in
    let data = project [row "other-worker" "https://elsewhere.example/"; latest;
                        row "selected" "https://example.org/retired";
                        { latest with kind = Event; observed_at = 6. }] in
    let names kind change json =
      let open Yojson.Safe.Util in
      member "items" json |> to_list |> List.filter_map (fun row ->
        if member "kind" row = `String kind && member "effect" row = `String change
        then Some (member "name" row |> to_string) else None)
      |> List.sort String.compare in
    check (list string) "only consumers bound to the installed producer lose a source"
      ["display";"hourly";"reader"] (names "consumer" "dependent" data);
    check bool "unreadable patch files prevent a complete answer" false
      Yojson.Safe.Util.(member "complete" data |> to_bool);
    let downstream = declare "private-display" "hall" (input "meter") in
    let grant id kind fields = `Assoc (["source_id", `String id; "kind", `String kind] @ fields) in
    let records = [
      grant "review-notes" "wiki" [];
      grant "reports" "artifacts" ["visibilities", `List [`String "shared"]];
      grant "work" "tasks" [];
      grant "goals-in-progress" "goals" [];
      grant "shared-facts" "world_memory" []] in
    let binding = `Assoc (("records", `List records) :: Yojson.Safe.Util.to_assoc downstream.binding) in
    let inputs ~operator =
      Impact.installation ~declaration:{ downstream with binding } ~peers:[declaration]
        ~operator ~observation:None ~patchbay:{patchbay with complete=true}
        ~subscriptions:[] ~schedules:[] ~complete:true in
    let authorized = inputs ~operator:true in
    check (list string) "the operator sees the source connection and each record grant"
      ["feed"; "goals-in-progress"; "reports"; "review-notes"; "shared-facts"; "work"]
      (names "input" "provided" authorized);
    check bool "the operator can account for all inputs" true
      Yojson.Safe.Util.(member "complete" authorized |> to_bool);
    let restricted = inputs ~operator:false in
    check (list string) "a restricted projection keeps lane inputs but withholds record grants"
      ["feed"] (names "input" "provided" restricted);
    check bool "unreadable grants do not count as a complete projection" false
      Yojson.Safe.Util.(member "complete" restricted |> to_bool);
    let preview = Impact.preview declaration.package in
    check (list string) "no live address before registration" [] (names "page" "provided" preview);
    check (list string) "only a public URL on the selected worker's lane is a page"
      [status] (names "page" "provided" data);
    let withdrawn = { latest with observed_at = 6.; fields = ["url", `String "https://example.org/?key=private"] } in
    check (list string) "a newer unavailable value withdraws the old page"
      [] (names "page" "provided" (project [withdrawn; latest]));
    check (list string) "a tie offers no page"
      [] (names "page" "provided" (project [latest; {latest with fields = []}]));
    check (list string) "saved consumers do not belong to a package" []
      (names "consumer" "dependent" preview);
    check (list string) "preview and installation expose the named output"
      ["counters"] (names "output" "provided" preview);
    check bool "the reading becomes a screen contribution" true
      (List.mem "Packets" (names "screen" "provided" data)))

let () = run "Package catalog manifest integration" ["manifest",[
  test_case "installation effects follow named sources and subscriptions" `Quick installation_connections;
  test_case "carried selection follows the verified declaration" `Quick carried_selection;
  test_case "carried packages offer registration values for their consumers" `Quick registration_defaults;
  test_case "real parser controls selectable metadata" `Quick real_manifests;
  test_case "hidden dot-entries skipped, lane.host.toml discovered, duplicate ids ordered" `Quick
    hidden_host_manifest_and_duplicates];
  "images",[
  test_case "engine answers stay on the package rows and travel as the reason on the wire" `Quick images]]
