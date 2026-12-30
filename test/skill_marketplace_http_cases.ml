(* The real Skill routes under the runtime editor's isolated admin session. *)
open Alcotest
open Masc
module Json = Yojson.Safe.Util
module Snapshot = Skill_catalog_snapshot

let path = "/api/v1/skills/marketplaces"
let inspect = path ^ "/inspect"
let ( / ) = Filename.concat

let write path contents =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out contents)
;;

let skill root name =
  write (root / name / "SKILL.md")
    (Printf.sprintf "---\nname: %s\ndescription: Test the %s workflow\n---\nRead the report.\n"
       name name)
;;

let field json key = Json.(member key json |> to_string)
let rows json key = Json.(member key json |> to_list)

let snapshot base_path =
  match Server_skill_snapshot_runtime.lookup ~base_path with
  | Ok (Ready { snapshot; _ }) -> snapshot
  | _ -> fail "no published Skill snapshot"
;;

let run ~base_path ~on_disk ~get ~post =
  let codex = base_path / "codex" and claude = base_path / "claude" in
  let root = base_path / "examples" and notes = base_path / "notes" in
  let agy = base_path / ".agents/plugins" in
  let text = on_disk () in
  let duplicate =
    Printf.sprintf
      {|[[skills.sources]]
id = "market.design.0.paint"
anchor = "base-path"
path = "tools"
access = "read-only"
[[skills.marketplaces]]
id = "design"
provider = "codex"
path = %S
plugins = ["paint"]
|} root
  in
  check bool "a generated id cannot displace an existing source" true
    (Result.is_error (Skill_source_config.validate_text duplicate));
  let marketplace = root / ".agents/plugins/marketplace.json" in
  write marketplace {|{
    "name": "design",
    "plugins": [
      {"source":{"source":"local","path":"./plugins/other"}},
      {"name":"paint","source":{"source":"local","path":"./plugins/paint"}},
      {"name":"other","source":{"source":"local","path":"./plugins/other"}},
      {"name":"remote","source":{"source":"git","url":"https://example.invalid/repo"}},
      {"name":"nested","source":{"source":"git-subdir","path":"docs"}},
      {"name":"denied","source":{"source":"local","path":"./plugins/paint"},"policy":{"installation":"NOT_AVAILABLE"}},
      {"name":"escape","source":{"source":"local","path":"../outside"}},
      {"name":"link","source":{"source":"local","path":"./plugins/link"}}
    ]}|};
  let plugin dir name =
    write (dir / ".codex-plugin/plugin.json")
      (Printf.sprintf
         {|{"name":%S,"skills":"./skills/","interface":{"displayName":"Art\u0000tools","shortDescription":"Draw\na picture"}}|}
         name)
  in
  plugin (root / "plugins/paint") "paint";
  let drawing = root / "plugins/paint/skills/draw-tools/SKILL.md" in
  let draw ~disabled =
    write drawing
      (Printf.sprintf
         "---\nname: draw\ndescription: Draw a picture\ndisable-model-invocation: %b\n---\nDraw.\n"
         disabled)
  in
  draw ~disabled:false;
  write (root / "plugins/paint/skills/empty/SKILL.md")
    "---\nname: empty\ndescription: No workflow yet\n---\n\n";
  write (root / "plugins/paint/skills/oversized/SKILL.md")
    ("---\nname: oversized\ndescription: Beyond the file limit\n---\n"
     ^ String.make Skill_source_config.skill_file_max_bytes 'x');
  let repeated n = String.concat "" (List.init n (fun _ -> "그")) in
  write (root / "plugins/other/.codex-plugin/plugin.json")
    (Printf.sprintf
       {|{"name":"other","interface":{"displayName":"%s"},"description":"%s"}|}
       (repeated 65) (repeated 1025));
  skill (root / "plugins/other/skills") "unselected";
  plugin (base_path / "outside") "escape";
  skill (base_path / "outside/skills") "secret";
  Unix.symlink (base_path / "outside") (root / "plugins/link");
  write (codex / "config.toml")
    (Printf.sprintf "[marketplaces.design]\nsource_type = \"local\"\nsource = %S\n" root);
  write (claude / "plugins/known_marketplaces.json")
    (Yojson.Safe.to_string (`Assoc [ "notes", `Assoc [ "installLocation", `String notes ] ]));
  write (notes / ".claude-plugin/marketplace.json")
    {|{"name":"notes","plugins":[
        {"name":"writing","source":"./","description":"Write notes","strict":false,"skills":["./skills/draw","./skills/write"]},
        {"name":"private","source":"./","strict":false,"skills":["./skills/private"]},
        {"name":"../invalid","source":"./"}
      ]}|};
  skill (notes / "skills") "draw";
  skill (notes / "skills") "write";
  skill (notes / "skills") "private";
  write (agy / "insight/.antigravity-plugin/plugin.json")
    {|{"name":"insight","skills":["./extra"]}|};
  skill (agy / "insight/extra") "analyze";
  Masc_test_deps.with_process_env "CODEX_HOME" (Some codex) @@ fun () ->
  Masc_test_deps.with_process_env "CLAUDE_CONFIG_DIR" (Some claude) @@ fun () ->
  let answer expected (status, json) =
    check int (Yojson.Safe.to_string json) expected status;
    json
  in
  let list_sources () = answer 200 (get path) in
  let inventory = list_sources () in
  List.iter (fun (provider, directory) ->
    check bool ("discovered " ^ provider) true
      (List.exists (fun row -> field row "provider" = provider && field row "path" = directory)
         (rows inventory "discovered")))
    [ "codex", root; "claude", notes; "antigravity", agy ];
  let send path status fields =
    answer status (post path (Yojson.Safe.to_string (`Assoc fields)))
  in
  let preview = send inspect 200 [ "provider", `String "codex"; "path", `String root ] in
  check bool "a malformed Codex sibling is reported" true (rows preview "warnings" <> []);
  let shared = send inspect 200 [ "provider", `String "claude"; "path", `String notes ] in
  check bool "a malformed Claude sibling is reported" true (rows shared "warnings" <> []);
  let writing = List.find (fun row -> field row "name" = "writing") (rows shared "plugins") in
  check (list string) "only the two named folders are offered"
    [ "draw"; "write" ] (Json.filter_string (rows writing "packages"));
  check string "catalog description" "Write notes" (field writing "description");
  let by_name name = rows preview "plugins" |> List.find (fun p -> field p "name" = name) in
  let offered = by_name "paint" in
  check string "manifest display name keeps its selection key" "Art tools" (field offered "display_name");
  check string "short listing from local manifest" "Draw a picture" (field offered "description");
  let other = by_name "other" in
  check string "display name ends on a Unicode boundary" (repeated 63 ^ "…") (field other "display_name");
  check string "description preview is bounded" (repeated 1023 ^ "…") (field other "description");
  let state name = field (by_name name) "state" in
  check string "git subdirectory stays remote" "remote" (state "nested");
  check string "non-local plugin" "remote" (state "remote");
  check string "policy" "disabled" (state "denied");
  check string "inspection leaves file untouched" text (on_disk ());
  let change status revision action id fields =
    send path status (("action", `String action) :: ("expected_revision", `String revision)
                      :: ("id", `String id) :: fields)
  in
  let register status revision provider directory names =
    change status revision "register" provider
      [ "provider", `String provider; "path", `String directory
      ; "plugins", `List (List.map (fun name -> `String name) names) ]
  in
  let initial = field inventory "revision" in
  let vacant = base_path / "empty-install" in
  Fs_compat.mkdir_p vacant;
  let empty_preview = send inspect 200
      [ "provider", `String "antigravity"; "path", `String vacant ] in
  check (list string) "an empty installed directory has no selectable plugins" []
    (List.map (fun p -> field p "name") (rows empty_preview "plugins"));
  ignore (register 400 initial "antigravity" vacant [] : Yojson.Safe.t);
  check string "empty directory was not registered" text (on_disk ());
  List.iter (fun name ->
    ignore (register 400 initial "codex" root [ "paint"; name ] : Yojson.Safe.t);
    check string "unavailable sibling rejects the entire transaction" text (on_disk ()))
    [ "link"; "escape"; "denied"; "remote"; "absent"; "paint" ];
  let empty = register 200 initial "codex" root [] in
  let active names =
    let snapshot = snapshot base_path in
    let catalog, _ = Keeper_skill_catalog.of_snapshot snapshot in
    let actual = Keeper_skill_catalog.skills catalog
      |> List.map (fun (e : Keeper_skill_catalog.skill) -> e.name) |> List.sort String.compare in
    check (list string) "only the active Skills" names actual
  in
  active [];
  let select status revision =
    change status revision "select" "codex" [ "plugins", `List [ `String "paint" ] ]
  in
  let registered = on_disk () in
  ignore (select 409 initial : Yojson.Safe.t);
  check string "stale editor did not replace the file" registered (on_disk ());
  let painted = select 200 (field empty "revision") in
  active [ "draw" ];
  check int "a blank body is not a usable Skill" 1
    Json.(member "published" painted |> member "active" |> to_int);
  check int "empty and oversized documents are rejected" 2
    Json.(member "published" painted |> member "rejected" |> to_int);
  (* The plugin can change while the saved selection and runtime.toml stay
     the same. Reapplying must honor the current invocation restriction. *)
  draw ~disabled:true;
  let restricted = select 200 (field painted "revision") in
  active [];
  check int "model-disabled instructions stay out of the publication" 0
    Json.(member "published" restricted |> member "active" |> to_int);
  draw ~disabled:false;
  let restored = select 200 (field restricted "revision") in
  active [ "draw" ];
  let scan = List.hd (Snapshot.sources (snapshot base_path)) in
  check bool "read-only directory" true (scan.source.source.access = Skill_source_config.Read_only);
  let written = register 200 (field restored "revision") "claude" notes [ "writing" ] in
  active [ "draw"; "write" ];
  check bool "no reference can reach the other plugin in the same folder" false
    (List.exists (fun (e : Snapshot.entry) -> e.identity.name = "private")
       (Snapshot.entries (snapshot base_path)));
  check int "first source wins the duplicate name" 1
    Json.(member "published" written |> member "shadowed" |> to_int);
  (match Snapshot.find_effective_by_name (snapshot base_path) "draw" with
   | Some entry -> check string "declared name selects the first package" "draw-tools" entry.directory
   | None -> fail "missing imported Skill");
  let analyzed = register 200 (field written "revision") "antigravity" agy [ "insight" ] in
  active [ "analyze"; "draw"; "write" ];
  (* A different installed plugin breaks after the operator chose insight.
     Inspection must still report insight, and the next publication below
     must leave the existing selection usable. *)
  write (agy / "broken/plugin.json") "{";
  let partial = send inspect 200 [ "provider", `String "antigravity"; "path", `String agy ] in
  check bool "the malformed sibling is reported" true
    (List.exists (fun diagnostic -> field diagnostic "entry" = "broken")
       (rows partial "warnings"));
  check bool "good plugin still selectable" true
    (List.exists (fun p -> field p "name" = "insight" && field p "state" = "available")
       (rows partial "plugins"));
  let reread = list_sources () in
  check string "saved revision is current" (field analyzed "revision") (field reread "revision");
  check bool "registration persisted" true (List.exists (fun row ->
    field row "id" = "codex" && rows row "plugins" = [ `String "paint" ]) (rows reread "registered"));
  (* If a registered folder changes, never scan its parent as a fallback. *)
  skill root "not-a-plugin";
  Sys.remove marketplace;
  let disabled = change 200 (field analyzed "revision") "select" "claude" [ "plugins", `List [] ] in
  active [ "analyze" ];
  ignore (change 200 (field disabled "revision") "remove" "codex" [] : Yojson.Safe.t);
  active [ "analyze" ];
  check bool "unavailable registration can be removed" false
    (List.exists (fun row -> field row "id" = "codex") (rows (list_sources ()) "registered"));
  check bool "unrelated model configuration survived" true (String.starts_with ~prefix:text (on_disk ()))
;;
