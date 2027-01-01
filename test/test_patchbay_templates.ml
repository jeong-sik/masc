(** The patch templates this masc build ships.

    Every template reads and saves as a patch does, ships turned off, and
    starts every cable from a jack a producer rings or a utility it declares.
    masc reads templates from the binary instead of seeding them into a
    workspace, and Query.patchbay offers them. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module Patchbay_templates = Masc.Patchbay_templates
module Patchbay_template_card = Masc.Patchbay_template_card
module Lane_addon_carried = Masc.Lane_addon_carried
module Lane_addon_manifest = Masc.Lane_addon_manifest

let shipped = Patchbay_templates.shipped ()

let shipped_patches =
  List.map (fun (t : Patchbay_templates.template) -> t.patch) shipped.templates

let template_ids (scan : Patchbay_templates.scan_result) =
  List.map (fun (t : Patchbay_templates.template) -> t.patch.id) scan.templates

let refusal_to_string (r : Patchbay_toml.refused_patch) =
  Printf.sprintf "%s (%s): %s" r.id_or_file
    (Patchbay_toml.refused_reason_to_string r.reason)
    r.detail

(* A refusal names a file by its path and a template by its id. *)
let refusal_key : Patchbay_templates.refusal -> string = function
  | Patchbay_templates.Invalid_file_name { file; detail = _ } ->
      "file " ^ file
  | Patchbay_templates.Unreadable { template_id; file = _ } ->
      "unreadable " ^ FC.slug_to_string template_id
  | Patchbay_templates.Unparsable { template_id; error } ->
      Printf.sprintf "%s %s"
        (Patchbay_toml.refused_reason_to_string
           (Patchbay_toml.refused_reason_of_parse_error error))
        (FC.slug_to_string template_id)
  | Patchbay_templates.Two_forms { template_id } ->
      "two forms " ^ FC.slug_to_string template_id
  | Patchbay_templates.Group_refused { template_id; group_id; error = _ } ->
      Printf.sprintf "group %s of %s" (FC.slug_to_string group_id)
        (FC.slug_to_string template_id)
  | Patchbay_templates.Group_not_carried { template_id; group_id } ->
      Printf.sprintf "not carried %s of %s" (FC.slug_to_string group_id)
        (FC.slug_to_string template_id)
  | Patchbay_templates.Card_refused { template_id; error = _ } ->
      "card " ^ FC.slug_to_string template_id

(* A card as the file writes it, or that the template has none. *)
let card_fields : Patchbay_template_card.t option -> string list = function
  | None -> [ "no card" ]
  | Some card ->
      [
        string_of_int card.order;
        (match card.category with
        | Starter -> "starter"
        | Tools_addons -> "tools_addons"
        | Operations -> "operations"
        | Pipeline -> "pipeline");
        card.short_label;
        card.summary;
        (match card.output_binding with
        | None -> "no binding"
        | Some Chosen_installation -> "chosen_installation");
      ]

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_templates_test_" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> fn dir)

let test_every_template_reads () =
  List.iter
    (fun r ->
      Alcotest.failf "template refused: %s"
        (refusal_to_string (Patchbay_templates.to_refused_patch r)))
    shipped.refused;
  Alcotest.(check bool)
    "this build ships a template" true (shipped_patches <> [])

(* Saving runs the checks a patch gets before it lands: id, name, authority,
   graph, walk laws and a canonical round trip. The saved file reads back as
   the template. A template is installed off, and a patch that is off skips
   the graph checks and the walk laws, so each one is saved switched on, alone
   in its folder. Only an operator Keeper can host a walk, so a template's
   Keeper seats stand for operator Keepers. *)
let test_every_template_saves_as_a_patch () =
  List.iter
    (fun (installed : Patchbay_toml.patch_doc) ->
      let template = { installed with enabled = true } in
      with_temp_dir (fun config_root ->
          (match
             Patchbay_toml.save_atomic ~config_root
               ~receiver:(Alcotest.failf "asked whose Keeper %s is")
               ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
               ~group_members:(fun (_ : FC.slug) -> [])
               ~is_operator_keeper:(fun (_ : string) -> true)
               template
           with
          | Ok () -> ()
          | Error (Patchbay_toml.Save_rejected detail)
          | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
              Alcotest.failf "%s does not save: %s" template.id detail
          | Error (Patchbay_toml.Save_walk_refused refusals) ->
              Alcotest.failf "unexpected walk refusal: %s"
                (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
          | Error (Patchbay_toml.Save_unproduced_cables errs) ->
              Alcotest.failf "%s has unproduced cables: %s" template.id
                (errs
                |> List.map Patchbay_toml.unproduced_cable_to_string
                |> String.concat "; "));
          let scan = Patchbay_toml.scan_dir ~config_root in
          List.iter
            (fun r ->
              Alcotest.failf "saved %s is refused: %s" template.id
                (refusal_to_string r))
            scan.refused_patches;
          if scan.active_patches <> [ template ] then
            Alcotest.failf "%s reads back as:\n%s" template.id
              (String.concat "\n"
                 (List.map Patchbay_toml.to_toml_string scan.active_patches))))
    shipped_patches

(* Every cable starts from a jack a producer rings. *)
let test_every_cable_starts_from_a_ringing_jack () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      List.iter
        (fun (cable : S.cable) ->
          Alcotest.(check bool)
            (Printf.sprintf "%s cable %s starts from %s, which a producer rings"
               template.id cable.id
               (FC.out_jack_to_string cable.from_jack))
            true
            (P.produces
               ~walks:(List.map (fun (w : Patchbay_walks.walk) -> w.id) template.walks)
               cable.from_jack
             (* The host follows its connector cables for each message and answer. *)
             || FC.is_connector_source cable.from_jack.port
             || List.exists (fun (id, _) ->
                  FC.equal_module_addr cable.from_jack.owner (FC.Mod_utility id))
                  template.utilities))
        template.cables)
    shipped_patches

(* [P.produces] takes any name of an add-on's output, and a cable from an output
   that the package does not declare stays silent. A template that names an
   installation after a package this masc carries is compared here with what that
   package declares. *)
let test_add_on_cables_start_from_declared_outputs () =
  with_temp_dir (fun packages ->
      let declared id =
        match Lane_addon_carried.install ~packages id with
        | Error error ->
            Alcotest.fail (Lane_addon_carried.install_error_to_string id error)
        | Ok (path, (_ : Lane_addon_carried.folder_outcome)) -> (
            match Lane_addon_manifest.load ~path with
            | Error error ->
                Alcotest.fail (Lane_addon_manifest.error_to_string error)
            | Ok (package : Masc.Lane_addon_types.package) -> package)
      in
      let starts (template : Patchbay_toml.patch_doc) (cable : S.cable) id output
          names =
        Alcotest.(check bool)
          (Printf.sprintf "%s cable %s: %s declares %s" template.id cable.id
             (Lane_addon_carried.name id) output)
          true (List.mem output names)
      in
      List.iter
        (fun (template : Patchbay_toml.patch_doc) ->
          List.iter
            (fun (cable : S.cable) ->
              let carried =
                Option.bind
                  (FC.addon_installation_id cable.from_jack.owner)
                  Lane_addon_carried.of_name
              in
              match (Patchbay_jack_rings.source cable.from_jack, carried) with
              | Patchbay_jack_rings.Addon_output output, Some id ->
                  starts template cable id output
                    (List.map fst (declared id).outputs)
              | Patchbay_jack_rings.Addon_exact output, Some id ->
                  starts template cable id output
                    (List.map
                       (fun (one : Masc.Lane_addon_types.exact_output) -> one.name)
                       (declared id).exact_outputs)
              | ( ( Patchbay_jack_rings.Addon_output (_ : string)
                  | Addon_exact (_ : string) ),
                  None )
              | ( ( Patchbay_jack_rings.Observer | Connector_path | Owner_mention
                  | Tool_input | Utility_output | Addon_action _
                  | Addon_any ),
                  (Some _ | None) ) ->
                  ())
            template.cables)
        shipped_patches)

let test_approval_template_keeps_the_existing_channel_routes () =
  let module V = Outside_text_vocabulary in
  let module T = Patchbay_toml in
  match List.find_opt
          (fun (patch : T.patch_doc) -> String.equal patch.id "outside-text-guard")
          shipped_patches with
  | Some ({ outside_text = [row]; _ } as patch) ->
    let keeper = FC.Mod_keeper row.rule_keeper in
    Alcotest.(check bool) "the rule follows the visible seat" true
      (List.exists (FC.equal_module_addr keeper) patch.mounted);
    Alcotest.(check bool) "no change to the channel wiring" true (List.is_empty patch.cables);
    let names project values = List.map project values |> List.sort String.compare in
    Alcotest.(check (list string)) "all outward effects" (names V.effect_name V.outward_effects)
      (names V.effect_name row.rule_ask);
    Alcotest.(check (list string)) "channel, web and add-on writers"
      (names V.standing
         (Outside_text_laws.Web :: Addon_outside
          :: List.filter (fun writer -> writer <> Outside_text_laws.Unknown) V.channel_writers))
      (names V.standing row.rule_writers)
  | Some _ | None -> Alcotest.fail "expected the standalone approval template with one row"

(* A template names roles, not the modules of a workspace. *)
let test_every_template_ships_turned_off () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      Alcotest.(check bool) (template.id ^ " is enabled") false template.enabled)
    shipped_patches

(* A copy seeded into a workspace's config root would sit where nothing reads
   it. *)
let test_templates_are_read_in_place () =
  Alcotest.(check bool)
    "the directory is not seeded" false
    (Common.seeds_into_fresh_config_root Common.patch_templates_dirname);
  let under =
    List.filter
      (String.starts_with ~prefix:(Common.patch_templates_dirname ^ "/"))
      Embedded_config.file_list
  in
  Alcotest.(check bool) "a group file is shipped" true
    (List.exists (fun rel -> Filename.basename (Filename.dirname rel) = "groups") under);
  List.iter
    (fun rel ->
      Alcotest.(check bool)
        (rel ^ " is not seeded") false
        (Common.seeds_into_fresh_config_root rel))
    under

let test_scan_reports_what_it_cannot_offer () =
  let cable_a target =
    Printf.sprintf
      "[[cables]]\nid = \"a\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:%s.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      target
  in
  (* Two cables named [a]: the file reads, and the graph check refuses it. *)
  let graph = "[patch]\nname = \"graph\"\n\n" ^ cable_a "k1" ^ "\n" ^ cable_a "k2" in
  let contents =
    [
      ("patch-templates/ok.toml", "[patch]\nname = \"ok\"\n");
      ("patch-templates/Bad_Name.toml", "[patch]\nname = \"bad\"\n");
      ("patch-templates/nested/deep.toml", "[patch]\nname = \"deep\"\n");
      ("patch-templates/broken.toml", "[patch\n");
      ("patch-templates/empty.toml", "");
      ("patch-templates/graph.toml", graph);
      ("patch-templates/notes.md", "not a template");
      ("patches/saved.toml", "[patch]\nname = \"saved\"\n");
      ("runtime.toml", "");
    ]
  in
  let files = "patch-templates/gone.toml" :: List.map fst contents in
  let scan =
    Patchbay_templates.scan ~files ~read:(fun rel -> List.assoc_opt rel contents)
  in
  Alcotest.(check (list string))
    "offered" [ "ok" ]
    (template_ids scan);
  Alcotest.(check (list string))
    "refused"
    [
      "file patch-templates/Bad_Name.toml";
      "invalid_toml broken";
      "invalid_schema empty";
      "unreadable gone";
      "invalid_graph graph";
      "file patch-templates/nested/deep.toml";
      "file patch-templates/notes.md";
    ]
    (List.map refusal_key scan.refused);
  (* The details the parser and the id check give, so a detail that went to
     the wrong refusal shows. *)
  let parse_detail id content =
    match Patchbay_toml.parse_toml ~id content with
    | Error error -> Patchbay_toml.parse_error_to_string error
    | Ok (_ : Patchbay_toml.patch_doc) -> Alcotest.failf "%s parses" id
  in
  let id_detail raw =
    match Patchbay_toml.validate_patch_id raw with
    | Error detail -> detail
    | Ok (_ : string) -> Alcotest.failf "%s is a patch id" raw
  in
  Alcotest.(check (list (triple string string string)))
    "listed as"
    [
      ("patch-templates/Bad_Name.toml", "invalid_filename", id_detail "Bad_Name");
      ("broken", "invalid_toml", parse_detail "broken" "[patch\n");
      ("empty", "invalid_schema", parse_detail "empty" "");
      ("gone", "io_error", "config/patch-templates/gone.toml is not in this build");
      ("graph", "invalid_graph", parse_detail "graph" graph);
      ( "patch-templates/nested/deep.toml",
        "invalid_filename",
        "a template folder holds patch.toml, card.toml and groups/<group>.toml" );
      ("patch-templates/notes.md", "invalid_filename", "a patch template is a .toml file");
    ]
    (List.map
       (fun refusal ->
         let (r : Patchbay_toml.refused_patch) =
           Patchbay_templates.to_refused_patch refusal
         in
         (r.id_or_file, Patchbay_toml.refused_reason_to_string r.reason, r.detail))
       scan.refused);
  let in_folder =
    List.filter
      (String.starts_with ~prefix:(Common.patch_templates_dirname ^ "/"))
      files
  in
  Alcotest.(check int)
    "every file in the folder is offered or refused" (List.length in_folder)
    (List.length scan.templates + List.length scan.refused)

let test_scan_sorts_templates_by_id () =
  let contents =
    [
      ("patch-templates/b.toml", "[patch]\nname = \"b\"\n");
      ("patch-templates/a-b.toml", "[patch]\nname = \"a-b\"\n");
      ("patch-templates/a.toml", "[patch]\nname = \"a\"\n");
    ]
  in
  let scan =
    Patchbay_templates.scan ~files:(List.map fst contents)
      ~read:(fun rel -> List.assoc_opt rel contents)
  in
  Alcotest.(check (list string))
    "offered" [ "a"; "a-b"; "b" ]
    (template_ids scan)

(* A folder template carries its patch and the groups it names. *)
let test_scan_reads_folder_templates () =
  let patch_to group =
    Printf.sprintf
      "[patch]\nname = \"desk\"\n\n[[cables]]\nid = \"a\"\n\
       from = \"domain:tasks.out.task_submitted\"\n\
       to = \"group:%s.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n"
      group
  in
  let group name =
    Printf.sprintf
      "[group]\nname = \"%s\"\ninstructions = \"write\"\n\n\
       [requires]\nidentity = [\"cloudflare\"]\n"
      name
  in
  let card =
    "[card]\norder = 1\ncategory = \"starter\"\nshort_label = \"책상\"\n\
     summary = \"작업을 그룹에 넘깁니다.\"\n"
  in
  let contents =
    [
      ("patch-templates/desk/card.toml", card);
      ("patch-templates/desk/patch.toml", patch_to "writers");
      ("patch-templates/desk/groups/writers.toml", group "Writers");
      ("patch-templates/desk/groups/spare.toml", group "Spare");
      ("patch-templates/both.toml", "[patch]\nname = \"both\"\n");
      ("patch-templates/both/patch.toml", "[patch]\nname = \"both\"\n");
      ("patch-templates/headless/groups/writers.toml", group "Writers");
      ("patch-templates/broken-group/patch.toml", patch_to "writers");
      ("patch-templates/broken-group/groups/writers.toml", "[group]\n");
      ("patch-templates/missing/patch.toml", patch_to "editors");
      ("patch-templates/missing/groups/writers.toml", group "Writers");
      ("patch-templates/desk/notes.md", "stray");
      ("patch-templates/desk/groups/Bad.toml", group "Bad");
      ("patch-templates/desk/groups/writers-b.toml", group "Writers B");
      (* A bay pin and a gate name a group no cable end names. *)
      ( "patch-templates/pinned/patch.toml",
        patch_to "writers"
        ^ "\n[[bays]]\nid = \"desk\"\ntitle = \"desk\"\nmodules = [\"group:editors\"]\n" );
      ("patch-templates/pinned/groups/writers.toml", group "Writers");
      ( "patch-templates/gated/patch.toml",
        "[patch]\nname = \"gated\"\n\n[[cables]]\nid = \"a\"\n\
         from = \"domain:tasks.out.task_submitted\"\n\
         to = \"keeper:coordinator.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
         gate = \"group_has_idle:editors\"\nexclude_actor = false\n" );
    ]
  in
  let scan =
    Patchbay_templates.scan ~files:(List.map fst contents)
      ~read:(fun rel -> List.assoc_opt rel contents)
  in
  Alcotest.(check (list string)) "offered" [ "desk" ] (template_ids scan);
  (match scan.templates with
  | [ desk ] ->
      Alcotest.(check (list (pair string (list string))))
        "carried groups, sorted by id, with their tables"
        [
          ("spare", [ "cloudflare" ]);
          ("writers", [ "cloudflare" ]);
          ("writers-b", [ "cloudflare" ]);
        ]
        (List.map
           (fun (g : Keeper_group_config.t) ->
             (FC.slug_to_string g.id, g.required_identities))
           desk.groups)
  | _ -> Alcotest.fail "one template is offered");
  Alcotest.(check (list string))
    "refused"
    [
      "two forms both";
      "group writers of broken-group";
      "file patch-templates/desk/groups/Bad.toml";
      "file patch-templates/desk/notes.md";
      "not carried editors of gated";
      "unreadable headless";
      "not carried editors of missing";
      "not carried editors of pinned";
    ]
    (List.map refusal_key scan.refused);
  Alcotest.(check (list (pair string string)))
    "listed as"
    [
      ("both", "duplicate_id");
      ("broken-group", "invalid_schema");
      ("patch-templates/desk/groups/Bad.toml", "invalid_filename");
      ("patch-templates/desk/notes.md", "invalid_filename");
      ("gated", "invalid_graph");
      ("headless", "io_error");
      ("missing", "invalid_graph");
      ("pinned", "invalid_graph");
    ]
    (List.map
       (fun refusal ->
         let (r : Patchbay_toml.refused_patch) =
           Patchbay_templates.to_refused_patch refusal
         in
         (r.id_or_file, Patchbay_toml.refused_reason_to_string r.reason))
       scan.refused)

(* A folder template carries the card the dashboard's template menu shows. One
   with no card, or with a card the parser refuses, is refused. *)
let test_scan_reads_template_cards () =
  let patch name = Printf.sprintf "[patch]\nname = \"%s\"\n" name in
  let card extra =
    "[card]\norder = 3\ncategory = \"tools_addons\"\n\
     short_label = \" 도구 감지 \"\nsummary = \"실패하면 구조 그룹을 깨웁니다.\"\n"
    ^ extra
  in
  let contents =
    [
      ("patch-templates/desk/patch.toml", patch "desk");
      ("patch-templates/desk/card.toml", card "output_binding = \"chosen_installation\"\n");
      ("patch-templates/cardless/patch.toml", patch "cardless");
      ("patch-templates/flat.toml", patch "flat");
      ("patch-templates/named/patch.toml", patch "named");
      ("patch-templates/named/card.toml", card "name = \"도구\"\n");
      ("patch-templates/broken/patch.toml", patch "broken");
      ("patch-templates/broken/card.toml", "[card\n");
      ("patch-templates/headless/card.toml", card "");
      ("patch-templates/both.toml", patch "both");
      ("patch-templates/both/card.toml", card "");
      ("patch-templates/gone/patch.toml", patch "gone");
    ]
  in
  (* Listed and not read, as a file that went away between the two. *)
  let files = "patch-templates/gone/card.toml" :: List.map fst contents in
  let scan =
    Patchbay_templates.scan ~files ~read:(fun rel -> List.assoc_opt rel contents)
  in
  Alcotest.(check (list (pair string (list string))))
    "offered, with the card each carries"
    [
      ( "desk",
        [ "3"; "tools_addons"; "도구 감지"; "실패하면 구조 그룹을 깨웁니다."; "chosen_installation" ] );
      ("flat", [ "no card" ]);
    ]
    (List.map
       (fun (t : Patchbay_templates.template) -> (t.patch.id, card_fields t.card))
       scan.templates);
  let card_detail content =
    match Patchbay_template_card.parse_toml content with
    | Error error -> "card.toml: " ^ Patchbay_template_card.error_to_string error
    | Ok (_ : Patchbay_template_card.t) -> Alcotest.failf "%S is a card" content
  in
  Alcotest.(check (list (triple string string string)))
    "listed as"
    [
      ( "both",
        "duplicate_id",
        "both patch-templates/both.toml and patch-templates/both/ are shipped" );
      ("broken", "invalid_toml", card_detail "[card\n");
      (* The menu applies a template with its groups from its card. *)
      ( "cardless",
        "io_error",
        "config/patch-templates/cardless/card.toml is not in this build" );
      ("gone", "io_error", "config/patch-templates/gone/card.toml is not in this build");
      ( "headless",
        "io_error",
        "config/patch-templates/headless/patch.toml is not in this build" );
      ("named", "invalid_schema", card_detail (card "name = \"도구\"\n"));
    ]
    (List.map
       (fun refusal ->
         let (r : Patchbay_toml.refused_patch) =
           Patchbay_templates.to_refused_patch refusal
         in
         (r.id_or_file, Patchbay_toml.refused_reason_to_string r.reason, r.detail))
       scan.refused)

(* A card file the parser cannot read as a card is refused by kind. Free text
   is trimmed; a category or binding name is compared as written. *)
let test_card_refuses_what_it_cannot_read () =
  let card ?(order = "order = 3\n") ?(category = "category = \"starter\"\n")
      ?(short_label = "short_label = \"시작\"\n") ?(summary = "summary = \"한 줄 패치\"\n")
      ?(extra = "") () =
    "[card]\n" ^ order ^ category ^ short_label ^ summary ^ extra
  in
  let kind content =
    match Patchbay_template_card.parse_toml content with
    | Ok (_ : Patchbay_template_card.t) -> "card"
    | Error (Invalid_toml _) -> "invalid_toml"
    | Error (Invalid_schema _) -> "invalid_schema"
  in
  Alcotest.(check (list (pair string string)))
    "read as"
    [
      ("a card", "card");
      ("a card that binds its outputs", "card");
      ("padded free text", "card");
      ("a padded category", "invalid_schema");
      ("a padded binding", "invalid_schema");
      ("a category the type does not list", "invalid_schema");
      ("a binding the type does not list", "invalid_schema");
      ("an order written as text", "invalid_schema");
      ("a blank short label", "invalid_schema");
      ("no summary", "invalid_schema");
      ("an unknown key", "invalid_schema");
      ("no [card] table", "invalid_schema");
      ("a second top-level table", "invalid_schema");
      ("[card] as an array of tables", "invalid_schema");
      ("[card] as a value", "invalid_schema");
      ("not TOML", "invalid_toml");
    ]
    (List.map
       (fun (name, content) -> (name, kind content))
       [
         ("a card", card ());
         ("a card that binds its outputs", card ~extra:"output_binding = \"chosen_installation\"\n" ());
         ("padded free text", card ~short_label:"short_label = \"  시작 \"\n" ());
         ("a padded category", card ~category:"category = \" starter \"\n" ());
         ("a padded binding", card ~extra:"output_binding = \" chosen_installation\"\n" ());
         ("a category the type does not list", card ~category:"category = \"도구\"\n" ());
         ("a binding the type does not list", card ~extra:"output_binding = \"radio_studio\"\n" ());
         ("an order written as text", card ~order:"order = \"3\"\n" ());
         ("a blank short label", card ~short_label:"short_label = \" \"\n" ());
         ("no summary", card ~summary:"" ());
         ("an unknown key", card ~extra:"name = \"시작\"\n" ());
         ("no [card] table", "");
         ("a second top-level table", card () ^ "[extra]\nkey = 1\n");
         ("[card] as an array of tables", "[[card]]\norder = 3\n");
         ("[card] as a value", "card = 3\n");
         ("not TOML", "[card\n");
       ])

(* make-and-review, run under the role names it ships with. *)

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

(* It ships turned off. A person names the modules and turns it on; here the
   role names stay. *)
let make_and_review () =
  match
    List.find_opt
      (fun (d : Patchbay_toml.patch_doc) -> String.equal d.id "make-and-review")
      shipped_patches
  with
  | Some doc -> { doc with Patchbay_toml.enabled = true }
  | None -> Alcotest.fail "make-and-review is not shipped"

(* One worker idle and one busy. The coordinator is in no group. *)
let rosters : Patchbay_engine.group_roster list =
  [
    {
      group_id = slug "workers";
      members =
        [ ("w1", Patchbay_engine.Member_idle); ("w2", Patchbay_engine.Member_busy) ];
    };
  ]

let created ?created_by task_id =
  P.Task_moved
    {
      event_id = "ev-" ^ task_id;
      task_id;
      move = P.Created;
      goals = P.Goals_linked [];
      revision_digest = "created:" ^ task_id;
      actor = created_by;
    }

let verdict ~producer ~verification_id verdict =
  P.Verdict_given
    {
      event_id = "ev-" ^ verification_id;
      task_id = "task-1";
      verification_id;
      verdict;
      flaw_progress = None;
      goals = P.Goals_linked [];
      producer = Some producer;
      actor = Some "verifier-run";
    }

(* The Keepers the patch wakes for [producer]'s envelope, each with its
   cable. *)
let step producer =
  List.map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; cable_id; _ } ->
          (keeper_name, cable_id)
      | Patchbay_engine.Withheld_from_keeper _
      | Patchbay_engine.Withheld_goal_links_unread _
      | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
      | Patchbay_engine.Withheld_loop _
      | Patchbay_engine.Withheld_quorum_short _
      | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
          Alcotest.fail "make-and-review only wakes Keepers")
    (Patchbay_engine.step_trigger ~patches:[ make_and_review () ]
       ~rosters
       ~owner_of_subject:(fun ~subject_key:_ -> None)
       ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> Patchbay_engine.Gate_opens)
       (P.envelope producer))

let woken = Alcotest.(list (pair string string))
let coordinator = [ ("coordinator", "approved-to-coordinator") ]

let test_approval_wakes_the_coordinator () =
  let woke =
    step (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  Alcotest.check woken "woken" coordinator woke

(* The verifier's own delivery returns a rejection to the worker that
   submitted (lib/completion_authority_wakeup.mli). A cable here would wake
   that worker twice. *)
let test_rejection_wakes_no_one_through_the_patch () =
  let woke =
    step (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_rejected)
  in
  Alcotest.check woken "woken" [] woke

let test_approval_outside_the_group_wakes_no_one () =
  let woke =
    step
      (verdict ~producer:"outsider" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  Alcotest.check woken "woken" [] woke

let test_a_task_the_coordinator_creates_wakes_an_idle_worker () =
  let woke = step (created ~created_by:"coordinator" "task-2") in
  Alcotest.check woken "woken" [ ("w1", "created-to-workers") ] woke

(* A worker's own Task, or one made outside the patch, is not the
   coordinator's hand-out. *)
let test_a_task_another_keeper_creates_wakes_no_one () =
  List.iter
    (fun created_by ->
      let woke = step (created ~created_by "task-2") in
      Alcotest.check woken created_by [] woke)
    [ "w1"; "outsider" ]

let test_a_task_with_no_creator_wakes_no_one () =
  let woke = step (created "task-2") in
  Alcotest.check woken "woken" [] woke

(* Query.patchbay offers what this build ships, each template projected as a
   patch under its own id. *)
let test_query_offers_the_shipped_templates () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir (fun base_path ->
      let config = Workspace_utils.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:None : string);
      let config_root = Filename.concat base_path ".masc/config" in
      if not (Sys.file_exists config_root) then Unix.mkdir config_root 0o700;
      Masc_test_deps.with_workspace base_path @@ fun () ->
      let response =
        Masc_test_graphql.handle_query ~config
          ~caller:(Masc_test_deps.operator_caller ())
          ~query:
            "{ patchbay { templates { templateId patch { id cables { id } } \
             groups { id name description instructions goals \
             requiredIdentities } card { order category shortLabel summary \
             outputBinding } } refusedTemplates { idOrFile } } }"
          ()
      in
      let unexpected what =
        Alcotest.failf "expected %s in %s" what response.body
      in
      let field key = function
        | `Assoc fields -> (
            match List.assoc_opt key fields with
            | Some value -> value
            | None -> unexpected key)
        | _ -> unexpected key
      in
      let items = function `List items -> items | _ -> unexpected "a list" in
      let text = function `String s -> s | _ -> unexpected "a string" in
      let patchbay =
        Yojson.Safe.from_string response.body |> field "data" |> field "patchbay"
      in
      let offered =
        patchbay |> field "templates" |> items
        |> List.map (fun row ->
               let patch = field "patch" row in
               ( text (field "templateId" row),
                 text (field "id" patch),
                 patch |> field "cables" |> items
                 |> List.map (fun cable -> text (field "id" cable)) ))
      in
      Alcotest.(check (list (triple string string (list string))))
        "templates"
        (List.map
           (fun (d : Patchbay_toml.patch_doc) ->
             (d.id, d.id, List.map (fun (c : S.cable) -> c.id) d.cables))
           shipped_patches)
        offered;
      let texts value = value |> items |> List.map text in
      Alcotest.(check (list (pair string (list (list string)))))
        "groups"
        (List.map
           (fun (t : Patchbay_templates.template) ->
             ( t.patch.id,
               List.map
                 (fun (g : Keeper_group_config.t) ->
                   [ FC.slug_to_string g.id; g.name; g.description; g.instructions ]
                   @ ("goals" :: g.goals)
                   @ ("requires" :: g.required_identities))
                 t.groups ))
           shipped.templates)
        (patchbay |> field "templates" |> items
        |> List.map (fun row ->
               ( text (field "templateId" row),
                 field "groups" row |> items
                 |> List.map (fun group ->
                        List.map
                          (fun key -> text (field key group))
                          [ "id"; "name"; "description"; "instructions" ]
                        @ ("goals" :: texts (field "goals" group))
                        @ ("requires" :: texts (field "requiredIdentities" group))) )));
      (* The names the dashboard reads a card's closed types back by. *)
      let wire_card : Patchbay_template_card.t option -> string list = function
        | None -> [ "no card" ]
        | Some card ->
            [
              string_of_int card.order;
              (match card.category with
              | Starter -> "STARTER"
              | Tools_addons -> "TOOLS_ADDONS"
              | Operations -> "OPERATIONS"
              | Pipeline -> "PIPELINE");
              card.short_label;
              card.summary;
              (match card.output_binding with
              | None -> "no binding"
              | Some Chosen_installation -> "CHOSEN_INSTALLATION");
            ]
      in
      let read_card = function
        | `Null -> [ "no card" ]
        | card ->
            [
              (match field "order" card with
              | `Int order -> string_of_int order
              | _ -> unexpected "an integer order");
              text (field "category" card);
              text (field "shortLabel" card);
              text (field "summary" card);
              (match field "outputBinding" card with
              | `Null -> "no binding"
              | binding -> text binding);
            ]
      in
      Alcotest.(check (list (pair string (list string))))
        "cards"
        (List.map
           (fun (t : Patchbay_templates.template) -> (t.patch.id, wire_card t.card))
           shipped.templates)
        (patchbay |> field "templates" |> items
        |> List.map (fun row ->
               (text (field "templateId" row), read_card (field "card" row))));
      Alcotest.(check int)
        "refusedTemplates" 0
        (List.length (patchbay |> field "refusedTemplates" |> items)))

(* Imported preset workflows use the producer's real subject/attribution. *)
let preset id =
  match List.find_opt (fun (doc : Patchbay_toml.patch_doc) -> String.equal doc.id id) shipped_patches with
  | Some doc -> {doc with enabled = true}
  | None -> Alcotest.failf "missing shipped preset %s" id

let roster group names : Patchbay_engine.group_roster =
  {group_id = slug group; members = List.map (fun name -> name, Patchbay_engine.Member_idle) names}

let route_preset ?(eval_gate = fun _ -> Patchbay_engine.Gate_opens) id rosters producer =
  Patchbay_engine.step_trigger ~patches:[preset id] ~eval_gate:(fun ~assuming:_ -> eval_gate)
    ~rosters ~owner_of_subject:(fun ~subject_key:_ -> Some "maker")
    (P.envelope producer)

let wake_names effects = List.filter_map (function
  | Patchbay_engine.Wake_keeper {keeper_name; _} -> Some keeper_name
  | Withheld_from_keeper _ | Withheld_goal_links_unread _ | Withheld_delivery_unread _ | Withheld_no_member _
  | Withheld_loop _ | Withheld_quorum_short _ | Withheld_gate_unread _ | Withheld_gate_shut _ | Passed_on _
  | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_panel_deliberate _ | Trigger_patch_walk _ -> None) effects
let check_wakes label names effects = Alcotest.(check (list string)) label names (wake_names effects)
let task ?(goals = []) ~actor task_id move =
  let move_name = match move with
    | P.Created -> "created"
    | P.Submitted _ -> "submitted"
    | P.Transitioned transition -> S.task_transition_to_string transition in
  let revision = task_id ^ "-" ^ move_name in
  P.Task_moved { event_id = "event-" ^ revision; task_id; move; goals = P.Goals_linked goals;
    revision_digest = "revision-" ^ revision; actor = Some actor }
let judged ?(goals = []) ~task_id ~producer outcome =
  P.Verdict_given {event_id = "verdict-" ^ task_id; task_id;
    verification_id = "verification-" ^ task_id; verdict = outcome; flaw_progress = None;
    goals = P.Goals_linked goals; producer = Some producer; actor = Some "verifier-run"}
let tool tool_name =
  P.Tool_settled {event_id = "tool-" ^ tool_name; tool_name; outcome = P.Succeeded; actor = Some "maker"}

(* Each collection needs a separate wire for the original question. *)
let check_panel_flow ~order (plan : Panel_seat_graph.plan) =
  let open Panel_seat_graph in
  let check_call (model : model) =
    Alcotest.(check string) "use the selected workspace order" order model.order;
    Alcotest.(check bool) "no web access by default" false model.web_tools
  in
  let check_sources label expected actual =
    Alcotest.(check (list string)) label (List.sort String.compare expected)
      (List.sort String.compare actual)
  in
  match plan.waves with
  | [ [{kind = Input; id = question; _}]; replies;
      [{kind = Collect required; id = answers; inputs = sources}]; comparisons;
      [{kind = Collect 1; id = brief; inputs = findings}];
      [{kind = Model writer; id = final; inputs = prompt}];
      [{kind = Output; id = output; inputs = published}] ] ->
      let read (step : step) =
        (match step.kind with
         | Model model -> check_call model
         | Input | Collect _ | Compare _ | Output -> Alcotest.fail "expected an independent model");
        check_sources "each independent model gets just the question" [question] step.inputs;
        step.id
      in
      let compare_answers (step : step) =
        (match step.kind with
         | Compare model -> check_call model
         | Input | Collect _ | Model _ | Output -> Alcotest.fail "expected a structured comparison");
        check_sources "each comparison gets the same collected answers" [answers] step.inputs;
        step.id
      in
      Alcotest.(check int) "three independent model calls" 3 (List.length replies);
      check_sources "a comparison sees the question and all responders"
        (question :: List.map read replies) sources;
      check_sources "the final model sees the question and all comparisons"
        (question :: List.map compare_answers comparisons) findings;
      check_call writer;
      check_sources "the writer reads the collected comparisons" [brief] prompt;
      check_sources "only the writer's answer is published" [final] published;
      Alcotest.(check string) "the output receives that answer" output plan.output_id;
      Some (required, List.length comparisons)
  | _ -> None

let test_panel_templates_run_their_own_questions () =
  let module W = Patchbay_panel_wiring in
  let patches = List.filter_map (fun (doc : Patchbay_toml.patch_doc) ->
    if List.is_empty (W.presets ~utilities:doc.utilities) then None
    else Some {doc with enabled = true}) shipped_patches in
  if List.is_empty patches then Alcotest.fail "no panel template to exercise";
  let route (step : Patchbay_engine.step) event =
    step ~patches ~rosters:[]
      ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
      ~owner_of_subject:(fun ~subject_key:_ -> None) (P.envelope event)
  in
  let trigger = route Patchbay_engine.step_trigger in
  let ask board move =
    trigger (P.Board_moved { event_id = "asked"; board = Some board;
      post_id = "question"; move; actor = Some "writer" })
  in
  let check_delivery (doc : Patchbay_toml.patch_doc) preset ending port =
    let expected = List.filter_map (fun (c : S.cable) ->
      match c.to_jack.target with
      | FC.Mod_keeper keeper when FC.equal_module_addr c.from_jack.owner (FC.Mod_panel preset)
        && FC.equal_out_port c.from_jack.port port -> Some keeper
      | _ -> None) doc.cables in
    let event = P.Panel_finished { event_id = "ended"; preset; subject_key = "question";
      ending; run_id = "run-1"; evidence_digest = "digest-1" } in
    match route (Patchbay_engine.step_panel_end ~patch_id:doc.id) event with
    | [Patchbay_engine.Wake_keeper { patch_id; keeper_name; also_via = []; _ }] ->
        Alcotest.(check (pair string (list string))) "only the requesting patch tells the wired recipient"
          (doc.id, expected) (patch_id, [keeper_name])
    | _ -> Alcotest.failf "expected one delivery from %s" doc.id
  in
  let check_question (doc : Patchbay_toml.patch_doc) (board, preset) =
    match ask board P.Post_published with
    | [Patchbay_engine.Trigger_panel_deliberate { patch_id; wiring; _ }] ->
        Alcotest.(check string) "only the chosen panel starts" doc.id patch_id;
        Alcotest.(check bool) "the request reaches the wired panel" true
          (FC.equal_slug preset (W.preset wiring));
        let order = "my-order" in
        let example = match W.plan ~default_order:(Some order) wiring with
         | Error error -> Alcotest.fail (Panel_seat_graph.error_to_string error)
         | Ok plan -> check_panel_flow ~order plan in
        Alcotest.(check bool) "the same question has no invented order" true
          (Result.is_error (W.plan ~default_order:None wiring));
        Alcotest.(check bool) "a comment asks no question" true
          (List.is_empty (ask board (P.Comment_published {comment_id = "reply"})));
        check_delivery doc preset P.Settled FC.Out_panel_settled;
        check_delivery doc preset P.Degraded FC.Out_panel_degraded;
        example
    | _ -> Alcotest.failf "the post must start just the panel of %s" doc.id
  in
  let examples = List.concat_map (fun (doc : Patchbay_toml.patch_doc) ->
    let questions = List.filter_map (fun (c : S.cable) ->
      match c.from_jack.owner, c.from_jack.port, c.to_jack.target, c.to_jack.port with
      | FC.Mod_board (FC.Sub_board board), FC.Out_board_post_published,
        FC.Mod_panel preset, FC.In_panel_deliberate -> Some (board, preset)
      | _ -> None) doc.cables in
    if List.is_empty questions then Alcotest.failf "%s has no question input" doc.id;
    List.filter_map (check_question doc) questions) patches in
  List.iter (fun (minimum, comparisons) ->
    Alcotest.(check bool) (Printf.sprintf "can run %d comparisons after %d answers" comparisons minimum)
      true (List.mem (minimum, comparisons) examples)) [1, 1; 2, 2; 1, 6];
  Alcotest.(check bool) "other boards do not ask a panel" true
    (List.is_empty (ask (slug "elsewhere") P.Post_published));
  Alcotest.(check bool) "a task submission does not start a panel" true
    (List.is_empty (trigger (task ~actor:"writer" "task-1" (P.Submitted None))))

let test_visual_review_is_explicit_and_independent () =
  let route people event =
    route_preset "preset-visual-review"
      [roster "visual-reviewers" people; roster "visual-leads" ["lead"]] event in
  let request ?(goals = ["visual-review"]) move =
    task ~goals ~actor:"maker" "task-review" move in
  let send = route ["maker"; "critic"] in
  check_wakes "a scoped request skips its creator" ["critic"] (send (request P.Created));
  check_wakes "the requester alone cannot take the review" []
    (route ["maker"] (request P.Created));
  check_wakes "ordinary work is left alone" [] (send (request ~goals:[] P.Created));
  check_wakes "a different goal does not opt in" []
    (send (request ~goals:["product-growth"] P.Created));
  check_wakes "submitting the report does not start a second review" []
    (send (request (P.Submitted None)));
  check_wakes "a rejected report does not trigger an implementation change" []
    (send (judged ~goals:["visual-review"] ~task_id:"task-review" ~producer:"critic" S.Verdict_rejected));
  check_wakes "only an accepted report reaches the lead" ["lead"]
    (send (judged ~goals:["visual-review"] ~task_id:"task-review" ~producer:"critic" S.Verdict_approved));
  check_wakes "a reviewer shipping a feature is not a report" []
    (send (judged ~goals:["product-growth"] ~task_id:"feature" ~producer:"critic" S.Verdict_approved));
  match wake_names (route ["critic"; "reader"; "maker"] (request P.Created)) with
  | ["critic"] | ["reader"] -> ()
  | _ -> Alcotest.fail "expected precisely one other reviewer"

let test_starter_returns_the_producers_verdict () =
  let groups = [roster "builders" ["maker"]; roster "reviewers" ["reviewer"]] in
  let fx = route_preset "preset-starter-handoff" groups
      (task ~actor:"maker" "task-1" (P.Submitted None)) in
  check_wakes "submission reaches review" ["reviewer"] fx;
  let fx = route_preset "preset-starter-handoff" groups
      (judged ~task_id:"task-1" ~producer:"maker" S.Verdict_rejected) in
  check_wakes "the submitted work's rejection returns to its maker" ["maker"] fx

let test_board_post_success_notifies_audit_and_radar () =
  let groups = [roster "security-auditors" ["auditor"]; roster "release-desk" ["release"];
    roster "radar-patrol" ["patrol"]] in
  let post = tool "masc_board_post" in
  let fx = route_preset "preset-tool-safety-audit" groups post in
  check_wakes "successful post reaches the auditor at tick" ["auditor"] fx;
  let fx = route_preset "preset-tool-safety-audit" groups
      (judged ~task_id:"audit-task" ~producer:"auditor" S.Verdict_approved) in
  check_wakes "approval of the auditor's own Task reaches release" ["release"] fx;
  let fx = route_preset "preset-watch-radar" groups post in
  check_wakes "successful tool post reaches patrol" ["patrol"] fx;
  let failed = P.Tool_settled {event_id = "failed-post"; tool_name = "masc_board_post";
    outcome = P.Failed; actor = Some "maker"} in
  List.iter (fun id ->
    let fx = route_preset id groups failed in
    check_wakes "failed post is not a completed publication" [] fx)
    ["preset-tool-safety-audit"; "preset-watch-radar"]

let test_music_independent_tools_and_mix_task_verdict () =
  let groups = [roster "mix-bus" ["maker"]; roster "master-qc" ["qc-a"; "qc-b"]] in
  let step = route_preset "preset-music-studio" groups in
  let fx = step (tool "music_add_phrase") in
  check_wakes "phrase success independently notifies mix" ["maker"] fx;
  let fx = step (tool "music_edit_audio") in
  check_wakes "edit success independently notifies mix" ["maker"] fx;
  let fx = step (task ~actor:"maker" "mix-task" (P.Submitted None)) in
  (* A quorum names the members it picked in an order the event's id turns. *)
  Alcotest.(check (list string)) "submitted mix reaches both mastering reviewers"
    ["qc-a"; "qc-b"] (List.sort String.compare (wake_names fx));
  let fx = step (judged ~task_id:"mix-task" ~producer:"maker" S.Verdict_rejected) in
  check_wakes "mix rejection returns to its producer" ["maker"] fx;
  let fx = step (judged ~task_id:"mix-task" ~producer:"maker" S.Verdict_approved) in
  Alcotest.(check bool) "approved mix refreshes the bounce add-on" true
    (List.exists (function
      | Patchbay_engine.Trigger_addon_refresh {run_id; installation_id; _} ->
        String.equal run_id "studio" && String.equal installation_id "master-deck"
      | Wake_keeper _ | Withheld_from_keeper _ | Withheld_goal_links_unread _
      | Withheld_delivery_unread _ | Withheld_no_member _ | Withheld_loop _ | Withheld_quorum_short _
      | Withheld_gate_unread _ | Withheld_gate_shut _ | Passed_on _
      | Trigger_addon_act _ | Trigger_panel_deliberate _ | Trigger_patch_walk _ -> false) fx)

(* What a step delivers or keeps back. That the event went on through a
   Gate or a Switch is a line of its own on the cable into it. *)
let beyond_utilities effects = List.filter (function
  | Patchbay_engine.Passed_on _ -> false
  | Wake_keeper _ | Withheld_from_keeper _ | Withheld_goal_links_unread _
  | Withheld_delivery_unread _ | Withheld_no_member _ | Withheld_loop _ | Withheld_quorum_short _
  | Withheld_gate_unread _ | Withheld_gate_shut _
  | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_panel_deliberate _ | Trigger_patch_walk _ -> true) effects

let check_only_wake label keeper mode effects =
  match beyond_utilities effects with
  | [Patchbay_engine.Wake_keeper {keeper_name; wake; _}] ->
      Alcotest.(check (pair string string)) label
        (keeper, FC.wake_mode_to_string mode) (keeper_name, FC.wake_mode_to_string wake)
  | _ -> Alcotest.failf "%s: expected exactly one Keeper wake" label

let test_addon_triage_verdict_switch () =
  let triage = roster "triage-analysts" ["maker"] in
  let anomaly = P.Addon_output_committed {
    event_id = "anomaly-1"; run_id = "telemetry";
    installation_id = "metrics-probe"; output_id = "anomaly_detected";
    output_ref = {kind = FC.Addon_output_ref; id = "telemetry/metrics-probe:anomaly_detected";
      revision_digest = "sample-1"} } in
  let fx = route_preset "preset-addon-bidirectional" [triage] anomaly in
  check_only_wake "an anomaly starts triage" "maker" FC.Wake_now fx;
  (* A recheck belongs to the busy owner even when another analyst is idle. *)
  let step = route_preset "preset-addon-bidirectional"
      [{triage with members = ["maker", Patchbay_engine.Member_busy; "other", Member_idle]}] in
  let fx = step (task ~actor:"maker" "triage-task" (P.Submitted None)) in
  Alcotest.(check int) "submission alone takes neither branch" 0 (List.length fx);
  let decide outcome = step (judged ~task_id:"triage-task" ~producer:"maker" outcome) in
  let fx = decide S.Verdict_rejected in
  check_only_wake "a rejection returns to the triage owner" "maker" FC.Wake_now fx;
  match beyond_utilities (decide S.Verdict_approved) with
  | [Patchbay_engine.Trigger_addon_refresh {run_id; installation_id; _}] ->
      Alcotest.(check (pair string string)) "approval refreshes the originating probe"
        ("telemetry", "metrics-probe") (run_id, installation_id)
  | _ -> Alcotest.fail "approval must only refresh the probe"

let test_tool_failure_rescue_gate () =
  let step status event =
    let incident : Patchbay_engine.group_roster =
      {group_id = slug "incident-group"; members = ["responder", status]} in
    let eval_gate = function
      | S.Gate_group_has_idle group ->
          if FC.equal_slug group incident.group_id && status = Patchbay_engine.Member_idle
          then Patchbay_engine.Gate_opens else Patchbay_engine.Gate_shuts
      | _ -> Alcotest.fail "expected the incident group's idle gate" in
    route_preset ~eval_gate "preset-tool-tapout-rescue"
      [incident; roster "ops-chronicle" ["scribe"]] event in
  let failed = P.Tool_settled {event_id = "failed-act"; tool_name = "masc_lane_act";
    outcome = P.Failed; actor = Some "maker"} in
  (match step Member_busy failed with
   | [Patchbay_engine.Withheld_gate_shut {cable_id; _}] ->
       Alcotest.(check string) "a closed gate wakes no one and says so on the cable into it"
         "act-fail-gate" cable_id
   | _ -> Alcotest.fail "a closed gate leaves one line: its condition was shut");
  check_only_wake "an idle responder gets an immediate rescue" "responder" FC.Wake_now
    (step Member_idle failed);
  Alcotest.(check int) "a successful action needs no rescue" 0
    (List.length (step Member_idle (tool "masc_lane_act")));
  check_only_wake "a successful transition is carried to the chronicle" "scribe" FC.Wake_carry
    (step Member_busy (tool "masc_transition"))

let test_broadcast_station_routes_media_speech_and_qc () =
  let groups = [
    roster "broadcast-producers" ["maker"];
    roster "broadcast-directors" ["director"];
    roster "broadcast-hosts" ["host"];

    roster "broadcast-editors" ["editor"];
  ] in
  let step = route_preset "preset-broadcast-station" groups in
  let request ~event_id ~output_id ~revision_digest = P.Addon_output_committed {
    event_id; run_id = "radio"; installation_id = "radio"; output_id;
    output_ref = {kind = FC.Addon_output_ref; id = "radio/radio:" ^ output_id; revision_digest} } in
  check_wakes "generated media wakes a host" ["host"] (step (tool "radio_generate"));
  check_wakes "stage cue wakes a host" ["host"] (step (tool "radio_cue"));
  check_wakes "a tool result alone does not open the panel" [] (step (tool "radio_speak"));
  check_wakes "submitted copy goes to the editor" ["editor"]
    (step (request ~event_id:"radio-script-1" ~output_id:"script_review" ~revision_digest:"script-1"));
  check_wakes "producer submission reaches director review" ["director"]
    (step (task ~actor:"maker" "show-task" (P.Submitted None)));
  check_wakes "rejection returns to the producer" ["maker"]
    (step (judged ~task_id:"show-task" ~producer:"maker" S.Verdict_rejected));
  Alcotest.(check bool) "approval refreshes the radio add-on" true
    (List.exists (function
      | Patchbay_engine.Trigger_addon_refresh {run_id; installation_id; _} ->
        String.equal run_id "radio" && String.equal installation_id "radio"
      | Wake_keeper _ | Withheld_from_keeper _ | Withheld_goal_links_unread _
      | Withheld_delivery_unread _ | Withheld_no_member _ | Withheld_loop _ | Withheld_quorum_short _
      | Withheld_gate_unread _ | Withheld_gate_shut _ | Passed_on _
      | Trigger_addon_act _ | Trigger_panel_deliberate _ | Trigger_patch_walk _ -> false)
      (step (judged ~task_id:"show-task" ~producer:"maker" S.Verdict_approved)))

let script_judge = "preset-radio-script-judge"

let test_script_judge_answers_the_radio () =
  let radio = Lane_addon_manifest.load ~path:"../addons/radio/lane.toml"
    |> Result.fold ~ok:Fun.id ~error:(fun error -> Alcotest.fail (Lane_addon_manifest.error_to_string error)) in
  Alcotest.(check bool) "its questions may take more than one answer of the worker" true
    (radio.host_request_listing = Masc.Lane_addon_types.Pages);
  match radio.exact_outputs with
  | [ output ] ->
      let asked installation_id = P.Addon_exact_requested {
        event_id = "asked"; run_id = "radio"; installation_id; output_id = output.name;
        request_id = "script-1-1";
        request_ref = {kind = FC.Exact_request_ref; id = "radio/radio:script-1-1"; revision_digest = "asked"} } in
      (match route_preset script_judge [] (asked "radio") with
       | [Patchbay_engine.Trigger_patch_walk _] -> ()
       | _ -> Alcotest.fail "a script is judged by one walk, and nobody else is told");
      Alcotest.(check int) "another station is not its business" 0
        (List.length (route_preset script_judge [] (asked "another")))
  | outputs -> Alcotest.failf "the radio asks one question, not %d" (List.length outputs)

(* masc runs without the radio: no producer rings the judge's jack then, and
   the patches beside it carry their events as they do alone. *)
let test_patches_beside_the_script_judge () =
  let groups = [roster "workers" ["w1"]] in
  let woken patches producer =
    Patchbay_engine.step_trigger ~patches ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
      ~rosters:groups ~owner_of_subject:(fun ~subject_key:_ -> None) (P.envelope producer)
    |> wake_names in
  List.iter (fun (what, expected, producer) ->
      let alone = woken [make_and_review ()] producer in
      Alcotest.(check (list string)) what expected alone;
      Alcotest.(check (list string)) (what ^ ", beside the judge") alone
        (woken [preset script_judge; make_and_review ()] producer))
    [ "a new Task", ["w1"], created ~created_by:"coordinator" "task-2";
      "an approval", ["coordinator"], verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_approved ]

(* The outputs that stand for a person who has not chosen yet press nobody. *)
let test_design_studio_routes_choices_and_releases () =
  let groups = [roster "design-builders" ["builder-a"; "builder-b"];
    roster "design-users" ["app"; "shop"]] in
  let woken_by output_id =
    route_preset "preset-design-studio" groups (P.Addon_output_committed {
      event_id = "design-" ^ output_id; run_id = "design-studio";
      installation_id = "design-studio"; output_id;
      output_ref = {kind = FC.Addon_output_ref; id = "design-studio/design-studio:" ^ output_id;
        revision_digest = output_id ^ "-1"} })
    |> wake_names |> List.sort String.compare in
  (match woken_by "picks" with
   | [("builder-a" | "builder-b")] -> ()
   | names -> Alcotest.failf "a choice is built by one builder, not by [%s]" (String.concat "; " names));
  Alcotest.(check (list string)) "a release reaches every repository" ["app"; "shop"] (woken_by "releases");
  List.iter (fun output -> Alcotest.(check (list string)) (output ^ " wakes nobody") [] (woken_by output))
    ["drafts"; "to_choose"]

let () =
  Alcotest.run "Patchbay_templates"
    [
      ( "shipped",
        [
          Alcotest.test_case "every template reads" `Quick
            test_every_template_reads;
          Alcotest.test_case "every template saves as a patch" `Quick
            test_every_template_saves_as_a_patch;
          Alcotest.test_case "every cable starts from a jack a producer rings"
            `Quick test_every_cable_starts_from_a_ringing_jack;
          Alcotest.test_case "add-on cables start from outputs their package declares"
            `Quick test_add_on_cables_start_from_declared_outputs;
          Alcotest.test_case "approval without changing channel wiring" `Quick
            test_approval_template_keeps_the_existing_channel_routes;
          Alcotest.test_case "every template ships turned off" `Quick
            test_every_template_ships_turned_off;
          Alcotest.test_case "templates are read in place" `Quick
            test_templates_are_read_in_place;
        ] );
      ( "preset event paths", [
          Alcotest.test_case "visual review of explicitly requested work" `Quick
            test_visual_review_is_explicit_and_independent;
          Alcotest.test_case "starter returns producer verdict" `Quick test_starter_returns_the_producers_verdict;
          Alcotest.test_case "successful Board-post tool paths" `Quick test_board_post_success_notifies_audit_and_radar;
          Alcotest.test_case "music tools and mix task verdict" `Quick test_music_independent_tools_and_mix_task_verdict;
          Alcotest.test_case "add-on triage verdict switch" `Quick test_addon_triage_verdict_switch;
          Alcotest.test_case "tool failure rescue gate" `Quick test_tool_failure_rescue_gate;
          Alcotest.test_case "broadcast station requests, media, speech, and QC" `Quick
            test_broadcast_station_routes_media_speech_and_qc;
          Alcotest.test_case "a radio script is judged by one walk" `Quick
            test_script_judge_answers_the_radio;
          Alcotest.test_case "patches beside the script judge" `Quick
            test_patches_beside_the_script_judge;
          Alcotest.test_case "Design Studio choices and releases" `Quick
            test_design_studio_routes_choices_and_releases;
        ] );
      ( "scan",
        [
          Alcotest.test_case "each panel template runs its own board question with default orders"
            `Quick test_panel_templates_run_their_own_questions;
          Alcotest.test_case "reports what it cannot offer" `Quick
            test_scan_reports_what_it_cannot_offer;
          Alcotest.test_case "sorts templates by id" `Quick
            test_scan_sorts_templates_by_id;
          Alcotest.test_case "reads folder templates" `Quick
            test_scan_reads_folder_templates;
          Alcotest.test_case "reads template cards" `Quick
            test_scan_reads_template_cards;
          Alcotest.test_case "a card file it cannot read is refused by kind" `Quick
            test_card_refuses_what_it_cannot_read;
        ] );
      ( "make-and-review",
        [
          Alcotest.test_case "a Task the coordinator creates wakes an idle worker"
            `Quick test_a_task_the_coordinator_creates_wakes_an_idle_worker;
          Alcotest.test_case "a Task another Keeper creates wakes no one" `Quick
            test_a_task_another_keeper_creates_wakes_no_one;
          Alcotest.test_case "a Task with no creator wakes no one" `Quick
            test_a_task_with_no_creator_wakes_no_one;
          Alcotest.test_case "an approval wakes the coordinator" `Quick
            test_approval_wakes_the_coordinator;
          Alcotest.test_case "a rejection wakes no one through the patch"
            `Quick test_rejection_wakes_no_one_through_the_patch;
          Alcotest.test_case "an approval outside the group wakes no one"
            `Quick test_approval_outside_the_group_wakes_no_one;
        ] );
      ( "query",
        [
          Alcotest.test_case "Query.patchbay offers the shipped templates"
            `Quick test_query_offers_the_shipped_templates;
        ] );
    ]
