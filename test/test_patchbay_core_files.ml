open Test_patchbay_core_fixture

let must_addr raw =
  match Patchbay_first_class.parse_module_addr raw with
  | Ok addr -> addr
  | Error msg -> Alcotest.failf "module address %S: %s" raw msg

let test_patchbay_toml_round_trip () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let doc : Patchbay_toml.patch_doc =
    {
      id = "build-review-loop";
      name = "빌드-리뷰 루프";
      description = "Full round-trip with \"quotes\"\nand newline";
      enabled = true;
      authority = Patchbay_toml.Operator_authority;
      archetype = None;
      walks = [];
      judges = [];
      outside_text = [];
      cover = None;
      mounted =
        [
          must_addr "tool:hourly";
          must_addr "goal:g-42";
        ];
      bays =
        [
          {
            id = must_id "intake";
            title = "입구 \"quoted\"";
            modules = [ must_addr "group:builders"; must_addr "domain:tasks" ];
          };
          {
            id = must_id "review";
            title = "review";
            modules = [ must_addr "group:reviewers" ];
          };
        ];
      utilities = [];
      cables =
        [
          make_cable ~id:"submit-to-review"
            ~from_owner:(Patchbay_first_class.Mod_group builders)
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group reviewers)
            ~to_port:Patchbay_first_class.In_group_dispatch_one
            ~wake:Patchbay_first_class.Wake_now
            ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref)
            ~exclude_actor:true ();
          make_cable ~id:"reject-to-owner"
            ~from_owner:(Patchbay_first_class.Mod_group reviewers)
            ~from_port:Patchbay_first_class.Out_verdict_rejected
            ~to_target:(Patchbay_first_class.Mod_group builders)
            ~to_port:Patchbay_first_class.In_group_route_owner
            ~wake:Patchbay_first_class.Wake_now
            ~filter:
              (Patchbay_signal.Filter_verdict Patchbay_signal.Verdict_rejected)
            ~exclude_actor:true ();
          make_cable ~id:"addon-to-alice"
            ~from_owner:
              (Patchbay_first_class.Mod_addon
                 { run_id = "run1"; installation_id = "wkbl" })
            ~from_port:(Patchbay_first_class.Out_addon_output "boxscore")
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox
            ~wake:Patchbay_first_class.Wake_carry ~exclude_actor:false ();
          make_cable ~id:"domain-to-broadcast"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group builders)
            ~to_port:Patchbay_first_class.In_group_broadcast
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false ();
        ];
    }
  in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"build-review-loop" rendered in
  let rerendered = Patchbay_toml.to_toml_string reparsed in
  Alcotest.(check string) "canonical toml stable" rendered rerendered;
  Alcotest.(check (list string))
    "mounted kept in order"
    [ "tool:hourly"; "goal:g-42" ]
    (List.map Patchbay_first_class.module_addr_to_string reparsed.mounted);
  Alcotest.(check (list (triple string string (list string))))
    "bays kept in order"
    [
      ("intake", "입구 \"quoted\"", [ "group:builders"; "domain:tasks" ]);
      ("review", "review", [ "group:reviewers" ]);
    ]
    (List.map
       (fun (bay : Patchbay_bay_layout.bay_pin) ->
         ( Patchbay_first_class.slug_to_string bay.id,
           bay.title,
           List.map Patchbay_first_class.module_addr_to_string bay.modules ))
       reparsed.bays);
  Alcotest.(check int) "cables count" 4 (List.length reparsed.cables)

let test_scan_refuses_persisted_unproduced_jacks () =
  with_temp_dir (fun config_root ->
    Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
    let write id source =
      let toml = Printf.sprintf
          "[patch]\nname = %S\n[[cables]]\nid = \"input\"\nfrom = %S\nto = \"keeper:reader.in.inbox\"\n" id source in
      Out_channel.with_open_bin (Patchbay_toml.patch_file_path ~config_root ~id)
        (fun file -> output_string file toml) in
    let retired = [
      "schedule-failed", "schedule:hours.out.failed";
      "connector", "connector:slack.out.message_received";
      "artifacts", "domain:artifacts.out.artifact_published";
      "candle", "domain:candle.out.payout_recorded";
      "keeper-artifact", "keeper:reporter.out.artifact_published";
      "group-artifact", "group:desk.out.artifact_published" ] in
    write "submitted" "domain:tasks.out.task_submitted";
    write "scheduled" "schedule:hours.out.tick";
    List.iter (fun (id, source) -> write id source) retired;
    let scan = Patchbay_toml.scan_dir ~config_root in
    Alcotest.(check (list string)) "the produced jacks load" ["scheduled"; "submitted"]
      (List.sort String.compare
        (List.map (fun (patch : Patchbay_toml.patch_doc) -> patch.id) scan.active_patches));
    Alcotest.(check (list string)) "each refused endpoint identifies its saved patch"
      (List.sort String.compare (List.map fst retired))
      (List.sort String.compare (List.map (fun (row : Patchbay_toml.refused_patch) ->
         Alcotest.(check bool) "an invalid endpoint is a schema refusal" true
           (row.reason = Patchbay_toml.Refused_invalid_schema);
         row.id_or_file) scan.refused_patches)))

(* A cable whose [from] or [to] is no jack of the grammar. *)
let expect_unknown_jack label toml =
  match Patchbay_toml.parse_toml ~id:"bad-jack" toml with
  | Error (Patchbay_toml.Unknown_jack _) -> ()
  | Error other ->
      Alcotest.failf "%s: expected Unknown_jack, got %s" label
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.failf "%s: expected Unknown_jack, got Ok" label

let test_patchbay_toml_strict_rejections () =
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"p1" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  expect_schema "unknown top-level key" "[patch]\nname = \"x\"\n[foo]\na = 1\n";
  expect_schema "embedded patch id" "[patch]\nid = \"p1\"\nname = \"x\"\n";
  expect_schema "unknown patch key" "[patch]\nname = \"x\"\nextra = 1\n";
  expect_schema "mounted is not an array"
    "[patch]\nname = \"x\"\nmounted = \"keeper:a\"\n";
  expect_schema "mounted address does not parse"
    "[patch]\nname = \"x\"\nmounted = [\"nowhere:a\"]\n";
  expect_schema "mounted names a module twice"
    "[patch]\nname = \"x\"\nmounted = [\"keeper:a\", \"keeper:a\"]\n";
  expect_schema "unknown bay key"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:a\"]\nwidth = 2\n";
  expect_schema "bay without modules"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = []\n";
  expect_schema "bay id is not a slug"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"Bay One\"\nmodules = [\"keeper:a\"]\n";
  expect_schema "two bays share an id"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:a\"]\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:b\"]\n";
  expect_schema "a module pinned in two bays"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b1\"\nmodules = [\"keeper:a\"]\n[[bays]]\nid = \"b2\"\nmodules = [\"keeper:a\"]\n";
  expect_schema "bays is a plain table"
    "[patch]\nname = \"x\"\n[bays]\nid = \"b\"\n";
  (* A walk card and a walk cable name a walk the patch declares. *)
  expect_schema "a mounted walk the patch does not declare"
    "[patch]\nname = \"x\"\nmounted = [\"walk:imp-guest\"]\n";
  expect_schema "a bay walk the patch does not declare"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"walk:imp-guest\"]\n";
  expect_schema "a walk cable in a patch without operator authority"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"walk:imp-guest.in.run\"\n";
  (match
     Patchbay_toml.parse_toml ~id:"p1"
       "[patch]\nname = \"x\"\noperator_authority = true\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"walk:imp-guest.in.run\"\n"
   with
  | Error
      (Patchbay_toml.Invalid_graph
        [
          Patchbay_signal.Invalid_jack
            {
              cable_id = "c";
              error = Patchbay_first_class.Undeclared_walk { walk_id = "imp-guest" };
            };
        ]) ->
      ()
  | Error other ->
      Alcotest.failf "a cable into an undeclared walk: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a cable into an undeclared walk was accepted");
  (* The keys a patch already had stay readable next to the new ones. *)
  (match
     Patchbay_toml.parse_toml ~id:"p1"
       "[patch]\nname = \"x\"\narchetype = \"pipeline\"\ncover = \"it-studio\"\nmounted = [\"keeper:a\"]\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:b\"]\n"
   with
  | Ok doc ->
      Alcotest.(check int) "mounted next to archetype and cover" 1
        (List.length doc.mounted);
      Alcotest.(check int) "bays next to archetype and cover" 1
        (List.length doc.bays)
  | Error err ->
      Alcotest.failf "archetype, cover, mounted and bays together: %s"
        (Patchbay_toml.parse_error_to_string err));
  expect_schema "unknown cable key"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"keeper:a.in.inbox\"\nbogus = 1\n";
  expect_unknown_jack "bad jack prefix"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"unknown:x.out.all\"\nto = \"keeper:a.in.inbox\"\n";
  expect_schema "unknown wake mode"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.all\"\nto = \"keeper:a.in.inbox\"\nwake = \"later\"\n"

let test_patchbay_two_tier_authority () =
  let base_doc : Patchbay_toml.patch_doc =
    {
      id = "group-patch";
      name = "Group patch";
      description = "";
      enabled = true;
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      judges = [];
      outside_text = [];
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"c1"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let protected_doc = { base_doc with authority = Patchbay_toml.Operator_authority } in
  let keeper = Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice") in
  let op = Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator") in
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:base_doc
   with
  | Ok (_ : Patchbay_toml.patch_doc) -> ()
  | Error e ->
      Alcotest.failf "keeper should save ordinary patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:{ base_doc with authority = Patchbay_toml.Operator_authority }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not set operator_authority = true");
  (match
     authorize_write ~caller:op ~existing:None
       ~candidate:protected_doc
   with
  | Ok (_ : Patchbay_toml.patch_doc) -> ()
  | Error e ->
      Alcotest.failf "operator should save an operator_authority patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     authorize_write ~caller:keeper
       ~existing:(Some protected_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not disable/overwrite operator patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:protected_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete operator patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:base_doc with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "keeper should delete unprotected patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  let act_cable =
    make_cable ~id:"act-1"
      ~from_owner:Patchbay_first_class.Mod_verifier
      ~from_port:Patchbay_first_class.Out_verdict_approved
      ~to_target:
        (Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" })
      ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ()
  in
  let unauth_act_doc = { base_doc with cables = [ act_cable ] } in
  let auth_act_doc =
    { base_doc with authority = Patchbay_toml.Operator_authority; cables = [ act_cable ] }
  in
  Alcotest.(check bool)
    "base doc has no addon act cable" false
    (Patchbay_toml.needs_operator_authority base_doc);
  Alcotest.(check bool)
    "act doc has addon act cable" true
    (Patchbay_toml.needs_operator_authority auth_act_doc);
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act without operator_authority");
  (match
     authorize_write ~caller:keeper ~existing:None
       ~candidate:auth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act with operator_authority");
  (match
     authorize_write ~caller:op ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ ->
      Alcotest.fail
        "operator must set operator_authority = true when adding in.act");
  (match
     authorize_write ~caller:op ~existing:None
       ~candidate:auth_act_doc
   with
  | Ok (_ : Patchbay_toml.patch_doc) -> ()
  | Error e ->
      Alcotest.failf "operator should save in.act patch with authority: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     authorize_write ~caller:keeper ~existing:(Some auth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not modify existing in.act patch");
  (match
     authorize_write ~caller:keeper
       ~existing:(Some unauth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "is_protected must guard existing in.act even when flag false");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:auth_act_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete existing in.act patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:unauth_act_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete unflagged in.act patch");
  with_temp_dir (fun config_root ->
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None
           base_doc
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save_atomic failed: %s"
            (save_error_text err));
      let path =
        Patchbay_toml.patch_file_path ~config_root ~id:"group-patch"
      in
      let loaded = must_parse_patch ~id:"group-patch" (Fs_compat.load_file path) in
      Alcotest.(check string) "loaded name" "Group patch" loaded.name)

let test_patchbay_toml_tool_and_addon_jacks () =
  let raw =
    {|
[patch]
name = "Tool and bidirectional addon wiring"
operator_authority = true

[[cables]]
id = "tool-refresh"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-called-audit"
from = "tool:masc_transition.out.called"
to = "keeper:auditor.in.inbox"
wake = "carry"
exclude_actor = false

[[cables]]
id = "tool-failed-alert"
from = "tool:masc_transition.out.failed"
to = "keeper:oncall.in.inbox"
wake = "now"
exclude_actor = false

[[cables]]
id = "publish-card-act"
from = "domain:tasks.out.task_submitted"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
exclude_actor = false

[[cables]]
id = "action-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = true
|}
  in
  let doc = must_parse_patch ~id:"tool-addon-wiring" raw in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"tool-addon-wiring" rendered in
  Alcotest.(check string)
    "tool/addon canonical toml stable" rendered
    (Patchbay_toml.to_toml_string reparsed);
  Alcotest.(check int) "5 cables parsed" 5 (List.length reparsed.cables);
  Alcotest.(check bool)
    "needs_operator_authority true" true
    (Patchbay_toml.needs_operator_authority reparsed);
  (* Reject tool: as to_jack.target (output-only module) *)
  (match
     Patchbay_toml.parse_toml ~id:"bad-tool-target"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"tool:masc_transition.in.refresh\"\n"
   with
  | Error (Patchbay_toml.Unknown_jack msg) ->
      Alcotest.(check string)
        "the refusal names the output-only module"
        "[[cables]][0].to: tool:masc_transition is output-only and has no In jacks"
        msg
  | Error other ->
      Alcotest.failf "expected Unknown_jack for a tool in jack, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "expected tool: as to_jack.target to be rejected");
  expect_unknown_jack "blank tool name"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:  .out.called\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_unknown_jack "invalid tool out port"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.task_submitted\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_unknown_jack "blank addon action_completed"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.action_completed: \"\nto = \"keeper:alice.in.inbox\"\n";
  expect_unknown_jack "blank addon act"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.succeeded\"\nto = \"addon:run1/pub.in.act:\"\n";
  (* The jack is one a cable may name, in a patch with operator authority. *)
  (match
     Patchbay_toml.parse_toml ~id:"act-without-authority"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"addon:run1/pub.in.act:publish_card\"\n"
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf
        "in.act without operator_authority: expected Invalid_schema, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "in.act requires operator_authority = true");
  (* A tool's name and an add-on's output id hold no '.'. *)
  expect_unknown_jack "tool name with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:fs.read.out.succeeded\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_unknown_jack "addon output_id with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.report.v1\"\nto = \"keeper:alice.in.inbox\"\n";
  (* in.route_owner sends to the owner of a task, so its source has to carry
     a task pointer. *)
  let route_owner_from source =
    Patchbay_toml.parse_toml ~id:"route-owner"
      (Printf.sprintf
         "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"%s\"\nto = \"group:reviewers.in.route_owner\"\n"
         source)
  in
  (match route_owner_from "group:builders.out.all_idle" with
  | Error
      (Patchbay_toml.Invalid_graph
        [
          Patchbay_signal.Invalid_jack
            {
              cable_id = "c";
              error = Patchbay_first_class.Disjoint_payload_refs _;
            };
        ]) ->
      ()
  | Error other ->
      Alcotest.failf "route_owner without a task pointer: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ ->
      Alcotest.fail "route_owner from a source with no task pointer was accepted");
  (match route_owner_from "domain:tasks.out.task_submitted" with
  | Ok _ -> ()
  | Error err ->
      Alcotest.failf "route_owner from a task source: %s"
        (Patchbay_toml.parse_error_to_string err))

let test_patchbay_toml_archetype_and_cover () =
  (* All 4 closed-sum lane_archetype constructors round-trip *)
  List.iter
    (fun (wire, expected) ->
      match Patchbay_toml.parse_lane_archetype wire with
      | Ok parsed ->
          Alcotest.(check string)
            ("archetype wire " ^ wire) wire
            (Patchbay_toml.lane_archetype_to_string parsed);
          Alcotest.(check bool)
            ("archetype matches " ^ wire) true (parsed = expected)
      | Error msg -> Alcotest.failf "expected archetype '%s': %s" wire msg)
    [
      ("goal", Patchbay_toml.Archetype_goal);
      ("pipeline", Patchbay_toml.Archetype_pipeline);
      ("watch", Patchbay_toml.Archetype_watch);
      ("solo", Patchbay_toml.Archetype_solo);
    ];
  (* Omission round-trip: neither archetype nor cover emitted when None *)
  let minimal = must_parse_patch ~id:"plain" "[patch]\nname = \"Plain\"\n" in
  Alcotest.(check bool) "archetype absent" true (Option.is_none minimal.archetype);
  Alcotest.(check (option string)) "cover absent" None minimal.cover;
  let rendered_min = Patchbay_toml.to_toml_string minimal in
  let has_substr needle hay =
    let nlen = String.length needle in
    let hlen = String.length hay in
    let rec loop i =
      if i + nlen > hlen then
        false
      else if String.equal (String.sub hay i nlen) needle then
        true
      else
        loop (i + 1)
    in
    loop 0
  in
  Alcotest.(check bool)
    "omits archetype when None" false (has_substr "archetype =" rendered_min);
  Alcotest.(check bool)
    "omits cover when None" false (has_substr "cover =" rendered_min);
  (* Valid slugs & root-relative paths round-trip without operator_authority *)
  let valid_covers =
    [
      ("goal", "it-studio");
      ("pipeline", "publishing-house");
      ("watch", "music-studio");
      ("solo", "goal-campaign");
      ("goal", "/assets/covers/it-studio.svg");
      ("pipeline", "/img/foo..bar_1.0-x.png");
      ("solo", "/" ^ String.make 255 'a');
    ]
  in
  List.iter
    (fun (arch_s, cov_s) ->
      let raw =
        Printf.sprintf
          "[patch]\nname = \"Decorated\"\narchetype = \"%s\"\ncover = \"%s\"\n"
          arch_s cov_s
      in
      let doc = must_parse_patch ~id:"decorated" raw in
      Alcotest.(check bool)
        "operator_authority stays false" false
        (Patchbay_toml.has_operator_authority doc);
      Alcotest.(check (option string))
        "archetype string" (Some arch_s)
        (Option.map Patchbay_toml.lane_archetype_to_string doc.archetype);
      Alcotest.(check (option string)) "cover preserved" (Some cov_s) doc.cover;
      let rendered = Patchbay_toml.to_toml_string doc in
      let reparsed = must_parse_patch ~id:"decorated" rendered in
      Alcotest.(check string)
        "canonical toml round-trip" rendered
        (Patchbay_toml.to_toml_string reparsed);
      match
        authorize_write ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice"))
          ~existing:None ~candidate:doc
      with
      | Ok (_ : Patchbay_toml.patch_doc) -> ()
      | Error e ->
          Alcotest.failf "keeper should set archetype/cover: %s"
            (Patchbay_toml.auth_error_to_string e))
    valid_covers;
  (* Invalid covers and archetypes rejected with Invalid_schema *)
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"bad-meta" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected Invalid_schema, got Ok" label
  in
  expect_schema "unknown archetype"
    "[patch]\nname = \"x\"\narchetype = \"daemon\"\n";
  expect_schema "blank archetype" "[patch]\nname = \"x\"\narchetype = \"\"\n";
  expect_schema "non-string archetype"
    "[patch]\nname = \"x\"\narchetype = 1\n";
  expect_schema "non-string cover" "[patch]\nname = \"x\"\ncover = true\n";
  List.iter
    (fun (label, bad_cov) ->
      let raw =
        Printf.sprintf "[patch]\nname = \"x\"\ncover = \"%s\"\n" bad_cov
      in
      expect_schema ("bad cover: " ^ label) raw)
    [
      ("relative parent", "../x");
      ("root parent", "/../x");
      ("mid parent segment", "/a/../b.png");
      ("trailing parent segment", "/a/..");
      ("protocol-relative", "//evil/a.png");
      ("mid double slash", "/a//b.png");
      ("bare root slash", "/");
      ("https scheme", "https://evil.example/x.png");
      ("http scheme", "http://evil.example/x.png");
      ("javascript scheme", "javascript:alert(1)");
      ("data scheme", "data:image/png;base64,AA");
      ("empty", "");
      ("blank whitespace", "   ");
      ("space in path", "/a b.png");
      ("query string", "/a.png?x=1");
      ("uppercase slug", "ItStudio");
      ("slug over 64", String.make 65 'a');
      ("path over 256", "/" ^ String.make 256 'a');
    ]

(* #58026: save_atomic refuses cables whose source jack has no runtime
   producer (tool:<name>.out.called) with a typed Save_unproduced_cables
   error, while scan_dir/parse_toml still load pre-existing files on disk and
   produced, board, engine and utility jacks still save. *)
let test_save_atomic_refuses_unproduced_cables () =
  let module FC = Patchbay_first_class in
  let make_doc ?(operator_authority = false) ?(utilities = []) ~id cables :
      Patchbay_toml.patch_doc =
    {
      id;
      name = "Dead cable check";
      description = "";
      enabled = true;
      authority =
        (if operator_authority then Patchbay_toml.Operator_authority
         else Patchbay_toml.Shared);
      archetype = None;
      walks = [];
      judges = [];
      outside_text = [];
      cover = None;
      mounted = [];
      bays = [];
      utilities;
      cables;
    }
  in
  let called_cable =
    make_cable ~id:"c-tool-called" ~from_owner:(FC.Mod_tool "masc_transition")
      ~from_port:FC.Out_tool_called ~to_target:(FC.Mod_keeper "alice")
      ~to_port:FC.In_keeper_inbox ()
  in
  let rfc = must_id "rfc" in
  let board_cables =
    [
      make_cable ~id:"c-board-post" ~from_owner:(FC.Mod_board (FC.Sub_board rfc))
        ~from_port:FC.Out_board_post_published ~to_target:(FC.Mod_keeper "alice")
        ~to_port:FC.In_keeper_inbox ();
      make_cable ~id:"c-board-comment"
        ~from_owner:(FC.Mod_board (FC.Sub_board rfc))
        ~from_port:FC.Out_board_comment_published
        ~to_target:(FC.Mod_keeper "alice") ~to_port:FC.In_keeper_inbox ();
      make_cable ~id:"c-board-upvote"
        ~from_owner:(FC.Mod_board (FC.Sub_board rfc))
        ~from_port:FC.Out_board_upvoted ~to_target:(FC.Mod_keeper "alice")
        ~to_port:FC.In_keeper_inbox ();
      make_cable ~id:"c-board-all" ~from_owner:(FC.Mod_board FC.All_boards)
        ~from_port:FC.Out_all ~to_target:(FC.Mod_keeper "alice")
        ~to_port:FC.In_keeper_inbox ();
    ]
  in
  let expect_unproduced ~label expected_pairs result =
    match result with
    | Error (Patchbay_toml.Save_walk_refused refusals) ->
        Alcotest.failf "unexpected walk refusal: %s"
          (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
    | Error (Patchbay_toml.Save_unproduced_cables errs) ->
        let actual =
          List.map
            (fun (e : Patchbay_toml.unproduced_cable) ->
              (e.cable_id, FC.out_jack_to_string e.from_jack))
            errs
        in
        Alcotest.(check (list (pair string string))) label expected_pairs actual
    | Error (Patchbay_toml.Save_rejected msg) ->
        Alcotest.failf "%s: expected Save_unproduced_cables, got Save_rejected: %s"
          label msg
    | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
        Alcotest.failf
          "%s: expected Save_unproduced_cables, got Save_storage_failed: %s"
          label detail
    | Ok () -> Alcotest.failf "%s: expected refusal, got Ok ()" label
  in
  with_temp_dir (fun config_root ->
      let called_doc = make_doc ~id:"dead-tool" [ called_cable ] in
      expect_unproduced ~label:"tool:X.out.called refused"
        [ ("c-tool-called", "tool:masc_transition.out.called") ]
        (save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:None called_doc);
      Alcotest.(check bool)
        "dead-tool.toml not created on disk" false
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"dead-tool"));
      (* Authority check runs before dead-cable check: a Keeper wiring in.act
         from tool:X.out.called hears authority denial first. *)
      let unauth_act_dead =
        make_doc ~id:"keeper-act-dead" ~operator_authority:true
          [
            make_cable ~id:"c-act-dead"
              ~from_owner:(FC.Mod_tool "masc_transition")
              ~from_port:FC.Out_tool_called
              ~to_target:(FC.Mod_addon { run_id = "r1"; installation_id = "a1" })
              ~to_port:(FC.In_addon_act "run") ();
          ]
      in
      (match
         save_atomic ~config_root
           ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice")) ~existing:None unauth_act_dead
       with
      | Error (Patchbay_toml.Save_rejected _) -> ()
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "authority refusal should precede unproduced-cable check, got: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "unexpected storage failure: %s" detail
      | Ok () -> Alcotest.fail "keeper saved operator_authority dead patch");
      (* Pre-existing file on disk with a dead cable still loads via scan_dir;
         disabling it while keeping the dead cable fails without touching bytes;
         fixing the cable to out.succeeded saves cleanly. *)
      let legacy_path =
        Patchbay_toml.patch_file_path ~config_root ~id:"dead-tool"
      in
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      (match
         Fs_compat.save_file_atomic legacy_path
           (Patchbay_toml.to_toml_string called_doc)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "seed legacy file failed: %s" msg);
      let on_disk =
        match (Patchbay_toml.scan_dir ~config_root).active_patches with
        | [ ({ id = "dead-tool"; _ } as d) ] -> d
        | docs ->
            Alcotest.failf "scan_dir should load pre-existing file, got %d"
              (List.length docs)
      in
      let before = In_channel.with_open_bin legacy_path In_channel.input_all in
      expect_unproduced ~label:"disabling while keeping dead cable refused"
        [ ("c-tool-called", "tool:masc_transition.out.called") ]
        (save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:(Some on_disk) { on_disk with enabled = false });
      Alcotest.(check string)
        "pre-existing file bytes unchanged after refusal" before
        (In_channel.with_open_bin legacy_path In_channel.input_all);
      let fixed_cable =
        {
          called_cable with
          from_jack =
            { owner = FC.Mod_tool "masc_transition"; port = FC.Out_tool_succeeded };
        }
      in
      (match
         save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:(Some on_disk)
           { on_disk with enabled = false; cables = [ fixed_cable ] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "fixed cable should save: %s" (save_error_text err));
      (* Produced observer jacks, board jacks, utility outputs, and add-on
         outputs all pass validate_produced_cables and save_atomic. *)
      let g_id = must_id "g" in
      let live_doc =
        make_doc ~id:"all-live"
          ~utilities:[ (g_id, `Gate (Patchbay_signal.Gate_const true)) ]
          ([
            make_cable ~id:"c-tool-ok"
              ~from_owner:(FC.Mod_tool "masc_transition")
              ~from_port:FC.Out_tool_succeeded ~to_target:(FC.Mod_keeper "alice")
              ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-tool-fail"
              ~from_owner:(FC.Mod_tool "masc_transition")
              ~from_port:FC.Out_tool_failed ~to_target:(FC.Mod_keeper "alice")
              ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-tool-all"
              ~from_owner:(FC.Mod_tool "masc_transition") ~from_port:FC.Out_all
              ~to_target:(FC.Mod_utility g_id) ~to_port:FC.In_utility_trigger ();
            make_cable ~id:"c-gate-fire" ~from_owner:(FC.Mod_utility g_id)
              ~from_port:FC.Out_utility_fire ~to_target:(FC.Mod_keeper "bob")
              ~to_port:FC.In_keeper_inbox ();
            make_cable ~id:"c-addon-out"
              ~from_owner:(FC.Mod_addon { run_id = "r1"; installation_id = "a1" })
              ~from_port:(FC.Out_addon_output "rows")
              ~to_target:(FC.Mod_keeper "alice") ~to_port:FC.In_keeper_inbox ();
          ]
          @ board_cables)
      in
      match
        save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
          ~existing:None live_doc
      with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "all live jacks should save: %s" (save_error_text err))

(* --- #58027: values the parser accepts but no event can match --- *)

(* A tool fact reaches a patch only from a [tool:<name>] cable, and that
   address refuses '.' and whitespace. A tool filter holding either can never
   match. A goal id may hold inner whitespace (Goal_store refuses only blank
   and padded ids), so [g 1] stays valid while a padded id never matches. *)
let test_parser_refuses_filter_and_gate_values_that_never_match () =
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "filter %S is refused" raw)
        true
        (Result.is_error (Patchbay_toml.parse_filter raw)))
    [ "tool:fs.read"; "tool: masc_tasks" ];
  Alcotest.(check bool)
    "filter tool:masc_tasks is accepted" true
    (Result.is_ok (Patchbay_toml.parse_filter "tool:masc_tasks"));
  Alcotest.(check bool)
    "filter on a padded goal id is refused" true
    (Result.is_error (Patchbay_toml.parse_filter "goal: g1"));
  Alcotest.(check bool)
    "filter on a goal id with inner whitespace is accepted" true
    (Result.is_ok (Patchbay_toml.parse_filter "goal:g 1"));
  Alcotest.(check bool)
    "gate on a padded goal id is refused" true
    (Result.is_error (Patchbay_toml.parse_gate "goal_phase: g1=executing"));
  Alcotest.(check bool)
    "gate on a goal id with inner whitespace is accepted" true
    (Result.is_ok (Patchbay_toml.parse_gate "goal_phase:g 1=executing"))

(* A gate string comes from savePatch (CanBroadcast) and is parsed again by
   every scan of the patches directory. The same shape parsed at depth N and
   at depth 2N tells the two growths apart without an absolute number: work
   that grows with the input about doubles, work that grows with its square
   about quadruples. The old parser copied the inner string at every level
   and grew about 4 times (a copy of it allocated 25 GB in 5.7 s for 100,000
   levels). The bound 3 sits between the two. The shape nests both [all(]
   and [not(]. *)
let test_parse_gate_work_grows_linearly_with_nesting () =
  let nested depth =
    String.concat "" (List.init depth (fun _ -> "all(true,not("))
    ^ "approval_clear"
    ^ String.concat "" (List.init depth (fun _ -> "))"))
  in
  let allocated depth =
    let input = nested depth in
    let before = Gc.allocated_bytes () in
    let parsed = Patchbay_toml.parse_gate input in
    let after = Gc.allocated_bytes () in
    (match parsed with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "a depth %d gate should parse: %s" depth msg);
    after -. before
  in
  let depth = 2_000 in
  let single = allocated depth in
  let double = allocated (2 * depth) in
  Alcotest.(check bool)
    (Printf.sprintf
       "doubling the nesting multiplies parse_gate allocation by %.2f (< 3)"
       (double /. single))
    true
    (double /. single < 3.0)

(* save_atomic checks a new enabled patch against enabled peers. Peers that
   scan_dir quarantined for an offline cycle are enabled on disk, so a patch
   that closes a cycle with one of them is quarantined by the next scan. The
   save has to refuse it instead of reporting success. *)
let test_save_atomic_sees_enabled_peers_in_quarantine () =
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let addon_patch ~id ~from_owner ~output ~to_target : Patchbay_toml.patch_doc =
    {
      id;
      name = id;
      description = "";
      enabled = true;
      authority = Patchbay_toml.Shared;
      archetype = None;
      walks = [];
      judges = [];
      outside_text = [];
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:(id ^ "-cable") ~from_owner
            ~from_port:(Patchbay_first_class.Out_addon_output output)
            ~to_target ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
    }
  in
  let p1 = addon_patch ~id:"p1" ~from_owner:a ~output:"x" ~to_target:b in
  let p2 = addon_patch ~id:"p2" ~from_owner:b ~output:"y" ~to_target:a in
  let p4 = addon_patch ~id:"p4" ~from_owner:b ~output:"z" ~to_target:a in
  with_temp_dir (fun config_root ->
      Unix.mkdir (Patchbay_toml.patches_dir ~config_root) 0o755;
      List.iter
        (fun (doc : Patchbay_toml.patch_doc) ->
          match
            Fs_compat.save_file_atomic
              (Patchbay_toml.patch_file_path ~config_root ~id:doc.id)
              (Patchbay_toml.to_toml_string doc)
          with
          | Ok () -> ()
          | Error msg -> Alcotest.failf "offline write %s failed: %s" doc.id msg)
        [ p1; p2 ];
      Alcotest.(check (list string))
        "offline p1 and p2 are both quarantined" []
        (List.map
           (fun (d : Patchbay_toml.patch_doc) -> d.id)
           (Patchbay_toml.scan_dir ~config_root).active_patches);
      let names needle msg =
        let nl = String.length needle and ml = String.length msg in
        let rec loop i =
          i + nl <= ml
          && (String.equal (String.sub msg i nl) needle || loop (i + 1))
        in
        loop 0
      in
      (match
         save_atomic ~config_root
           ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice")) ~existing:None p4
       with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            (Printf.sprintf "the refusal names p1 and p4: %s" msg)
            true
            (names "'p1'" msg && names "'p4'" msg)
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "p4's cycle came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "p4's cycle came back as a storage failure: %s" detail
      | Ok () ->
          Alcotest.fail
            "save_atomic accepted p4, which closes a cycle with enabled p1");
      Alcotest.(check bool)
        "p4.toml is not written" false
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p4"));
      (* A cycle among peers alone stays the scan's to quarantine: an enabled
         patch that is not on it still saves. *)
      let p5 =
        {
          (addon_patch ~id:"p5" ~from_owner:a ~output:"w" ~to_target:b) with
          cables =
            [
              make_cable ~id:"p5-cable"
                ~from_owner:Patchbay_first_class.Mod_tasks
                ~from_port:Patchbay_first_class.Out_task_submitted
                ~to_target:(Patchbay_first_class.Mod_keeper "alice")
                ~to_port:Patchbay_first_class.In_keeper_inbox ();
            ];
        }
      in
      (match
         save_atomic ~config_root
           ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice")) ~existing:None p5
       with
      | Ok () -> ()
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle was refused: %s" msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle came back as unproduced \
             cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle hit a storage failure: %s"
            detail);
      Alcotest.(check bool)
        "p5.toml is written" true
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p5")))

(* The one-pass parser builds the tree the recursive one built: a canonical
   gate prints back to the same text, and spaces around tokens read the same.
   Malformed gates stay refused. *)
let test_parse_gate_keeps_shape_and_refuses_malformed () =
  let prints_back ~label raw expected =
    match Patchbay_toml.parse_gate raw with
    | Ok gate ->
        Alcotest.(check string) label expected (Patchbay_toml.gate_to_string gate)
    | Error msg -> Alcotest.failf "%s: refused: %s" label msg
  in
  let canonical =
    "all(true,not(all(group_has_idle:builders,not(all(goal_phase:g \
     1=executing,approval_clear,false)))))"
  in
  prints_back ~label:"a canonical gate prints back" canonical canonical;
  prints_back ~label:"spaces around tokens"
    " not( all( true , false ) ) " "not(all(true,false))";
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "gate %S is refused" raw)
        true
        (Result.is_error (Patchbay_toml.parse_gate raw)))
    [ ""; " "; "all()"; "all( )"; "all(,true)"; "all(true,)"; "all(true";
      "all(true))"; "not()"; "not(true)x"; "(true)"; "all((true))";
      "true,false"; "not (true)"; "all(true),all(false)" ]

let suites =
  [ ( "patchbay_toml"
    , [ Alcotest.test_case "full TOML round-trip" `Quick
            test_patchbay_toml_round_trip
      ; Alcotest.test_case "strict schema rejections" `Quick
            test_patchbay_toml_strict_rejections
      ; Alcotest.test_case "saved patches using absent producers are refused" `Quick
            test_scan_refuses_persisted_unproduced_jacks
      ; Alcotest.test_case "2-tier authority enforcement" `Quick
            test_patchbay_two_tier_authority
      ; Alcotest.test_case "tool and bidirectional addon TOML" `Quick
            test_patchbay_toml_tool_and_addon_jacks
      ; Alcotest.test_case "optional archetype and CSP-safe cover" `Quick
            test_patchbay_toml_archetype_and_cover
      ; Alcotest.test_case "save_atomic refuses dead/unproduced cables" `Quick
            test_save_atomic_refuses_unproduced_cables
      ] )
  ; ( "patchbay_toml_dead_values"
    , [ Alcotest.test_case "filter and gate values that never match" `Quick
            test_parser_refuses_filter_and_gate_values_that_never_match
      ; Alcotest.test_case "parse_gate work grows linearly with nesting"
            `Quick test_parse_gate_work_grows_linearly_with_nesting
      ; Alcotest.test_case "save_atomic sees enabled peers in quarantine"
            `Quick test_save_atomic_sees_enabled_peers_in_quarantine
      ; Alcotest.test_case "parse_gate keeps shape and refuses malformed"
            `Quick test_parse_gate_keeps_shape_and_refuses_malformed
      ] )
  ]
