open Test_patchbay_core_fixture

(* Saving a patch checks its declared walks against the walk laws. *)

let walk_slug raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok slug -> slug
  | Error msg -> Alcotest.failf "walk id %S: %s" raw msg

let guest_walk = "[[walks]]\nid = \"imp-guest\"\nkeeper = \"imp\"\n"

(* A patch that declares a walk is an Operator's and says so. *)
let walk_head = "[patch]\nname = \"x\"\noperator_authority = true\n"

let site name =
  match Url_host.of_name name with
  | Ok host -> host
  | Error detail -> Alcotest.failf "site %S refused: %s" name detail

let test_walks_round_trip () =
  let toml =
    walk_head ^ "mounted = [\"walk:imp-guest\"]\n\
     [[walks]]\nid = \"imp-guest\"\nkeeper = \"imp\"\n\
     tools = [\"masc_web_search\"]\n\
     instructions = \"Answer \\\"briefly\\\".\\nCite the page.\"\n\
     [[walks]]\nid = \"quiet\"\nkeeper = \"imp\"\n\
     [[walks]]\nid = \"recalls\"\nkeeper = \"imp\"\nmemory = \"digest\"\n\
     [[walks]]\nid = \"checked\"\nkeeper = \"imp\"\nreview = \"checker\"\n\
     [[walks]]\nid = \"checker\"\nkeeper = \"imp\"\n\
     [[walks]]\nid = \"looks\"\nkeeper = \"imp\"\ntools = [\"browser_look\"]\n\
     sites = [\"docs.example.com\"]\nruntime = \"quick\"\n"
  in
  let expected : Patchbay_walks.walk list =
    [
      {
        id = walk_slug "imp-guest";
        keeper = "imp";
        tools = [ Patch_walk_laws.Web_search ];
        memory = Patch_walk_laws.Memory_none;
        sites = [];
        runtime = None;
        review = None;
        instructions = "Answer \"briefly\".\nCite the page.";
      };
      {
        id = walk_slug "quiet";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        sites = [];
        runtime = None;
        review = None;
        instructions = "";
      };
      {
        id = walk_slug "recalls";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_digest;
        sites = [];
        runtime = None;
        review = None;
        instructions = "";
      };
      {
        id = walk_slug "checked";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        sites = [];
        runtime = None;
        review = Some (walk_slug "checker");
        instructions = "";
      };
      {
        id = walk_slug "checker";
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        sites = [];
        runtime = None;
        review = None;
        instructions = "";
      };
      {
        id = walk_slug "looks";
        keeper = "imp";
        tools = [ Patch_walk_laws.Browser_look ];
        memory = Patch_walk_laws.Memory_none;
        sites = [ site "docs.example.com" ];
        runtime = Some "quick";
        review = None;
        instructions = "";
      };
    ]
  in
  let doc = must_parse_patch ~id:"p1" toml in
  Alcotest.(check bool) "the walks as declared, with defaults filled in" true
    (doc.walks = expected);
  let rendered = Patchbay_toml.to_toml_string doc in
  let again = must_parse_patch ~id:"p1" rendered in
  Alcotest.(check bool) "the rendered walks read back the same" true
    (again.walks = expected);
  Alcotest.(check string) "the rendering is canonical" rendered
    (Patchbay_toml.to_toml_string again)

(* The dashboard's patch editor writes these two walks with the same lines:
   patchbay-model.test.ts holds its writer to this file too. A key of the file
   that one writer drops, and a key one writer always writes that the file
   lacks, fails here or there. A key written only when it is set is held
   only once the file has it: add it there with the key. *)
let test_walks_are_written_as_the_shared_file () =
  let written =
    In_channel.with_open_bin "fixtures/patchbay-walks-written.toml"
      In_channel.input_all
  in
  let doc = must_parse_patch ~id:"p1" (walk_head ^ written) in
  Alcotest.(check int) "both walks are read" 2 (List.length doc.walks);
  let rendered = Patchbay_toml.to_toml_string doc in
  let expected = "\n" ^ written in
  let tail =
    let wanted = String.length expected and length = String.length rendered in
    if length >= wanted then String.sub rendered (length - wanted) wanted
    else rendered
  in
  Alcotest.(check string) "the walks are written as the file, key for key"
    expected tail

let test_judges_round_trip () =
  let toml =
    walk_head
    ^ "[[judges]]\nid = \"post-check\"\norder = \"judges\"\n\
       instructions = \"Read the \\\"text\\\".\\nStop it when it names a customer.\"\n\
       [[judges]]\nid = \"plain\"\ninstructions = \"Run what the turn was asked for.\"\n"
  in
  let expected : Patchbay_judges.judge list =
    [
      {
        id = walk_slug "post-check";
        order = Some "judges";
        instructions = "Read the \"text\".\nStop it when it names a customer.";
      };
      {
        id = walk_slug "plain";
        order = None;
        instructions = "Run what the turn was asked for.";
      };
    ]
  in
  let same = List.equal Patchbay_judges.equal_judge in
  let doc = must_parse_patch ~id:"p1" toml in
  Alcotest.(check bool) "the judges as declared" true (same doc.judges expected);
  let rendered = Patchbay_toml.to_toml_string doc in
  let again = must_parse_patch ~id:"p1" rendered in
  Alcotest.(check bool) "the rendered judges read back the same" true
    (same again.judges expected);
  Alcotest.(check string) "the rendering is canonical" rendered
    (Patchbay_toml.to_toml_string again)

let test_a_judges_section_refuses_what_it_does_not_take () =
  let s v = Otoml.TomlString v in
  let sound = [ ("id", s "post-check"); ("instructions", s "Read it.") ] in
  let expect label tables expected =
    match Patchbay_judges.parse tables with
    | Error refused ->
        Alcotest.(check bool)
          (Printf.sprintf "%s (%s)" label
             (Patchbay_judges.parse_error_to_string (snd refused)))
          true (refused = expected)
    | Ok _ -> Alcotest.failf "%s: the judges were accepted" label
  in
  let without key = List.remove_assoc key sound in
  Alcotest.(check bool) "the table the others differ from is accepted" true
    (Result.is_ok (Patchbay_judges.parse [ sound ]));
  (* A judge is no Keeper and borrows none. *)
  expect "a Keeper" [ sound @ [ ("keeper", s "imp") ] ]
    (0, Patchbay_judges.Unknown_key "keeper");
  expect "no id" [ without "id" ] (0, Patchbay_judges.Missing_key "id");
  expect "no instructions" [ without "instructions" ]
    (0, Patchbay_judges.Missing_key "instructions");
  expect "instructions without a word"
    [ ("instructions", s " \n") :: without "instructions" ]
    (0, Patchbay_judges.Blank "instructions");
  expect "an order without a name" [ sound @ [ ("order", s "") ] ]
    (0, Patchbay_judges.Blank "order");
  expect "an order that is no text" [ sound @ [ ("order", Otoml.TomlInteger 1) ] ]
    (0, Patchbay_judges.Not_a_string { key = "order"; got = "integer" });
  expect "a key given twice" [ sound @ sound ] (0, Patchbay_judges.Repeated_key "id");
  expect "two judges of one id" [ sound; sound ]
    (1, Patchbay_judges.Declared_twice (walk_slug "post-check"));
  match Patchbay_judges.parse [ ("id", s "Post Check") :: without "id" ] with
  | Error (0, Patchbay_judges.Invalid_id (_ : string)) -> ()
  | Error ((_ : int), other) ->
      Alcotest.failf "an id no address could hold: %s"
        (Patchbay_judges.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "an id no address could hold was accepted"

(* A judge spends the operator's models, so declaring one alone asks for the
   operator, with no cable that names it. *)
let test_a_judge_alone_is_an_operators () =
  let judge = "[[judges]]\nid = \"check\"\ninstructions = \"Read it.\"\n" in
  Alcotest.(check bool) "an operator's patch declares one" true
    (Patchbay_toml.needs_operator_authority (must_parse_patch ~id:"p1" (walk_head ^ judge)));
  match Patchbay_toml.parse_toml ~id:"p1" ("[patch]\nname = \"x\"\n" ^ judge) with
  | Error (Patchbay_toml.Invalid_schema (_ : string)) -> ()
  | Error other ->
      Alcotest.failf "refused as %s" (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a patch that is no operator's declared a judge"

let test_a_walk_table_refuses_what_it_does_not_take () =
  let s v = Otoml.TomlString v in
  let base = [ ("id", s "imp-guest"); ("keeper", s "imp") ] in
  let expect label entries expected =
    match Patchbay_walks.parse_walk entries with
    | Error err ->
        Alcotest.(check bool)
          (Printf.sprintf "%s (%s)" label
             (Patchbay_walks.parse_error_to_string err))
          true (err = expected)
    | Ok _ -> Alcotest.failf "%s: the walk was accepted" label
  in
  expect "a memory no walk keeps"
    (base @ [ ("memory", s "all") ])
    (Patchbay_walks.Unknown_memory "all");
  expect "a memory that is not a string"
    (base @ [ ("memory", Otoml.TomlBoolean true) ])
    (Patchbay_walks.Not_a_string { key = "memory"; got = "boolean" });
  let sites names = base @ [ ("sites", Otoml.TomlArray (List.map s names)) ] in
  List.iter
    (fun written ->
      match Patchbay_walks.parse_walk (sites [ written ]) with
      | Error (Patchbay_walks.Invalid_site _) -> ()
      | Error other ->
          Alcotest.failf "a site written %S: %s" written
            (Patchbay_walks.parse_error_to_string other)
      | Ok _ -> Alcotest.failf "a site written %S was accepted" written)
    [ "https://docs.example.com"; "docs.example.com/start"; "docs.example.com:8443";
      "*.example.com"; "" ];
  expect "one site written in two ways"
    (sites [ "docs.example.com"; "DOCS.example.com" ])
    (Patchbay_walks.Duplicate_site "docs.example.com");
  expect "models without a name"
    (base @ [ ("runtime", s "") ])
    Patchbay_walks.Empty_runtime;
  expect "memory given twice"
    (base @ [ ("memory", s "none"); ("memory", s "digest") ])
    (Patchbay_walks.Duplicate_key "memory");
  expect "a reviewer that is not a string"
    (base @ [ ("review", Otoml.TomlBoolean true) ])
    (Patchbay_walks.Not_a_string { key = "review"; got = "boolean" });
  expect "review given twice"
    (base @ [ ("review", s "checker"); ("review", s "checker") ])
    (Patchbay_walks.Duplicate_key "review");
  expect "a key no walk has"
    (base @ [ ("model", s "x") ])
    (Patchbay_walks.Unknown_key "model");
  expect "a tool no walk is given"
    (base @ [ ("tools", Otoml.TomlArray [ s "masc_web_fetch" ]) ])
    (Patchbay_walks.Unknown_tool "masc_web_fetch");
  expect "a tool listed twice"
    (base
    @ [ ("tools", Otoml.TomlArray [ s "masc_web_search"; s "masc_web_search" ]) ])
    (Patchbay_walks.Duplicate_tool "masc_web_search");
  expect "a tool that is not a string"
    (base @ [ ("tools", Otoml.TomlArray [ Otoml.TomlInteger 1 ]) ])
    (Patchbay_walks.Not_a_string { key = "tools[0]"; got = "integer" });
  expect "no id" [ ("keeper", s "imp") ] Patchbay_walks.Missing_id;
  expect "no keeper" [ ("id", s "imp-guest") ] Patchbay_walks.Missing_keeper;
  (match
     Patchbay_walks.parse_walk [ ("id", s "imp-guest"); ("keeper", s "a b") ]
   with
  | Error (Patchbay_walks.Invalid_keeper _) -> ()
  | Error other ->
      Alcotest.failf "a Keeper name an address refuses: got %s"
        (Patchbay_walks.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a Keeper name an address refuses was accepted");
  (match
     Patchbay_walks.parse_walk (base @ [ ("review", s "Not A Walk") ])
   with
  | Error (Patchbay_walks.Invalid_review _) -> ()
  | Error other ->
      Alcotest.failf "a reviewer id no walk can have: got %s"
        (Patchbay_walks.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a reviewer id no walk can have was accepted");
  (* The patch reads the table the same way. *)
  match
    Patchbay_toml.parse_toml ~id:"p1"
      (walk_head ^ guest_walk ^ "model = \"x\"\n")
  with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "a patch walk with a key no walk has: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a patch walk with a key no walk has was accepted"

(* A walk cut by a server stop runs again only under the declaration it was
   taken with, so the hash a receipt keeps tells who reviews the answers. *)
let test_a_walks_hash_tells_its_reviewer () =
  let hash review =
    let s v = Otoml.TomlString v in
    match
      Patchbay_walks.parse_walk
        ([ ("id", s "imp-guest"); ("keeper", s "imp") ]
        @ List.map (fun id -> ("review", s id)) (Option.to_list review))
    with
    | Ok walk -> Patchbay_walks.declaration_hash walk
    | Error err -> Alcotest.fail (Patchbay_walks.parse_error_to_string err)
  in
  Alcotest.(check string) "one declaration, one hash"
    (hash (Some "checker")) (hash (Some "checker"));
  Alcotest.(check bool) "a reviewer added" false
    (String.equal (hash None) (hash (Some "checker")));
  Alcotest.(check bool) "another reviewer" false
    (String.equal (hash (Some "checker")) (hash (Some "censor")))

let test_a_declared_walk_is_placed () =
  let mounted =
    must_parse_patch ~id:"p1"
      (walk_head ^ "mounted = [\"walk:imp-guest\"]\n" ^ guest_walk)
  in
  Alcotest.(check (list string)) "a mounted walk the patch declares"
    [ "walk:imp-guest" ]
    (List.map Patchbay_first_class.module_addr_to_string mounted.mounted);
  let pinned =
    must_parse_patch ~id:"p1"
      (walk_head ^ "[[bays]]\nid = \"b\"\nmodules = [\"walk:imp-guest\"]\n"
     ^ guest_walk)
  in
  Alcotest.(check int) "a bay walk the patch declares" 1
    (List.length pinned.bays);
  match
    Patchbay_toml.parse_toml ~id:"p1"
      (walk_head ^ "mounted = [\"walk:other\"]\n" ^ guest_walk)
  with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "a mounted walk the patch does not declare: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a mounted walk the patch does not declare was accepted"

(* A patch may carry cables into and out of a walk it declares. An event the
   cable hears asks for the patch's own walk, with its declaration and the
   walk that reviews it. *)
let test_a_cable_asks_for_the_walk_its_patch_declares () =
  let cables =
    "[[cables]]\nid = \"ask\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"walk:imp-guest.in.run\"\n\
     [[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
     to = \"keeper:ana.in.inbox\"\n"
  in
  let doc = must_parse_patch ~id:"p1" (walk_head ^ guest_walk ^ cables) in
  with_temp_dir (fun config_root ->
      (match
         Patchbay_toml.save_atomic ~receiver ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:None
           ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
           ~is_operator_keeper:(String.equal "imp") doc
       with
      | Ok () -> ()
      | Error error ->
          Alcotest.failf "the patch was not saved: %s" (save_error_text error));
      Alcotest.(check (list string)) "the saved patch is loaded" [ "p1" ]
        (List.map
           (fun (patch : Patchbay_toml.patch_doc) -> patch.id)
           (Patchbay_toml.scan_dir ~config_root).active_patches));
  let asked patches =
    Patchbay_engine.step_trigger ~patches ~rosters:[]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ (_ : Patchbay_signal.gate_condition) ->
        Patchbay_engine.Gate_opens)
      (envelope_with Patchbay_signal.Task_submitted)
    |> List.map (function
         | Patchbay_engine.Trigger_patch_walk
             { patch_id; walk; reviewer; cable_id; authority = Operator_declared; _ } ->
             Printf.sprintf "%s by %s/%s%s"
               (Patchbay_first_class.slug_to_string walk.id)
               patch_id cable_id
               (match reviewer with
                | Patchbay_walks.Not_reviewed -> ""
                | Patchbay_walks.Reviewed_by reviewer ->
                    ", reviewed by "
                    ^ Patchbay_first_class.slug_to_string reviewer.id)
         | _ -> "another effect")
  in
  Alcotest.(check (list string)) "the event asks for the walk"
    [ "imp-guest by p1/ask" ]
    (asked [ doc ]);
  let reviewed =
    must_parse_patch ~id:"p1"
      (walk_head ^ guest_walk
     ^ "review = \"check\"\n[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n"
     ^ cables)
  in
  Alcotest.(check (list string))
    "a walk that names a reviewer is asked for with it"
    [ "imp-guest by p1/ask, reviewed by check" ]
    (asked [ reviewed ]);
  Alcotest.(check (list string))
    "a walk whose reviewer the patch does not declare is not asked for" []
    (asked
       [ { reviewed with
           walks =
             List.filter
               (fun (walk : Patchbay_walks.walk) ->
                 not (String.equal (Patchbay_first_class.slug_to_string walk.id) "check"))
               reviewed.walks
         }
       ]);
  Alcotest.(check (list string))
    "a patch without operator authority runs no walk" []
    (asked [ { doc with authority = Patchbay_toml.Shared } ])

(* The walk laws refuse an enabled patch's walk. Each walk is the law's as
   (patch id, walk id), so a peer's walk of the same id is another walk, and
   a peer's refused walk does not refuse this save. *)
let test_saving_runs_the_walk_laws () =
  with_temp_dir (fun config_root ->
      let save ?(enabled = true) ~id walks =
        let doc =
          must_parse_patch ~id
            (Printf.sprintf
               "[patch]\nname = \"walks\"\nenabled = %b\noperator_authority = true\n%s"
               enabled walks)
        in
        match
          Patchbay_toml.save_atomic ~receiver ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
            ~existing:None
            ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
            ~is_operator_keeper:(String.equal "imp") doc
        with
        | Ok () -> []
        | Error (Patchbay_toml.Save_walk_refused refusals) ->
            List.map
              (function
                | Patchbay_wiring.Walk_law refusal -> refusal
                | Patchbay_wiring.Tool_cable_law _ as refusal ->
                    Alcotest.failf "%s: %s" id (Patchbay_wiring.refusal_to_string refusal))
              refusals
        | Error other ->
            Alcotest.failf "%s: expected a save or a walk refusal, got %s" id
              (save_error_text other)
      in
      let walk keeper =
        Printf.sprintf "[[walks]]\nid = \"imp-guest\"\nkeeper = %S\n" keeper
      in
      let guest = walk_slug "imp-guest" in
      Alcotest.(check bool) "an Operator Keeper's walk saves" true
        (save ~id:"hosted" (walk "imp") = []);
      Alcotest.(check bool) "a walk that borrows a Keeper that is no Operator Keeper"
        true
        (save ~id:"borrowed" (walk "pat")
        = [ Patch_walk_laws.Host_not_operator ("borrowed", guest) ]);
      Alcotest.(check bool) "the refused patch is not written" false
        (Sys.file_exists
           (Patchbay_toml.patch_file_path ~config_root ~id:"borrowed"));
      Alcotest.(check bool) "two walks of one id" true
        (save ~id:"twice" (walk "imp" ^ walk "imp")
        = [ Patch_walk_laws.Duplicate_walk ("twice", guest) ]);
      Alcotest.(check bool) "a peer's walk of the same id is another walk" true
        (save ~id:"second" (walk "imp") = []);
      (* A walk that reads its host's memory holds no tool that sends text
         outside masc, and answers only into its host's inbox. *)
      let recalls = walk "imp" ^ "memory = \"digest\"\n" in
      let answers_to keeper =
        Printf.sprintf
          "[[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\n"
          keeper
      in
      Alcotest.(check bool) "a walk with memory answers its own host" true
        (save ~id:"recalls" (recalls ^ answers_to "imp") = []);
      Alcotest.(check bool) "a walk with memory and a search tool" true
        (save ~id:"leaks" (recalls ^ "tools = [\"masc_web_search\"]\n")
        = [ Patch_walk_laws.Digest_sends_outside ("leaks", guest) ]);
      Alcotest.(check bool) "a walk with memory that answers another Keeper" true
        (save ~id:"tells" (recalls ^ answers_to "ana")
        = [ Patch_walk_laws.Digest_answer_elsewhere ("tells", guest) ]);
      Alcotest.(check bool) "a failure of a walk with memory may go anywhere" true
        (save ~id:"sorry"
           (recalls
           ^ "[[cables]]\nid = \"sorry\"\nfrom = \"walk:imp-guest.out.failed\"\n\
              to = \"keeper:ana.in.inbox\"\n")
        = []);
      (* A walk that opens pages names their sites. It can read what only its
         host's operator signs in to, so it answers only into its host's
         inbox. *)
      let looks = walk "imp" ^ "tools = [\"browser_look\"]\n" in
      let on_a_site = looks ^ "sites = [\"docs.example.com\"]\n" in
      Alcotest.(check bool) "a looking walk answers its own host" true
        (save ~id:"looks" (on_a_site ^ answers_to "imp") = []);
      Alcotest.(check bool) "a looking walk that names no site" true
        (save ~id:"anywhere" (looks ^ answers_to "imp")
        = [ Patch_walk_laws.Sites_missing ("anywhere", guest) ]);
      Alcotest.(check bool) "a looking walk that answers another Keeper" true
        (save ~id:"shows" (on_a_site ^ answers_to "ana")
        = [ Patch_walk_laws.Private_answer_elsewhere ("shows", guest) ]);
      Alcotest.(check bool) "a looking walk with memory" true
        (save ~id:"remembers" (on_a_site ^ "memory = \"digest\"\n")
        = [ Patch_walk_laws.Digest_sends_outside ("remembers", guest) ]);
      (* A walk that hears an add-on ask for an exact output answers that
         add-on, and no cable shows the answer. *)
      let asks ~to_ =
        Printf.sprintf
          "[[cables]]\nid = \"asks\"\nfrom = \"addon:desk/quiz.out.exact:grade\"\nto = %S\n" to_
      in
      let hears_it = asks ~to_:"walk:imp-guest.in.run" in
      let relay = "[[utilities]]\nid = \"relay\"\nkind = \"gate\"\ngate = \"true\"\n" in
      let on_to_the_walk =
        "[[cables]]\nid = \"on\"\nfrom = \"utility:relay.out.fire\"\n\
         to = \"walk:imp-guest.in.run\"\n"
      in
      let hears_it_through_a_gate =
        relay ^ asks ~to_:"utility:relay.in.trigger" ^ on_to_the_walk
      in
      List.iter
        (fun (way, wired) ->
          let refused id = Printf.sprintf "%s-%s" id way in
          Alcotest.(check bool) (way ^ ": a walk answers an add-on") true
            (save ~id:(refused "grades") (walk "imp" ^ wired) = []);
          Alcotest.(check bool) (way ^ ": a walk with memory answers no add-on") true
            (save ~id:(refused "recites") (recalls ^ wired)
            = [ Patch_walk_laws.Digest_answer_elsewhere (refused "recites", guest) ]);
          Alcotest.(check bool) (way ^ ": a looking walk answers no add-on") true
            (save ~id:(refused "reports") (on_a_site ^ wired)
            = [ Patch_walk_laws.Private_answer_elsewhere (refused "reports", guest) ]))
        [ "straight", hears_it; "gate", hears_it_through_a_gate ];
      (* Only that jack asks. Another one may point to the same request, and the
         walk it starts answers nobody. *)
      List.iter
        (fun (id, from) ->
          let started = Printf.sprintf "[[cables]]\nid = \"starts\"\nfrom = %S\nto = %S\n" from in
          let straight = started "walk:imp-guest.in.run" in
          let through_a_gate =
            relay ^ started "utility:relay.in.trigger" ^ on_to_the_walk
          in
          List.iter
            (fun (name, walk) ->
              Alcotest.(check bool) (name ^ " started from " ^ from) true
                (save ~id:(id ^ "-" ^ name) (walk ^ straight) = []);
              Alcotest.(check bool) (name ^ " started from " ^ from ^ " past a Gate") true
                (save ~id:(id ^ "-" ^ name ^ "-gate") (walk ^ through_a_gate) = []))
            [ "recalls", recalls; "looks", on_a_site ])
        [ "feed", "addon:desk/quiz.out.feed"
        ; "done", "addon:desk/quiz.out.action_completed:go"
        ; "closed", "keeper:ana.out.turn_closed"
        ];
      Alcotest.(check int) "and a scan takes every saved patch" 0
        (List.length (Patchbay_toml.scan_dir ~config_root).refused_patches);
      (* A reviewer is a walk of the same patch that runs only as a step of
         the walks it reviews. *)
      let reviewed = walk "imp" ^ "review = \"check\"\n" in
      let checker extra =
        "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n" ^ extra
      in
      let check = walk_slug "check" in
      Alcotest.(check bool) "a walk and the reviewer it names" true
        (save ~id:"checked" (reviewed ^ checker "") = []);
      Alcotest.(check bool) "a reviewer the patch does not declare" true
        (save ~id:"unchecked" reviewed
        = [ Patch_walk_laws.Review_missing ("unchecked", guest) ]);
      Alcotest.(check bool) "a reviewer that names a reviewer of its own" true
        (save ~id:"chain"
           (reviewed
           ^ checker "review = \"last\"\n"
           ^ "[[walks]]\nid = \"last\"\nkeeper = \"imp\"\n")
        = [ Patch_walk_laws.Reviewer_has_review ("chain", check) ]);
      Alcotest.(check bool) "a walk that names itself as its reviewer" true
        (save ~id:"itself" (walk "imp" ^ "review = \"imp-guest\"\n")
        = [ Patch_walk_laws.Reviewer_has_review ("itself", guest) ]);
      Alcotest.(check bool) "a reviewer with a search tool" true
        (save ~id:"searches"
           (reviewed ^ checker "tools = [\"masc_web_search\"]\n")
        = [ Patch_walk_laws.Reviewer_sends_outside ("searches", check) ]);
      Alcotest.(check bool) "a cable out of a reviewer" true
        (save ~id:"wired"
           (reviewed ^ checker ""
           ^ "[[cables]]\nid = \"verdict\"\nfrom = \"walk:check.out.answered\"\n\
              to = \"keeper:imp.in.inbox\"\n")
        = [ Patch_walk_laws.Reviewer_wired ("wired", check) ]);
      Alcotest.(check bool) "a cable into a reviewer" true
        (save ~id:"started"
           (reviewed ^ checker ""
           ^ "[[cables]]\nid = \"start\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
              to = \"walk:check.in.run\"\n")
        = [ Patch_walk_laws.Reviewer_wired ("started", check) ]);
      (* The laws read enabled patches, as the loop check does. *)
      Alcotest.(check bool) "a patch that is off is not read by the laws" true
        (save ~enabled:false ~id:"off" (walk "pat") = []);
      Out_channel.with_open_bin
        (Patchbay_toml.patch_file_path ~config_root ~id:"peer")
        (fun file ->
          output_string file
            ("[patch]\nname = \"peer\"\nenabled = true\noperator_authority = true\n"
            ^ walk "pat"));
      Alcotest.(check bool) "a peer's refused walk does not refuse this save" true
        (save ~id:"third" (walk "imp") = []))

(* Save a connector path as an operator. A guest's message goes to the
   same Keeper's turn. Its answer can pass through a reviewer that borrows
   that Keeper. A refused save identifies both the Keeper and the patch. *)
let test_saving_holds_the_guest_path_to_its_laws () =
  let module Law = Patch_walk_laws in
  let refusal =
    Alcotest.testable
      (fun fmt row -> Format.pp_print_string fmt (Patchbay_wiring.refusal_to_string row))
      ( = )
  in
  let save ~config_root ~id text =
    let doc =
      must_parse_patch ~id
        ("[patch]\nname = \"guests\"\nenabled = true\noperator_authority = true\n"
        ^ text)
    in
    match
      Patchbay_toml.save_atomic ~receiver ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
        ~existing:None
        ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
        ~is_operator_keeper:(fun name -> List.mem name [ "imp"; "pat" ])
        doc
    with
    | Ok () -> []
    | Error (Patchbay_toml.Save_walk_refused refusals) ->
        List.sort Stdlib.compare refusals
    | Error other ->
        Alcotest.failf "%s: expected a save or a walk refusal, got %s" id
          (save_error_text other)
  in
  let check_save label expected text =
    with_temp_dir (fun config_root ->
        Alcotest.(check (list refusal))
          label
          (List.sort Stdlib.compare expected)
          (save ~config_root ~id:"guests" text))
  in
  let cable id from to_ =
    Printf.sprintf "[[cables]]\nid = %S\nfrom = %S\nto = %S\n" id from to_
  in
  let walk id keeper =
    Printf.sprintf "[[walks]]\nid = %S\nkeeper = %S\n" id keeper
  in
  let asks =
    cable "asks" "keeper:imp.out.connector_message" "keeper:imp.in.connector_turn"
  in
  let reviewed_by reviewer =
    cable "replies" "keeper:imp.out.connector_answer" "keeper:imp.in.connector_reply"
    ^ Printf.sprintf "review = %S\n" reviewer
  in
  let replies = reviewed_by "" in
  let owner ?(keeper = "imp") ?(patch = "guests") () =
    { Patchbay_walks.connector_keeper = keeper; patch_id = patch }
  in
  let of_walk id = "guests", walk_slug id in
  let refusal_of rule = Patchbay_wiring.Walk_law rule in
  let message_elsewhere = refusal_of (Law.Connector_message_elsewhere (owner ())) in
  let turn_other_input ?keeper () = refusal_of (Law.Connector_turn_other_input (owner ?keeper ())) in
  let answer_elsewhere = refusal_of (Law.Connector_answer_elsewhere (owner ())) in
  let reply_other_input = refusal_of (Law.Connector_reply_other_input (owner ())) in
  let reviewer_elsewhere = refusal_of (Law.Connector_reviewer_elsewhere (owner ())) in
  let message_twice ?patch () = refusal_of (Law.Connector_message_twice (owner ?patch ())) in
  let answer_twice ?patch () = refusal_of (Law.Connector_answer_twice (owner ?patch ())) in
  let unpaired ?patch () = refusal_of (Law.Connector_path_unpaired (owner ?patch ())) in
  check_save "a guest path straight to the guests" [] (asks ^ replies);
  check_save "a guest path through a reviewer" []
    (walk "check" "imp" ^ asks ^ reviewed_by "check");
  (* A message cable must reach the turn directly. *)
  check_save "a walk between the guest message and the guest turn"
    [ message_elsewhere; turn_other_input () ]
    (walk "wash" "imp"
    ^ cable "asks" "keeper:imp.out.connector_message" "walk:wash.in.run"
    ^ cable "washed" "walk:wash.out.answered" "keeper:imp.in.connector_turn"
    ^ replies);
  check_save "a guest message into an inbox" [ message_elsewhere ]
    (cable "asks" "keeper:imp.out.connector_message" "keeper:imp.in.inbox"
    ^ replies);
  check_save "a guest message into another Keeper's guest turn"
    [ message_elsewhere; turn_other_input ~keeper:"pat" () ]
    (cable "asks" "keeper:imp.out.connector_message" "keeper:pat.in.connector_turn"
    ^ replies);
  check_save "something other than a guest message into the guest turn"
    [ turn_other_input () ]
    (asks ^ replies
    ^ cable "says" "keeper:imp.out.turn_closed" "keeper:imp.in.connector_turn");
  check_save "a guest answer into an inbox" [ answer_elsewhere ]
    (asks
    ^ cable "replies" "keeper:imp.out.connector_answer" "keeper:imp.in.inbox"
    ^ "review = \"\"\n");
  check_save "something other than a guest answer into the guest reply"
    [ reply_other_input ]
    (asks ^ replies
    ^ cable "says" "keeper:imp.out.turn_closed" "keeper:imp.in.connector_reply");
  check_save "a reviewer that borrows another Keeper" [ reviewer_elsewhere ]
    (walk "check" "pat" ^ asks ^ reviewed_by "check");
  check_save "a reviewer the patch does not declare"
    [ refusal_of (Law.Unknown_walk (of_walk "check")) ]
    (asks ^ reviewed_by "check");
  check_save "a reviewer that no Operator Keeper lends"
    [
      refusal_of (Law.Host_not_operator (of_walk "check"));
      reviewer_elsewhere;
    ]
    (walk "check" "ana" ^ asks ^ reviewed_by "check");
  check_save "a reviewer that a cable also runs"
    [
      refusal_of (Law.Reviewer_wired (of_walk "check"));
    ]
    (walk "check" "imp" ^ asks ^ reviewed_by "check"
    ^ cable "runs" "domain:tasks.out.task_submitted" "walk:check.in.run");
  check_save "two cables from the guest message jack" [ message_twice () ]
    (asks
    ^ cable "asks-again" "keeper:imp.out.connector_message"
        "keeper:imp.in.connector_turn"
    ^ replies);
  check_save "two cables from the guest answer jack" [ answer_twice () ]
    (asks ^ replies
    ^ cable "replies-again" "keeper:imp.out.connector_answer"
        "keeper:imp.in.connector_reply"
    ^ "review = \"\"\n");
  check_save "the guest message half alone" [ unpaired () ] asks;
  check_save "the guest answer half alone" [ unpaired () ] replies;
  (* A scan sets aside a patch written for the old guest walk, so its guest
     message cable is no half of another patch's path. *)
  with_temp_dir (fun config_root ->
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      Out_channel.with_open_bin
        (Patchbay_toml.patch_file_path ~config_root ~id:"old")
        (fun file ->
          output_string file
            ("[patch]\nname = \"old\"\nenabled = true\noperator_authority = true\n"
            ^ walk "answers" "imp"
            ^ cable "asks" "keeper:imp.out.connector_message" "walk:answers.in.run"
            ^ cable "replies" "walk:answers.out.answered" "keeper:imp.in.connector_reply"));
      Alcotest.(check (list refusal))
        "the guest answer half next to an old guest patch"
        [ unpaired ~patch:"half" () ]
        (save ~config_root ~id:"half" replies));
  (* Across enabled patches a Keeper's guests have one path, and the later
     save is the one refused. *)
  with_temp_dir (fun config_root ->
      Alcotest.(check (list refusal))
        "the first guest path saves" []
        (save ~config_root ~id:"first" (asks ^ replies));
      Alcotest.(check (list refusal))
        "a second guest path for the same Keeper"
        (List.sort Stdlib.compare
           [ answer_twice ~patch:"second" (); message_twice ~patch:"second" () ])
        (save ~config_root ~id:"second" (asks ^ replies)));
  with_temp_dir (fun config_root ->
      let path id messages answers =
        let for_writers names = Printf.sprintf "when = %S\n" ("writer:" ^ names) in
        save ~config_root ~id
          (asks ^ for_writers messages ^ replies ^ for_writers answers)
      in
      let open Alcotest in
      check (list refusal) "first independent pair" []
        (path "a" "guest,bot" "guest,linked_person");
      check (list refusal) "the two directions need not have identical filters" []
        (path "b" "stranger,linked_person" "stranger,bot");
      check (list refusal) "only the request overlaps" [ message_twice ~patch:"c" () ]
        (path "c" "unknown,guest" "unknown");
      check (list refusal) "only the answer overlaps" [ answer_twice ~patch:"d" () ]
        (path "d" "unknown" "bot,unknown");
      check (list refusal) "an overlapping save replaced neither path" []
        (path "last" "unknown" "unknown"));
  let head = "[patch]\nname = \"guard\"\noperator_authority = true\n" in
  let guarded = asks ^ "when = \"writer:guest,linked_person\"\ngate = \"false\"\n" in
  let doc = must_parse_patch ~id:"guard" (head ^ guarded ^ replies) in
  Alcotest.(check bool) "writer and gate survive a save" true
    (must_parse_patch ~id:"guard" (Patchbay_toml.to_toml_string doc) = doc);
  (match doc.cables with
   | [ { filter = Filter_writers [Guest; Linked_person];
         gate = Some (Gate_const false); _ } as cable; _ ] ->
       let matches writer =
         Patchbay_signal.filter_matches_envelope cable.filter
           (Patchbay_connector_path.message_event ~writer ~keeper_name:"imp"
              ~operation_id:"turn")
       in
       Alcotest.(check (list bool)) "writer selection is a union"
         [true; true; false; false]
         (List.map matches [Guest; Linked_person; Stranger; Bot])
   | _ -> Alcotest.fail "lost channel conditions");
  let refused label text =
    Alcotest.(check bool) label true
      (Result.is_error (Patchbay_toml.parse_toml ~id:"invalid" (head ^ text)))
  in
  List.iter (fun raw ->
      refused raw (asks ^ Printf.sprintf "when = %S\n" raw ^ replies))
    [ "verdict:approved"; "writer:"; "writer:guest,guest"; "writer:web";
      "writer:guest,unknown_writer"; "writer:guest,";
      "writer:bot;slack_mention:C1:U1"; "any;slack_mention:any:U1";
      "writer:guest;slack_mention:C1:"; "writer:guest;slack_mention::U1";
      "writer:guest;slack_mention:C1:U1,U1"; "writer:guest;slack_mention:C1,C1:U1";
      "writer:guest;slack_mention:D1:U1"; "writer:guest;slack_mention:C1:A1";
      "writer:guest;slack_mention:C1:VictorBot"; "writer:guest;slack_mention:C1:*";
      "writer:guest;slack_mention:C1:U1;slack_mention:C2:U2" ];
  let selection = "when = \"writer:guest,linked_person;slack_mention:G2,C1:W2,U1\"\n" in
  let body = asks ^ selection ^ replies in
  refused "only incoming requests can admit guests" (asks ^ replies ^ selection);
  Alcotest.(check bool) "a non-operator patch cannot open a mention list" true
    (Result.is_error (Patchbay_toml.parse_toml ~id:"personal"
       ("[patch]\nname = \"personal\"\noperator_authority = false\n" ^ body)));
  let doc = must_parse_patch ~id:"guard" (head ^ body) in
  let restored = must_parse_patch ~id:doc.id (Patchbay_toml.to_toml_string doc) in
  (match Patchbay_connector_path.message_path ~keeper_name:"imp" ~writer:Guest
           [ { restored with enabled = true } ] with
   | Carried { cable; _ } ->
       Alcotest.(check bool) "the other writer selection survives" true
         (Patchbay_signal.selects_writer cable.filter Linked_person);
       Alcotest.(check bool) "no raw bot writer admission" false
         (Patchbay_signal.selects_writer cable.filter Bot);
       let allow = Option.get (Patchbay_signal.slack_mentions cable.filter) in
       let allows channel_id user_id = Patchbay_slack_mentions.allows allow ~channel_id ~user_id in
       Alcotest.(check (list bool)) "both selections must match" [true; true; false; false]
         [allows "C1" "W2"; allows "G2" "U1"; allows "C3" "U1"; allows "C1" "U2"]
   | _ -> Alcotest.fail "the guest's message must still select the cable");
  refused "ordinary cables have no channel writer"
    (cable "other" "keeper:imp.out.all" "keeper:pat.in.inbox"
     ^ "when = \"writer:guest\"\n")

let test_slack_selection_limits () =
  let module Store = Patchbay_toml in
  let id = "limits" in
  let channel = "C" ^ String.make 63 '1' and member = "W" ^ String.make 63 '2' in
  let text channel member =
    Printf.sprintf {|[patch]
name = "channels"
enabled = true
operator_authority = true
[[cables]]
id = "requests"
from = "keeper:imp.out.connector_message"
to = "keeper:imp.in.connector_turn"
when = "writer:guest;slack_mention:C1,%s:U1,%s"
[[cables]]
id = "answers"
from = "keeper:imp.out.connector_answer"
to = "keeper:imp.in.connector_reply"
when = "writer:guest"
review = ""
|} channel member
  in
  let stored body =
    match Store.parse_stored ~id body with
    | Ok doc -> doc
    | Error err -> Alcotest.fail (Store.parse_error_to_string err)
  in
  let selection (doc : Store.patch_doc) =
    match List.find_map (fun (c : Patchbay_signal.cable) ->
            Patchbay_signal.slack_mentions c.filter) doc.cables with
    | Some allow -> allow
    | None -> Alcotest.fail "no Slack mention list"
  in
  let allows allow channel_id user_id = Patchbay_slack_mentions.allows allow ~channel_id ~user_id in
  with_temp_dir (fun config_root ->
      let caller = Store.Operator (Store.Owner.of_string "operator") in
      let read () =
        In_channel.with_open_bin (Store.patch_file_path ~config_root ~id) In_channel.input_all
        |> stored
      in
      let doc = must_parse_patch ~id (text channel member) in
      (match save_atomic ~config_root ~caller ~existing:None doc with
       | Ok () -> ()
       | Error err -> Alcotest.fail (save_error_text err));
      let current = read () in
      let allow = selection current in
      Alcotest.(check bool) "64-byte IDs match" true (allows allow channel member);
      let existing = Some current in
      let refused = function
        | Error (Store.Save_rejected _) -> ()
        | Error err -> Alcotest.fail (save_error_text err)
        | Ok () -> Alcotest.fail "accepted an oversized ID"
      in
      List.iter (fun (room, user) ->
          let older = stored (text room user) in
          let old_list = selection older in
          Alcotest.(check bool) "old valid entries still match" true (allows old_list "C1" "U1");
          Alcotest.(check bool) "oversized entries cannot grant access" false (allows old_list room user);
          refused (Store.check_save ~receiver ~config_root ~caller ~existing
                     ~group_members:(fun _ -> []) ~is_operator_keeper:(fun _ -> false) older);
          refused (save_atomic ~config_root ~caller ~existing older);
          Alcotest.(check bool) "the existing selection and its generation survive" true
            (selection (read ()) = allow))
        [channel ^ "0", member; channel, member ^ "0"];
      (* A stored oversized entry must not force the operator to leave
         the other entries active while they correct it. *)
      let older = text channel (member ^ "0") in
      Out_channel.with_open_bin (Store.patch_file_path ~config_root ~id)
        (fun file -> output_string file older);
      let before = read () in
      let expect_saved = function
        | Ok () -> ()
        | Error err -> Alcotest.fail (save_error_text err)
      in
      let existing = Some before in
      let off = { before with enabled = false } in
      let save ~existing candidate = save_atomic ~config_root ~caller ~existing candidate in
      refused (save ~existing:None off);
      refused (save ~existing { off with name = "another edit" });
      let changed = stored (text (channel ^ "0") member) in
      refused (save ~existing { changed with enabled = false });
      expect_saved (Store.check_save ~receiver ~config_root ~caller ~existing
                      ~group_members:(fun _ -> []) ~is_operator_keeper:(fun _ -> false) off);
      Alcotest.(check bool) "dry run did not switch the path off" true (read ()).enabled;
      expect_saved (save ~existing off);
      let stopped = read () in
      Alcotest.(check bool) "switched off without losing the list" true
        (not stopped.enabled && allows (selection stopped) "C1" "U1");
      refused (save ~existing:(Some stopped) {stopped with enabled = true});
      Alcotest.(check bool) "a rejected activation leaves it off" false (read ()).enabled;
      expect_saved (save ~existing:(Some stopped) doc);
      Alcotest.(check bool) "corrected list can be activated" true (read ()).enabled)

(* A cable from out.owner_mention brings a Keeper the channel posts that call
   its app's owner (RFC a-cable-brings-the-posts-that-call-the-owner D1, D2). *)
let test_an_owner_mention_cable_names_its_channels () =
  let head = "[patch]\nname = \"calls\"\n" in
  let operator = "operator_authority = true\n" in
  let cable ?(from = "keeper:desk.out.owner_mention") ?(to_ = "keeper:desk.in.inbox")
      ?(wake = "now") lines =
    Printf.sprintf "[[cables]]\nid = \"called\"\nfrom = %S\nto = %S\nwake = %S\n%s"
      from to_ wake lines
  in
  let channels raw = Printf.sprintf "when = %S\n" raw in
  let chosen = channels "channel:C0123456789,G0987" in
  let doc = must_parse_patch ~id:"calls" (head ^ operator ^ cable chosen) in
  Alcotest.(check bool) "the channels survive a save" true
    (must_parse_patch ~id:"calls" (Patchbay_toml.to_toml_string doc) = doc);
  (match doc.cables with
   | [ { filter = Filter_channels (Connector_laws.These_channels ids); _ } ] ->
       Alcotest.(check (list string)) "as written" [ "C0123456789"; "G0987" ] ids
   | _ -> Alcotest.fail "lost the channels");
  (match (must_parse_patch ~id:"calls" (head ^ operator ^ cable (channels "channel:any"))).cables with
   | [ { filter = Filter_channels Connector_laws.Every_channel; _ } ] -> ()
   | _ -> Alcotest.fail "channel:any is every channel");
  let refused label text =
    Alcotest.(check bool) label true
      (Result.is_error (Patchbay_toml.parse_toml ~id:"calls" (head ^ text)))
  in
  refused "no channels" (operator ^ cable "");
  List.iter (fun raw -> refused raw (operator ^ cable (channels raw)))
    [ "any"; "writer:stranger"; "channel:"; "channel:C1,"; "channel:C1,C1"; "channel:D0123";
      "channel:general"; "channel:any,C1" ];
  refused "a wake the host would not keep" (operator ^ cable ~wake:"at_tick" chosen);
  refused "another Keeper's inbox" (operator ^ cable ~to_:"keeper:imp.in.inbox" chosen);
  refused "a group" (operator ^ cable ~to_:"group:builders.in.broadcast" chosen);
  refused "channels on another jack"
    (operator ^ cable ~from:"keeper:desk.out.turn_closed" chosen);
  refused "a patch without operator authority" (cable chosen);
  let save ~operator_keepers doc =
    with_temp_dir (fun config_root ->
        Patchbay_toml.save_atomic ~receiver ~config_root
          ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
          ~existing:None
          ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
          ~is_operator_keeper:(fun name -> List.mem name operator_keepers)
          doc)
  in
  Alcotest.(check bool) "an operator's Keeper" true
    (save ~operator_keepers:[ "desk" ] doc = Ok ());
  let too_long = channels ("channel:G" ^ String.make 64 '1') in
  let oversized = must_parse_patch ~id:"calls" (head ^ operator ^ cable too_long) in
  (match save ~operator_keepers:[ "desk" ] oversized with
   | Error (Patchbay_toml.Save_rejected _) -> ()
   | Error err -> Alcotest.fail (save_error_text err)
   | Ok () -> Alcotest.fail "an oversized owner channel ID was saved");
  match save ~operator_keepers:[] doc with
  | Error (Patchbay_toml.Save_rejected detail) ->
      Alcotest.(check string) "a person's Keeper"
        "keeper:desk is not an operator's Keeper, and out.owner_mention wakes no other" detail
  | Error other -> Alcotest.fail (save_error_text other)
  | Ok () -> Alcotest.fail "a person's Keeper took the cable"

(* The patch of the tests below: a judge, and cables from a Keeper's tool calls
   into their run. *)
let calls_head = "[patch]\nname = \"calls\"\n"
let of_an_operator = "operator_authority = true\n"
let judged_by_check = "judge = \"check\"\n"
let call_judge = "[[judges]]\nid = \"check\"\ninstructions = \"Read the call.\"\n"

let call_cable ?(id = "calls") ?(from = "keeper:imp.out.tool_input")
    ?(to_ = "keeper:imp.in.tool_run") lines =
  Printf.sprintf "[[cables]]\nid = %S\nfrom = %S\nto = %S\n%s" id from to_ lines

let read_calls ?(id = "calls") text =
  must_parse_patch ~id (calls_head ^ of_an_operator ^ text)

let calls_refused label text =
  Alcotest.(check bool) label true
    (Result.is_error (Patchbay_toml.parse_toml ~id:"calls" (calls_head ^ text)))

(* A cable from out.tool_input always says who judges the calls, and no other
   cable does (RFC a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)
let test_a_tool_input_cable_names_its_judge () =
  let doc = read_calls (call_judge ^ call_cable judged_by_check) in
  Alcotest.(check (list (option string)))
    "the cable names its judge" [ Some "check" ]
    (List.map
       (fun (cable : Patchbay_signal.cable) ->
         Option.map Patchbay_first_class.slug_to_string
           (Patchbay_first_class.tool_judge cable.from_jack))
       doc.cables);
  Alcotest.(check bool) "the judge is written back" true
    (must_parse_patch ~id:"calls" (Patchbay_toml.to_toml_string doc) = doc);
  let unnamed = read_calls (call_cable "judge = \"\"\n") in
  Alcotest.(check bool) "a cable that names no judge reads back as it is" true
    (must_parse_patch ~id:"calls" (Patchbay_toml.to_toml_string unnamed) = unnamed);
  calls_refused "a cable that does not say who judges"
    (of_an_operator ^ call_judge ^ call_cable "");
  calls_refused "a judge that is not an id"
    (of_an_operator ^ call_cable "judge = \"Check\"\n");
  calls_refused "a walk as the reader of a tool call"
    (of_an_operator ^ call_cable "review = \"check\"\n");
  calls_refused "two readers"
    (of_an_operator ^ call_judge ^ call_cable (judged_by_check ^ "review = \"check\"\n"));
  calls_refused "a judge on a guest's answer"
    (of_an_operator ^ call_judge
    ^ call_cable ~from:"keeper:imp.out.connector_answer"
        ~to_:"keeper:imp.in.connector_reply" judged_by_check);
  calls_refused "a judge on another cable"
    (of_an_operator ^ call_judge
    ^ call_cable ~from:"keeper:imp.out.turn_closed" ~to_:"keeper:imp.in.inbox"
        judged_by_check);
  calls_refused "a patch without operator authority"
    (call_cable "judge = \"\"\n")

(* The laws keep a call, its run and its judge together: the same Keeper at both
   ends, a judge that the cable's own patch declares, and one judge for a
   Keeper's calls. *)
let test_a_tool_cable_keeps_its_laws () =
  let named ?(patch_id = "calls") keeper = { Patchbay_tool_cables.keeper; patch_id } in
  let expect label refusals docs =
    Alcotest.(check bool) label true
      (Patchbay_tool_cables.check
         (List.map
            (fun (doc : Patchbay_toml.patch_doc) -> (doc.id, doc.judges, doc.cables))
            docs)
      = refusals)
  in
  let sound = read_calls (call_judge ^ call_cable judged_by_check) in
  expect "a judged call to its own Keeper's run" [] [ sound ];
  expect "a call nobody judges"
    [ Tool_cable_laws.Tool_input_unjudged (named "imp") ]
    [ read_calls (call_judge ^ call_cable "judge = \"\"\n") ];
  expect "a judge the patch does not declare"
    [ Tool_cable_laws.Tool_judge_unknown (named "imp", ("calls", walk_slug "check")) ]
    [ read_calls (call_cable judged_by_check) ];
  expect "a call to another Keeper's run"
    [ Tool_cable_laws.Tool_input_elsewhere (named "imp");
      Tool_cable_laws.Tool_run_other_input (named "pat") ]
    [ read_calls (call_judge ^ call_cable ~to_:"keeper:pat.in.tool_run" judged_by_check) ];
  expect "a call into a mailbox"
    [ Tool_cable_laws.Tool_input_elsewhere (named "imp") ]
    [ read_calls (call_judge ^ call_cable ~to_:"keeper:imp.in.inbox" judged_by_check) ];
  expect "something other than a call into the run"
    [ Tool_cable_laws.Tool_run_other_input (named "imp") ]
    [ read_calls (call_cable ~from:"keeper:imp.out.turn_closed" "") ];
  expect "two judgments of one call"
    [ Tool_cable_laws.Tool_input_twice (named "imp") ]
    [ read_calls
        (call_judge ^ call_cable judged_by_check ^ call_cable ~id:"again" judged_by_check) ];
  let other = read_calls ~id:"other" (call_judge ^ call_cable judged_by_check) in
  expect "a second patch that judges the same Keeper's calls"
    [ Tool_cable_laws.Tool_input_twice (named ~patch_id:"other" "imp") ]
    [ sound; other ];
  expect "a judge that only another patch declares"
    [ Tool_cable_laws.Tool_judge_unknown
        (named ~patch_id:"other" "pat", ("other", walk_slug "check")) ]
    [ sound;
      read_calls ~id:"other"
        (call_cable ~from:"keeper:pat.out.tool_input" ~to_:"keeper:pat.in.tool_run"
           judged_by_check) ]

(* A file put in the folder by hand is held to the same laws. One that breaks a
   law on its own is set aside, and the patch that judges the same Keeper's calls
   soundly stays. *)
let test_scanning_holds_a_tool_cable_to_its_laws () =
  with_temp_dir (fun config_root ->
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      let write id text =
        Out_channel.with_open_bin (Patchbay_toml.patch_file_path ~config_root ~id)
          (fun file -> output_string file (calls_head ^ of_an_operator ^ text))
      in
      write "broken" (call_cable "judge = \"\"\n");
      write "sound" (call_judge ^ call_cable judged_by_check);
      let scan = Patchbay_toml.scan_dir ~config_root in
      Alcotest.(check (list string)) "the sound patch stays" [ "sound" ]
        (List.map (fun (doc : Patchbay_toml.patch_doc) -> doc.id) scan.active_patches);
      Alcotest.(check (list (pair string bool))) "the broken one is set aside"
        [ ("broken", true) ]
        (List.map
           (fun (row : Patchbay_toml.refused_patch) ->
             (row.id_or_file, row.reason = Patchbay_toml.Refused_walk_law))
           scan.refused_patches))

(* A save holds the cable to the same laws, over the patches that are enabled
   beside it. *)
let test_a_save_holds_a_tool_cable_to_its_laws () =
  with_temp_dir (fun config_root ->
      let save doc =
        Patchbay_toml.save_atomic ~receiver ~config_root
          ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
          ~existing:None
          ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
          ~is_operator_keeper:(String.equal "imp")
          doc
      in
      let saved label doc =
        match save doc with
        | Ok () -> ()
        | Error refused -> Alcotest.fail (label ^ ": " ^ save_error_text refused)
      in
      let refused label law doc =
        match save doc with
        | Error (Patchbay_toml.Save_walk_refused refusals) ->
            Alcotest.(check bool) label true
              (refusals = [ Patchbay_wiring.Tool_cable_law law ])
        | Error other -> Alcotest.fail (label ^ ": " ^ save_error_text other)
        | Ok () -> Alcotest.fail (label ^ ": it was saved")
      in
      let judged ?enabled id =
        let doc = read_calls ~id (call_judge ^ call_cable judged_by_check) in
        { doc with enabled = Option.value enabled ~default:doc.enabled }
      in
      let of_imp patch_id = { Patchbay_tool_cables.keeper = "imp"; patch_id } in
      refused "a cable that names no judge"
        (Tool_cable_laws.Tool_input_unjudged (of_imp "calls"))
        (read_calls (call_cable "judge = \"\"\n"));
      saved "a judged cable" (judged "calls");
      refused "a second judge of the same Keeper's calls"
        (Tool_cable_laws.Tool_input_twice (of_imp "other"))
        (judged "other");
      saved "a second one that is switched off" (judged ~enabled:false "other");
      (* A file put in the folder by hand that breaks a law on its own. *)
      Out_channel.with_open_bin
        (Patchbay_toml.patch_file_path ~config_root ~id:"broken")
        (fun file ->
          output_string file (calls_head ^ of_an_operator ^ call_cable "judge = \"\"\n"));
      saved "beside a broken patch for the same Keeper" (judged "calls"))

(* The kinds of call the cable takes, by the names [[outside_text]] asks with. *)
let test_a_tool_input_cable_chooses_its_calls () =
  let filters (doc : Patchbay_toml.patch_doc) =
    List.map (fun (cable : Patchbay_signal.cable) -> cable.filter) doc.cables
  in
  let chosen = "when = \"effect:posts_elsewhere,writes_outside\"\n" in
  let doc = read_calls (call_judge ^ call_cable (chosen ^ judged_by_check)) in
  Alcotest.(check bool) "the kinds are as written" true
    (filters doc
    = [ Patchbay_signal.Filter_effects
          [ Outside_text_laws.Posts_elsewhere; Outside_text_laws.Writes_outside ] ]);
  Alcotest.(check bool) "and written back" true
    (must_parse_patch ~id:"calls" (Patchbay_toml.to_toml_string doc) = doc);
  Alcotest.(check bool) "a cable that names no kind takes any" true
    (filters (read_calls (call_judge ^ call_cable judged_by_check))
    = [ Patchbay_signal.Filter_any ]);
  let refused label lines =
    calls_refused label
      (of_an_operator ^ call_judge ^ call_cable (lines ^ judged_by_check))
  in
  List.iter
    (fun raw -> refused raw (Printf.sprintf "when = %S\n" raw))
    [ "effect:"; "effect:posts"; "effect:within"; "effect:runs_code,runs_code";
      "writer:guest"; "channel:any"; "tool:Execute" ];
  refused "a call has no later moment to wait for" "wake = \"carry\"\n";
  refused "leaving the Keeper out leaves out every call" "exclude_actor = true\n";
  calls_refused "kinds of call on another jack"
    (of_an_operator
    ^ call_cable ~from:"keeper:imp.out.turn_closed" ~to_:"keeper:imp.in.inbox" chosen)

(* The host reads the cable for each call that reaches the Gate. A file that is
   no patch holds up a Keeper's calls only where it may hold that Keeper's
   cable. *)
let test_a_tool_cable_is_read_for_its_own_keeper () =
  let open Outside_text_laws in
  with_temp_dir (fun config_root ->
      let dir = Patchbay_toml.patches_dir ~config_root in
      Fs_compat.mkdir_p dir;
      let write name text =
        Out_channel.with_open_bin (Filename.concat dir name) (fun ch ->
            output_string ch text)
      in
      let read ?(keeper_name = "imp") does =
        Patchbay_tool_path.read ~config_root ~keeper_name ~does
      in
      let may_judge label expected keeper_name =
        Alcotest.(check bool) (label ^ ": a judge for " ^ keeper_name) expected
          (Patchbay_tool_path.may_judge ~config_root ~keeper_name)
      in
      let found label takes = function
        | Ok (Some (path : Patchbay_tool_path.t)) ->
            Alcotest.(check string) label "Read the call." path.judge.instructions;
            Alcotest.(check bool) (label ^ ": the kinds it takes") true
              (path.takes = takes)
        | Ok None -> Alcotest.fail (label ^ ": no cable")
        | Error () -> Alcotest.fail (label ^ ": not read")
      in
      let absent label got = Alcotest.(check bool) label true (got = Ok None) in
      let unread label got = Alcotest.(check bool) label true (got = Error ()) in
      let chosen = "when = \"effect:posts_elsewhere,writes_outside\"\n" in
      let kinds = [ Posts_elsewhere; Writes_outside ] in
      let calls ?(head = calls_head) text =
        write "calls.toml" (head ^ of_an_operator ^ text)
      in
      absent "no patch" (read Posts_elsewhere);
      may_judge "no patch" false "imp";
      calls (call_judge ^ call_cable judged_by_check);
      found "a cable that names no kind" Outside_text_vocabulary.askable_effects
        (read Posts_elsewhere);
      calls (call_judge ^ call_cable (chosen ^ judged_by_check));
      found "a call it takes" kinds (read Posts_elsewhere);
      absent "a call it does not take" (read Runs_code);
      let code = call_cable ~id:"code" ("when = \"effect:runs_code\"\n" ^ judged_by_check) in
      let publish = call_cable (chosen ^ judged_by_check) in
      List.iter (fun text ->
          calls (call_judge ^ text);
          found "the matching cable in the same patch" [ Runs_code ] (read Runs_code);
          found "another selection on the same jack" kinds (read Posts_elsewhere);
          absent "an unmatched effect" (read Hands_off))
        [ code ^ publish; publish ^ code ];
      let overlap =
        call_cable ~id:"other"
          ("when = \"effect:writes_outside,runs_code\"\n" ^ judged_by_check)
      in
      calls (call_judge ^ publish ^ overlap);
      unread "one effect shared by two cables stops the call" (read Writes_outside);
      absent "an unrelated effect stays with the Gate" (read Persists);
      calls (call_judge ^ publish);
      absent "a call no rule may name" (read Within);
      absent "another Keeper" (read ~keeper_name:"pat" Posts_elsewhere);
      may_judge "a wired Keeper" true "imp";
      may_judge "a Keeper that is not wired" false "pat";
      let unread_for_both label =
        unread (label ^ ", for a wired Keeper") (read Posts_elsewhere);
        unread (label ^ ", for any other") (read ~keeper_name:"pat" Posts_elsewhere)
      in
      (* It names one Keeper's jack, and may hold any other cable too. *)
      write "broken.toml" "[patch\nfrom = \"keeper:pat.out.tool_input\"\n";
      unread_for_both "a file that is no TOML";
      may_judge "a file that is no TOML" true "pat";
      absent "a file that is no TOML, for a call no rule may name" (read Within);
      write "broken.toml"
        "[patch]\nname = \"notes\"\nenabled = \"yes\"\ndescription = \"\"\"one \\\n  two\"\"\"\n";
      absent "a refused file with long text and no cable"
        (read ~keeper_name:"pat" Posts_elsewhere);
      let ending ?(head = calls_head) ends =
        write "broken.toml"
          (head ^ of_an_operator ^ call_judge ^ "[[cables]]\nid = \"calls\"\n"
          ^ ends ^ chosen ^ judged_by_check)
      in
      let for_its_keeper label =
        unread (label ^ ", for its Keeper") (read ~keeper_name:"pat" Posts_elsewhere);
        absent (label ^ ", for a call it was not to take")
          (read ~keeper_name:"pat" Runs_code);
        found (label ^ ", for another Keeper") kinds (read Posts_elsewhere)
      in
      List.iter
        (fun ends -> ending ends; for_its_keeper ends)
        [ "from = \"keeper:pat.out.tool-input\"\nto = \"keeper:pat.in.tool_run\"\n";
          "from = \"keeper:pat.out.tool_input\"\nto = \"keeper:pat.in.tool-run\"\n" ];
      (* A cable without a jack that can be read is not known by a name in it. *)
      List.iter
        (fun ends ->
          ending ends;
          unread_for_both ends;
          absent (ends ^ "for a call it was not to take")
            (read ~keeper_name:"pat" Runs_code))
        [ "from = \"keeper:pat.out.tool-input\"\nto = \"keeper:pat.in.tool-run\"\n";
          "from = \"Keeper.pat.out.tool_input\"\nto = \"Keeper.pat.in.tool_run\"\n";
          "source = \"keeper:pat.out.tool_input\"\ntarget = \"keeper:pat.in.tool_run\"\n" ];
      ending ~head:(calls_head ^ "enabled = \"yes\"\n")
        "from = \"keeper:pat.out.tool_input\"\nto = \"keeper:pat.in.tool_run\"\n";
      for_its_keeper "a header nobody can read";
      ending ~head:(calls_head ^ "enabled = false\nwhat = 1\n")
        "from = \"keeper:pat.out.tool-input\"\nto = \"keeper:pat.in.tool-run\"\n";
      absent "a patch that is off under a header nobody can read"
        (read ~keeper_name:"pat" Posts_elsewhere);
      let mistyped head =
        write "broken.toml"
          (calls_head ^ of_an_operator ^ call_judge
          ^ head ^ "\nid = \"calls\"\nfrom = \"keeper:pat.out.tool_input\"\n\
             to = \"keeper:pat.in.tool_run\"\n" ^ chosen ^ judged_by_check)
      in
      List.iter
        (fun head ->
          mistyped head;
          for_its_keeper (head ^ " in place of [[cables]]"))
        [ "[[cable]]"; "[cable]"; "[[judges.cables]]" ];
      Unix.unlink (Filename.concat dir "broken.toml");
      write "Not an id.toml"
        (calls_head ^ of_an_operator ^ call_judge
        ^ call_cable ~from:"keeper:pat.out.tool_input" ~to_:"keeper:pat.in.tool_run"
            judged_by_check);
      unread "a cable under a name that is no patch id"
        (read ~keeper_name:"pat" Posts_elsewhere);
      found "the same file, for another Keeper" kinds (read Posts_elsewhere);
      Unix.unlink (Filename.concat dir "Not an id.toml");
      Unix.symlink "someone@somewhere.1" (Filename.concat dir ".#calls.toml");
      found "beside the lock of an editor" kinds (read Posts_elsewhere);
      calls (call_judge ^ call_cable chosen);
      unread "a refused cable that takes the call" (read Posts_elsewhere);
      absent "a refused cable that does not take the call" (read Runs_code);
      absent "a refused cable of another Keeper"
        (read ~keeper_name:"pat" Posts_elsewhere);
      calls ~head:(calls_head ^ "enabled = false\n")
        (call_judge ^ call_cable (chosen ^ judged_by_check));
      absent "a patch that is off" (read Posts_elsewhere);
      may_judge "a patch that is off" false "imp";
      Unix.mkdir (Filename.concat dir "folder.toml") 0o700;
      unread "something that is no file" (read Posts_elsewhere))

(* A file that was read before is not answered for from memory once nobody can
   read it, and it may hold a cable of any Keeper. *)
let test_a_file_nobody_can_read_may_hold_a_tool_cable () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir (fun config_root ->
      let dir = Patchbay_toml.patches_dir ~config_root in
      Fs_compat.mkdir_p dir;
      let file = Filename.concat dir "calls.toml" in
      Out_channel.with_open_bin file (fun ch ->
          output_string ch
            (calls_head ^ of_an_operator ^ call_judge ^ call_cable judged_by_check));
      let read keeper_name =
        Patchbay_tool_path.read ~config_root ~keeper_name
          ~does:Outside_text_laws.Posts_elsewhere
      in
      Alcotest.(check bool) "the wired Keeper has a cable" true
        (match read "imp" with
        | Ok (Some (_ : Patchbay_tool_path.t)) -> true
        | Ok None | Error () -> false);
      Alcotest.(check bool) "another Keeper has none" true (read "pat" = Ok None);
      Unix.chmod file 0o000;
      List.iter
        (fun keeper_name ->
          Alcotest.(check bool) ("not read, for " ^ keeper_name) true
            (read keeper_name = Error ());
          Alcotest.(check bool) ("a judge for " ^ keeper_name) true
            (Patchbay_tool_path.may_judge ~config_root ~keeper_name))
        [ "imp"; "pat" ])

(* A cable from out.connector_answer says who reviews the answer, by a walk id or
   "" for no one, and no other cable does. The patch writes back what it read. *)
let test_a_guest_answer_cable_names_its_reviewer () =
  let head = "[patch]\nname = \"guests\"\noperator_authority = true\n" in
  let answer lines =
    "[[cables]]\nid = \"replies\"\nfrom = \"keeper:imp.out.connector_answer\"\n\
     to = \"keeper:imp.in.connector_reply\"\n" ^ lines
  in
  let refused label expected text =
    match Patchbay_toml.parse_toml ~id:"guests" (head ^ text) with
    | Error (Patchbay_toml.Invalid_schema detail) ->
        Alcotest.(check string) label expected detail
    | Error
        (( Patchbay_toml.Invalid_toml _
         | Patchbay_toml.Unknown_jack _
         | Patchbay_toml.Invalid_graph _ ) as other) ->
        Alcotest.failf "%s: %s" label (Patchbay_toml.parse_error_to_string other)
    | Ok (_ : Patchbay_toml.patch_doc) -> Alcotest.failf "%s was read" label
  in
  let doc =
    must_parse_patch ~id:"guests"
      (head ^ "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n"
      ^ answer "review = \"check\"\n")
  in
  (match doc.cables with
  | [ cable ] ->
      Alcotest.(check (option string))
        "the answer cable names its reviewer" (Some "check")
        (Option.map Patchbay_first_class.slug_to_string
           (Patchbay_first_class.connector_review cable.from_jack));
      Alcotest.(check string)
        "the jack keeps its name" "keeper:imp.out.connector_answer"
        (Patchbay_first_class.out_jack_to_string cable.from_jack);
      (* A passage line keeps the ends as written and reads them back with no
         reviewer: the reviewed cable still owns its lines. *)
      let must label = function
        | Ok jack -> jack
        | Error e -> Alcotest.failf "%s: %s" label e
      in
      let parse_out raw = must raw (Patchbay_first_class.parse_out_jack raw) in
      let parse_in raw = must raw (Patchbay_first_class.parse_in_jack raw) in
      let written_ends =
        {
          Patchbay_signal.from_end = parse_out "keeper:imp.out.connector_answer";
          to_end = parse_in "keeper:imp.in.connector_reply";
        }
      in
      Alcotest.(check bool)
        "the ends a passage line keeps are the cable's" true
        (Patchbay_signal.equal_cable_ends written_ends
           (Patchbay_signal.ends_of_cable cable));
      Alcotest.(check bool)
        "another Keeper's answer jack is another end" false
        (Patchbay_signal.equal_cable_ends
           { written_ends with from_end = parse_out "keeper:pat.out.connector_answer" }
           (Patchbay_signal.ends_of_cable cable))
  | cables -> Alcotest.failf "expected one cable, got %d" (List.length cables));
  Alcotest.(check bool)
    "the reviewer is written back" true
    (must_parse_patch ~id:"guests" (Patchbay_toml.to_toml_string doc) = doc);
  let straight = must_parse_patch ~id:"guests" (head ^ answer "review = \"\"\n") in
  Alcotest.(check (list (option string)))
    "an empty reviewer is no reviewer" [ None ]
    (List.map
       (fun (cable : Patchbay_signal.cable) ->
         Option.map Patchbay_first_class.slug_to_string
           (Patchbay_first_class.connector_review cable.from_jack))
       straight.cables);
  Alcotest.(check bool)
    "a cable without a reviewer is written so that it reads back" true
    (must_parse_patch ~id:"guests" (Patchbay_toml.to_toml_string straight)
    = straight);
  (* A dashboard page opened before the key existed saves the cable without
     it. Read as "no one", that save would drop the reviewer in silence. *)
  refused "an answer cable that does not say who reviews it"
    "[[cables]][0]: a cable from out.connector_answer must say who reviews the \
     answer: 'review' is a walk id of this patch, or \"\" for no one"
    (answer "");
  refused "a reviewer on a guest message cable"
    "[[cables]][0].review: review names a walk only on a cable from \
     out.connector_answer, not out.connector_message"
    "[[cables]]\nid = \"asks\"\nfrom = \"keeper:imp.out.connector_message\"\n\
     to = \"keeper:imp.in.connector_turn\"\nreview = \"check\"\n";
  refused "a reviewer on a walk's cable"
    "[[cables]][0].review: review names a walk only on a cable from \
     out.connector_answer, not out.answered"
    "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n\
     [[cables]]\nid = \"a\"\nfrom = \"walk:check.out.answered\"\n\
     to = \"keeper:imp.in.inbox\"\nreview = \"check\"\n";
  refused "a reviewer that is not a walk id"
    "[[cables]][0].review: slug 'Check' must start and end with lowercase \
     ASCII alphanumeric [a-z0-9]"
    (answer "review = \"Check\"\n")

(* A patch file put in the folder by hand never went through a save, so the
   scan holds it to the walk laws a file can break. Who hosts a walk is not
   written in the file, so the scan refuses nothing on it. *)
let test_scanning_runs_the_walk_laws () =
  with_temp_dir (fun config_root ->
      Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
      let write ?(enabled = true) id walks =
        Out_channel.with_open_bin
          (Patchbay_toml.patch_file_path ~config_root ~id)
          (fun file ->
            output_string file
              (Printf.sprintf
                 "[patch]\nname = %S\nenabled = %b\noperator_authority = true\n%s"
                 id enabled walks))
      in
      let walk keeper =
        Printf.sprintf "[[walks]]\nid = \"imp-guest\"\nkeeper = %S\n" keeper
      in
      (* A walk that reads its host's memory, as the save laws read it. *)
      let recalls = walk "imp" ^ "memory = \"digest\"\n" in
      let answers_to keeper =
        Printf.sprintf
          "[[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\n"
          keeper
      in
      let guest = walk_slug "imp-guest" in
      write "once" (walk "imp");
      write "borrowed" (walk "pat");
      write "twice" (walk "imp" ^ walk "imp");
      write ~enabled:false "off" (walk "imp" ^ walk "imp");
      write "recalls" (recalls ^ answers_to "imp");
      write "leaks" (recalls ^ "tools = [\"masc_web_search\"]\n");
      write "tells" (recalls ^ answers_to "ana");
      let reviewed = walk "imp" ^ "review = \"check\"\n" in
      write "checked"
        (reviewed ^ "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n");
      write "unchecked" reviewed;
      (* A file written for the old guest path, a walk between the guest
         jacks, is set aside like any other the laws refuse. *)
      write "guests-old"
        (reviewed
        ^ "[[walks]]\nid = \"check\"\nkeeper = \"imp\"\n\
           [[cables]]\nid = \"asks\"\nfrom = \"keeper:imp.out.connector_message\"\n\
           to = \"walk:imp-guest.in.run\"\n\
           [[cables]]\nid = \"replies\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:imp.in.connector_reply\"\n");
      let scan = Patchbay_toml.scan_dir ~config_root in
      Alcotest.(check (list string)) "the patches the laws leave"
        [ "borrowed"; "checked"; "off"; "once"; "recalls" ]
        (List.map
           (fun (patch : Patchbay_toml.patch_doc) -> patch.id)
           scan.active_patches);
      let refused id refusal =
        (id, "walk_law", Patchbay_walks.refusal_to_string refusal)
      in
      let old_path = { Patchbay_walks.connector_keeper = "imp"; patch_id = "guests-old" } in
      Alcotest.(check (list (triple string string string)))
        "each patch with a walk the laws refuse is set aside, with the law"
        [
          ( "guests-old",
            "walk_law",
            String.concat "; "
              (List.map Patchbay_walks.refusal_to_string
                 [
                   Patch_walk_laws.Connector_message_elsewhere old_path;
                   Patch_walk_laws.Connector_reply_other_input old_path;
                   Patch_walk_laws.Connector_path_unpaired old_path;
                 ]) );
          refused "leaks" (Patch_walk_laws.Digest_sends_outside ("leaks", guest));
          refused "tells" (Patch_walk_laws.Digest_answer_elsewhere ("tells", guest));
          refused "twice" (Patch_walk_laws.Duplicate_walk ("twice", guest));
          refused "unchecked"
            (Patch_walk_laws.Review_missing ("unchecked", guest));
        ]
        (List.map
           (fun (row : Patchbay_toml.refused_patch) ->
             ( row.id_or_file,
               Patchbay_toml.refused_reason_to_string row.reason,
               row.detail ))
           scan.refused_patches))

(* A walk runs a Keeper's persona and runtime, so a patch that
   declares one is written and deleted with Operator authority, as a patch
   with an in.act cable is. *)
let guard_header = "[patch]\nname = \"Approval\"\noperator_authority = true\n"

let guard_row =
  {|
[[outside_text]]
keeper = "desk"
writers = ["guest", "linked_person", "web"]
ask = ["hands_off", "sends_to_network"]
|}

let test_outside_text_posture_changes () =
  let module T = Patchbay_toml in
  let open Outside_text_laws in
  let row name = { rule_keeper = name; rule_writers = [Guest]; rule_ask = [Runs_code] } in
  let rows = [row "desk"; row "desk"; row "lobby"] in
  let state = ref (T.Registered Native_read) and lookups = ref [] in
  let keeper name =
    lookups := name :: !lookups;
    if String.equal name "desk" then !state else T.Registered Native_none
  in
  let problems () = T.outside_text_problems ~keeper rows in
  Alcotest.(check (list string)) "read and none can honor requests" [] (problems ());
  Alcotest.(check (list string)) "one read per Keeper" ["desk"; "lobby"] (List.rev !lookups);
  List.iter (fun posture ->
    state := posture;
    match problems () with
    | [detail] ->
        Alcotest.(check bool) "the operator sees the affected Keeper" true
          (String.includes ~affix:"desk" detail)
    | [] | _ :: _ -> Alcotest.fail "expected one problem for both desk rules")
    [T.Registered Native_full; T.Not_registered; T.Posture_unavailable];
  state := T.Registered No_client;
  Alcotest.(check (list string)) "registered before the first client" [] (problems ());
  state := T.Registered Native_read;
  Alcotest.(check (list string)) "fixed at next read" [] (problems ())

let test_writer_rules () =
  let module T = Patchbay_toml in
  let open Outside_text_laws in
  let doc = must_parse_patch ~id:"p" (guard_header ^ guard_row ^ guard_row) in
  let rows = must_parse_patch ~id:"p" (T.to_toml_string doc) in
  let rule =
    { rule_keeper = "desk"; rule_writers = [Guest; Linked_person; Web];
      rule_ask = [Hands_off; Sends_to_network] }
  in
  Alcotest.(check bool) "both rows survive save" true (rows.outside_text = [rule; rule]);
  Alcotest.(check bool) "protected independently of any walk" true
    (T.needs_operator_authority doc);
  Alcotest.(check bool) "a service cannot add the rule" true
    (Result.is_error (authorize_write ~caller:T.Service ~existing:None ~candidate:doc));
  Alcotest.(check bool) "a service cannot drop the rule" true
    (Result.is_error (T.authorize_delete ~caller:T.Service ~existing:doc));
  let reject label toml =
    Alcotest.(check bool) label true (Result.is_error (T.parse_toml ~id:"p" toml))
  in
  reject "no operator authority" ("[patch]\nname = \"x\"\n" ^ guard_row);
  reject "stray field" (guard_header ^ guard_row ^ "override = true\n");
  let row writers ask =
    guard_header ^ "[[outside_text]]\nkeeper=\"desk\"\nwriters=[" ^ writers ^ "]\nask=[" ^ ask ^ "]\n"
  in
  List.iter (fun (label, writers, ask) -> reject label (row writers ask))
    [ "no writer", "", {|"hands_off"|};
      "unknown writer", {|"visitor"|}, {|"hands_off"|};
      "no task", {|"bot"|}, "";
      "unknown effect", {|"bot"|}, {|"execute"|};
      "local read", {|"bot"|}, {|"within"|};
      "local read beside a task", {|"bot"|}, {|"hands_off", "within"|} ];
  let answers = must_parse_patch ~id:"p" (row {|"stranger"|} {|"answers_here"|}) in
  Alcotest.(check bool) "an answer in the same conversation" true
    ((must_parse_patch ~id:"p" (T.to_toml_string answers)).outside_text
     = [ { rule_keeper = "desk"; rule_writers = [Stranger]; rule_ask = [Answers_here] } ]);
  List.iter (fun writer ->
    Alcotest.(check bool) "writer name reads back" true
      (Outside_text_vocabulary.standing_named (Outside_text_vocabulary.standing writer) = Some writer))
    Outside_text_vocabulary.standings;
  List.iter (fun kind ->
    Alcotest.(check bool) "effect name reads back" true
      (Outside_text_vocabulary.effect_named (Outside_text_vocabulary.effect_name kind) = Some kind))
    Outside_text_vocabulary.askable_effects

(* A rule for a name that no Keeper has would be saved and guard nobody, and
   an event sent to that name could never be delivered. *)
let test_a_patch_names_a_keeper_that_can_exist () =
  let accepted toml =
    Result.is_ok (Patchbay_toml.parse_toml ~id:"p" (guard_header ^ toml))
  in
  let rule keeper =
    Printf.sprintf
      "[[outside_text]]\nkeeper = %S\nwriters = [\"guest\"]\nask = [\"hands_off\"]\n"
      keeper
  and cable keeper =
    Printf.sprintf
      "[[cables]]\nid = \"told\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
       to = \"keeper:%s.in.inbox\"\n"
      keeper
  in
  Alcotest.(check bool) "a rule for desk" true (accepted (rule "desk"));
  Alcotest.(check bool) "a cable to desk" true (accepted (cable "desk"));
  Alcotest.(check bool) "a rule for Desk" false (accepted (rule "Desk"));
  Alcotest.(check bool) "a cable to Desk" false (accepted (cable "Desk"))

let test_refused_cables_only_hold_possible_matches () =
  let module T = Patchbay_toml in
  with_temp_dir (fun config_root ->
    let file = T.patch_file_path ~config_root ~id:"p" in
    let write text = Out_channel.with_open_bin file (fun ch -> output_string ch text) in
    let read ?(keeper_name = "imp") ?(writer = Outside_text_laws.Stranger) side =
      Patchbay_connector_path.read ~scan:(T.scan_cables ~config_root) ~keeper_name ~writer side
    in
    let absent label path =
      Alcotest.(check bool) label true (path = Ok Patchbay_connector_path.Not_wired)
    in
    let unread label path = Alcotest.(check bool) label true (Result.is_error path) in
    let dir = T.patches_dir ~config_root in
    absent "no folder" (read `Message);
    Out_channel.with_open_bin dir ignore;
    unread "directory scan failed" (read `Message);
    Unix.unlink dir;
    Unix.mkdir dir 0o700;
    let asks =
      {|
[[cables]]
id = "asks"
from = "keeper:imp.out.connector_message"
to = "keeper:imp.in.connector_turn"
when = "writer:stranger"
|}
    and answers =
      {|
[[cables]]
id = "answers"
from = "keeper:imp.out.connector_answer"
to = "keeper:imp.in.connector_reply"
when = "writer:linked_person"
|}
    in
    let broken = asks ^ answers in
    write (guard_header ^ broken);
    unread "a missing review refuses the whole patch" (read `Message);
    unread "a selected answer needs its review" (read ~writer:Linked_person `Answer);
    absent "another writer's answer" (read `Answer);
    absent "another writer's request" (read ~writer:Linked_person `Message);
    absent "another Keeper" (read ~keeper_name:"nova" `Message);
    write (guard_header ^ "enabled = false\n" ^ broken);
    absent "disabled even though malformed" (read `Message);
    write (guard_header ^ "enabled = \"yes\"\n" ^ broken);
    unread "a header nobody can read" (read `Message);
    absent "a header nobody can read, for another Keeper" (read ~keeper_name:"nova" `Message);
    write
      (guard_header
      ^ {|mounted = ["keeper:Foo"]

[[cables]]
id = "told"
from = "domain:tasks.out.task_submitted"
to = "keeper:Foo.in.inbox"
|});
    Alcotest.(check int) "refused for a Keeper that cannot exist" 1
      (List.length (T.scan_dir ~config_root).refused_patches);
    absent "such a Keeper's cable holds no request" (read `Message);
    absent "such a Keeper's cable holds no answer" (read `Answer);
    write (guard_header ^ asks);
    unread "walk law rejected the unpaired cable" (read `Message);
    absent "unpaired request does not name an answer" (read `Answer);
    write (guard_header ^ asks ^ answers ^ "review = \"\"\n");
    Alcotest.(check bool) "a repair takes effect" true
      (match read `Message with
       | Ok (Carried _) -> true
       | Ok (Not_wired | Filtered _ | Turned_off _) | Error _ -> false);
    let before = T.scan_cables ~config_root in
    write "[patch";
    let seen = Patchbay_connector_path.read ~scan:before ~keeper_name:"imp" ~writer:Stranger in
    let side = function
      | Ok (Patchbay_connector_path.Carried _) -> "carried"
      | Ok (Filtered _) -> "filtered"
      | Ok (Turned_off _) -> "disabled"
      | Ok Not_wired -> "not wired"
      | Error _ -> "unread"
    in
    Alcotest.(check (pair string string)) "same policy for request and answer"
      ("carried", "filtered") (side (seen `Message), side (seen `Answer));
    Alcotest.(check bool) "approval rules use that same read" true
      (T.cable_rules_for before ~keeper_name:"imp" = Outside_text_laws.Rules_read []);
    unread "damaged after a good read" (read `Answer);
    Unix.unlink file;
    Unix.mkdir file 0o700;
    unread "not a regular file" (read `Message))

let test_approval_is_independent_of_a_bad_route () =
  let module T = Patchbay_toml in
  let open Outside_text_laws in
  with_temp_dir (fun config_root ->
    let rules () = T.outside_text_rules ~config_root in
    let file = T.patch_file_path ~config_root ~id:"p" in
    let write text = Out_channel.with_open_bin file (fun ch -> output_string ch text) in
    let decide_for keeper writer kind =
      decide Int.equal String.equal { person_manages = (fun (_ : int) -> false); console_manages = false }
        keeper (rules ()) (Recorded [writer])
        (fun _ _ -> Admitted_guest) Nobody kind
    in
    let guest = Slack_account (Some "T1", "U1") in
    let verdict label expected got = Alcotest.(check bool) label true (got = expected) in
    verdict "new workspace" Run (decide_for "desk" guest Hands_off);
    Unix.mkdir (T.patches_dir ~config_root) 0o700;
    write (guard_header ^ guard_row);
    verdict "matching writer and effect" Ask (decide_for "desk" guest Hands_off);
    verdict "other Keeper" Run (decide_for "desk-2" guest Hands_off);
    verdict "other writer" Run (decide_for "desk" Workspace Hands_off);
    verdict "other effect" Run (decide_for "desk" guest Persists);
    let broken = "\n[[cables]]\nfrom = \"no such jack\"\n" in
    write (guard_header ^ guard_row ^ broken);
    Alcotest.(check int) "graph rejected" 1 (List.length (T.scan_dir ~config_root).refused_patches);
    verdict "bad cable preserves human approval" Ask (decide_for "desk" guest Hands_off);
    verdict "bad cable adds no other demand" Run (decide_for "desk" guest Runs_code);
    write (guard_header ^ "enabled = false\n" ^ guard_row ^ broken);
    verdict "a valid switch disables it" Run (decide_for "desk" guest Hands_off);
    write (guard_header ^ "enabled = 'false'\n" ^ guard_row);
    verdict "not a valid switch" Rules_unread (rules ());
    write (guard_header ^ "[[outside_text]]\nkeeper = \"desk\"\n");
    verdict "invalid policy does not mean empty" Rules_unread (rules ());
    verdict "no approval for an in-place answer" Run (decide_for "desk" guest Answers_here);
    write "[";
    verdict "invalid document" Rules_unread (rules ());
    write (guard_header ^ broken);
    verdict "unrelated cable typo cannot affect approval" (Rules_read []) (rules ());
    Unix.unlink file;
    Unix.mkdir file 0o700;
    verdict "directory in place of a policy file" Rules_unread (rules ()))

let test_a_patch_with_walks_is_an_operators () =
  let walk_doc = must_parse_patch ~id:"p" (walk_head ^ guest_walk) in
  let unflagged = { walk_doc with authority = Patchbay_toml.Shared } in
  let plain = must_parse_patch ~id:"p" "[patch]\nname = \"x\"\n" in
  let keeper = Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice") in
  let expect_authority_required label result =
    match result with
    | Error (Patchbay_toml.Operator_authority_required (_ : string)) -> ()
    | Error
        (( Patchbay_toml.Protected_patch_immutable_by_keeper _
         | Patchbay_toml.Owned_by_another _
         | Patchbay_toml.Owner_set_by_server _
         | Patchbay_toml.Connector_path_unvouched _
         | Patchbay_toml.Keeper_owner_unread _ ) as err) ->
        Alcotest.failf "%s: refused as %s" label
          (Patchbay_toml.auth_error_to_string err)
    | Ok _ -> Alcotest.failf "%s: accepted" label
  in
  let expect_protected label result =
    match result with
    | Error (Patchbay_toml.Protected_patch_immutable_by_keeper id) ->
        Alcotest.(check string) label "p" id
    | Error
        (( Patchbay_toml.Operator_authority_required _
         | Patchbay_toml.Owned_by_another _
         | Patchbay_toml.Owner_set_by_server _
         | Patchbay_toml.Connector_path_unvouched _
         | Patchbay_toml.Keeper_owner_unread _ ) as err) ->
        Alcotest.failf "%s: refused as %s, not as a protected patch" label
          (Patchbay_toml.auth_error_to_string err)
    | Ok _ -> Alcotest.failf "%s: accepted" label
  in
  let expect_allowed label result =
    match result with
    | Ok _ -> ()
    | Error err ->
        Alcotest.failf "%s: %s" label (Patchbay_toml.auth_error_to_string err)
  in
  Alcotest.(check bool) "a patch with a walk needs operator authority" true
    (Patchbay_toml.needs_operator_authority walk_doc);
  Alcotest.(check bool) "a patch with no walk and no operator cable does not"
    false
    (Patchbay_toml.needs_operator_authority plain);
  (* A Keeper declares no walk, with the flag or without it. *)
  expect_authority_required "a Keeper saves a walk with operator_authority"
    (authorize_write ~caller:keeper ~existing:None
       ~candidate:walk_doc);
  expect_authority_required "a Keeper saves a walk without operator_authority"
    (authorize_write ~caller:keeper ~existing:None
       ~candidate:unflagged);
  (* An Operator declares a walk only in a patch that says it is an
     Operator's. *)
  expect_authority_required "an Operator saves a walk without operator_authority"
    (authorize_write ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
       ~candidate:unflagged);
  expect_allowed "an Operator saves a walk with operator_authority"
    (authorize_write ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
       ~candidate:walk_doc);
  (match
     Patchbay_toml.parse_toml ~id:"p" ("[patch]\nname = \"x\"\n" ^ guest_walk)
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error
      (( Patchbay_toml.Invalid_toml _
       | Patchbay_toml.Unknown_jack _
       | Patchbay_toml.Invalid_graph _ ) as other) ->
      Alcotest.failf "a walk patch without operator_authority: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "a walk patch without operator_authority was read");
  (* A Keeper changes or deletes no patch with a walk, a hand-made one whose
     flag is off included. *)
  expect_protected "a Keeper overwrites an Operator's walk patch"
    (authorize_write ~caller:keeper ~existing:(Some walk_doc)
       ~candidate:plain);
  expect_protected "a Keeper overwrites a walk patch whose flag is off"
    (authorize_write ~caller:keeper ~existing:(Some unflagged)
       ~candidate:plain);
  expect_protected "a Keeper deletes an Operator's walk patch"
    (Patchbay_toml.authorize_delete ~caller:keeper ~existing:walk_doc);
  expect_protected "a Keeper deletes a walk patch whose flag is off"
    (Patchbay_toml.authorize_delete ~caller:keeper ~existing:unflagged);
  expect_allowed "a Keeper deletes a patch with no walk"
    (Patchbay_toml.authorize_delete ~caller:keeper ~existing:plain);
  expect_allowed "an Operator deletes a walk patch"
    (Patchbay_toml.authorize_delete ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
       ~existing:walk_doc);
  (* The save asks the same question and writes nothing. *)
  let expected =
    match
      authorize_write ~caller:keeper ~existing:None
        ~candidate:walk_doc
    with
    | Error err -> Patchbay_toml.auth_error_to_string err
    | Ok (_ : Patchbay_toml.patch_doc) -> Alcotest.fail "a Keeper's walk passed authorize_write"
  in
  with_temp_dir (fun config_root ->
      match save_atomic ~config_root ~caller:keeper ~existing:None walk_doc with
      | Error (Patchbay_toml.Save_rejected reason) ->
          Alcotest.(check string) "a Keeper's walk save is an authority refusal"
            expected reason;
          Alcotest.(check bool) "the refused patch is not written" false
            (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p"))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "a Keeper's walk came back as unproduced cables: %s"
            (String.concat "; "
               (List.map Patchbay_toml.unproduced_cable_to_string errs))
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "a Keeper's walk came back as a walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "a Keeper's walk came back as a storage failure: %s"
            detail
      | Ok () -> Alcotest.fail "a Keeper saved a patch with a walk")

(* The law sees a cable by its walk ends: an answer into the inbox of the
   walk's own Keeper is [To_host_inbox]; any other inbox is [To_other]. *)
let test_a_cable_as_the_walk_law_reads_it () =
  let guest = walk_slug "imp-guest" in
  let other = walk_slug "other" in
  let walks : Patchbay_walks.walk list =
    [
      {
        id = guest;
        keeper = "imp";
        tools = [];
        memory = Patch_walk_laws.Memory_none;
        sites = [];
        runtime = None;
        review = None;
        instructions = "";
      };
    ]
  in
  let read ~from_owner ~from_port ~to_target ~to_port =
    Patchbay_walks.law_cable ~patch_id:"p" ~walks
      (make_cable ~id:"c" ~from_owner ~from_port ~to_target ~to_port ())
  in
  let expect label cable_from cable_to actual =
    Alcotest.(check bool) label true
      (actual = { Patch_walk_laws.cable_from; cable_to })
  in
  let walk_addr = Patchbay_first_class.Mod_walk guest in
  expect "an answer into the walk's own Keeper's inbox"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_answered))
    Patch_walk_laws.To_host_inbox
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_answered
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "an answer into another Keeper's inbox"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_answered))
    Patch_walk_laws.To_other
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_answered
       ~to_target:(Patchbay_first_class.Mod_keeper "pat")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "a blocked walk into its own Keeper's inbox"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_blocked))
    Patch_walk_laws.To_host_inbox
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_blocked
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "a failed walk into another walk's run"
    (Patch_walk_laws.From_walk (("p", guest), Patch_walk_laws.Walk_failed))
    (Patch_walk_laws.To_walk_run ("p", other))
    (read ~from_owner:walk_addr ~from_port:Patchbay_first_class.Out_walk_failed
       ~to_target:(Patchbay_first_class.Mod_walk other)
       ~to_port:Patchbay_first_class.In_walk_run);
  expect "a walk the patch does not declare has no Keeper here"
    (Patch_walk_laws.From_walk (("p", other), Patch_walk_laws.Walk_answered))
    Patch_walk_laws.To_other
    (read ~from_owner:(Patchbay_first_class.Mod_walk other)
       ~from_port:Patchbay_first_class.Out_walk_answered
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  expect "a Keeper's turn into its own inbox is no walk's"
    Patch_walk_laws.From_other Patch_walk_laws.To_other
    (read ~from_owner:(Patchbay_first_class.Mod_keeper "imp")
       ~from_port:Patchbay_first_class.Out_turn_closed
       ~to_target:(Patchbay_first_class.Mod_keeper "imp")
       ~to_port:Patchbay_first_class.In_keeper_inbox);
  (* A connector jack is read with its Keeper and patch, and an answer cable
     with the walk it names as its reviewer. *)
  let imp_guests = { Patchbay_walks.connector_keeper = "imp"; patch_id = "p" } in
  let keeper_imp = Patchbay_first_class.Mod_keeper "imp" in
  expect "a guest message into the Keeper's guest turn"
    (Patch_walk_laws.From_connector_message imp_guests)
    (Patch_walk_laws.To_connector_turn imp_guests)
    (read ~from_owner:keeper_imp ~from_port:Patchbay_first_class.Out_connector_message
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_connector_turn);
  expect "a guest message into a walk"
    (Patch_walk_laws.From_connector_message imp_guests)
    (Patch_walk_laws.To_walk_run ("p", guest))
    (read ~from_owner:keeper_imp ~from_port:Patchbay_first_class.Out_connector_message
       ~to_target:walk_addr ~to_port:Patchbay_first_class.In_walk_run);
  expect "a guest answer straight to the guests"
    (Patch_walk_laws.From_connector_answer (imp_guests, None))
    (Patch_walk_laws.To_connector_reply imp_guests)
    (read ~from_owner:keeper_imp
       ~from_port:(Patchbay_first_class.Out_connector_answer { review = None })
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_connector_reply);
  expect "a guest answer through its reviewer"
    (Patch_walk_laws.From_connector_answer (imp_guests, Some ("p", guest)))
    (Patch_walk_laws.To_connector_reply imp_guests)
    (read ~from_owner:keeper_imp
       ~from_port:(Patchbay_first_class.Out_connector_answer { review = Some guest })
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_connector_reply);
  expect "a tool call is no walk's and no guest's"
    Patch_walk_laws.From_other Patch_walk_laws.To_other
    (read ~from_owner:keeper_imp
       ~from_port:(Patchbay_first_class.Out_tool_input { judge = Some guest })
       ~to_target:keeper_imp ~to_port:Patchbay_first_class.In_tool_run)

(* Two patches declare a walk of the same name, and each sends its answer to
   its own Keeper. An answer the first patch's walk made goes through the
   first patch's cable alone, when that cable is asked for; no cable hears it
   as an ordinary event. *)
let test_a_walks_end_leaves_only_by_its_own_patch () =
  let patch id keeper =
    must_parse_patch ~id
      (walk_head ^ guest_walk
      ^ Printf.sprintf
          "[[cables]]\nid = \"answer\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\n\
           [[cables]]\nid = \"block\"\nfrom = \"walk:imp-guest.out.blocked\"\n\
           to = \"keeper:%s.in.inbox\"\n\
           [[cables]]\nid = \"later\"\nfrom = \"walk:imp-guest.out.answered\"\n\
           to = \"keeper:%s.in.inbox\"\nwake = \"carry\"\n"
          keeper keeper keeper)
  in
  let first = patch "first" "ana" and second = patch "second" "bo" in
  let answered =
    {
      (envelope_with (Patchbay_signal.Walk_ended Patchbay_signal.Walk_answered))
      with
      source = Patchbay_first_class.Mod_walk (walk_slug "imp-guest");
    }
  in
  let woken effects =
    List.map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; patch_id; cable_id; wake; _ }
          ->
            Printf.sprintf "%s by %s/%s, %s" keeper_name patch_id cable_id
              (Patchbay_first_class.wake_mode_to_string wake)
        | _ -> "another effect")
      effects
  in
  let owner ~subject_key:_ = None in
  let opens ~assuming:_ (_ : Patchbay_signal.gate_condition) =
    Patchbay_engine.Gate_opens
  in
  Alcotest.(check (list string))
    "an ordinary routing step sends a walk's answer nowhere" []
    (woken
       (Patchbay_engine.step_trigger ~patches:[ first; second ] ~rosters:[]
          ~owner_of_subject:owner ~eval_gate:opens answered));
  let through ~patch_id ~cable_ids =
    woken
      (Patchbay_engine.step_walk_end ~patch_id ~cable_ids
         ~patches:[ first; second ] ~rosters:[] ~owner_of_subject:owner
         ~eval_gate:opens answered)
  in
  Alcotest.(check (list string))
    "the first patch's answer reaches its own Keeper"
    [ "ana by first/answer, now" ]
    (through ~patch_id:"first" ~cable_ids:[ "answer" ]);
  Alcotest.(check (list string))
    "two cables into one Keeper give one wake, the most urgent"
    [ "ana by first/answer, now" ]
    (through ~patch_id:"first" ~cable_ids:[ "later"; "answer" ]);
  Alcotest.(check (list string))
    "an answer does not leave by the cable of a block" []
    (through ~patch_id:"first" ~cable_ids:[ "block" ]);
  Alcotest.(check (list string))
    "a patch that is not there sends nothing" []
    (through ~patch_id:"third" ~cable_ids:[ "answer" ]);
  Alcotest.(check (list string))
    "the cables of the first patch an answer may leave by"
    [ "answer"; "later" ]
    (Patchbay_engine.walk_end_cables ~patch:first answered);
  Alcotest.(check (list string))
    "an ordinary event leaves by no walk's cable" []
    (Patchbay_engine.walk_end_cables ~patch:first
       (envelope_with Patchbay_signal.Turn_closed))

let suites =
  [ ( "patchbay_judges"
    , [ Alcotest.test_case "[[judges]] round trip" `Quick test_judges_round_trip
      ; Alcotest.test_case "a judges section refuses what it does not take" `Quick
            test_a_judges_section_refuses_what_it_does_not_take
      ; Alcotest.test_case "a judge alone is an operator's" `Quick
            test_a_judge_alone_is_an_operators
      ] )
  ; ( "patchbay_walks"
    , [ Alcotest.test_case "[[walks]] round trip" `Quick test_walks_round_trip
      ; Alcotest.test_case "walks are written as the shared file" `Quick
            test_walks_are_written_as_the_shared_file
      ; Alcotest.test_case "a walk table refuses what it does not take"
            `Quick test_a_walk_table_refuses_what_it_does_not_take
      ; Alcotest.test_case "a walk's hash tells its reviewer" `Quick
            test_a_walks_hash_tells_its_reviewer
      ; Alcotest.test_case "a declared walk is placed" `Quick
            test_a_declared_walk_is_placed
      ; Alcotest.test_case "a cable asks for the walk its patch declares"
            `Quick test_a_cable_asks_for_the_walk_its_patch_declares
      ; Alcotest.test_case "scanning runs the walk laws" `Quick
            test_scanning_runs_the_walk_laws
      ; Alcotest.test_case "saving runs the walk laws" `Quick
            test_saving_runs_the_walk_laws
      ; Alcotest.test_case "an owner-mention cable names its channels" `Quick
            test_an_owner_mention_cable_names_its_channels
      ; Alcotest.test_case "saving holds the guest path to its laws" `Quick
            test_saving_holds_the_guest_path_to_its_laws
      ; Alcotest.test_case "a refused Slack selection preserves the current grant" `Quick
            test_slack_selection_limits
      ; Alcotest.test_case "a guest answer cable names its reviewer" `Quick
            test_a_guest_answer_cable_names_its_reviewer
      ; Alcotest.test_case "a tool-input cable names its judge" `Quick
            test_a_tool_input_cable_names_its_judge
      ; Alcotest.test_case "a tool-input cable chooses its calls" `Quick
            test_a_tool_input_cable_chooses_its_calls
      ; Alcotest.test_case "a tool cable keeps its laws" `Quick
            test_a_tool_cable_keeps_its_laws
      ; Alcotest.test_case "a scan holds a tool cable to its laws" `Quick
            test_scanning_holds_a_tool_cable_to_its_laws
      ; Alcotest.test_case "a save holds a tool cable to its laws" `Quick
            test_a_save_holds_a_tool_cable_to_its_laws
      ; Alcotest.test_case "a tool cable is read for its own Keeper" `Quick
            test_a_tool_cable_is_read_for_its_own_keeper
      ; Alcotest.test_case "a file nobody can read may hold a tool cable" `Quick
            test_a_file_nobody_can_read_may_hold_a_tool_cable
      ; Alcotest.test_case "a patch with walks is an Operator's" `Quick
            test_a_patch_with_walks_is_an_operators
      ; Alcotest.test_case "approval diagnostics follow the current posture" `Quick
            test_outside_text_posture_changes
      ; Alcotest.test_case "approval rules read back and require authority" `Quick
            test_writer_rules
      ; Alcotest.test_case "a patch names a Keeper that can exist" `Quick
            test_a_patch_names_a_keeper_that_can_exist
      ; Alcotest.test_case "refused cables only hold possible matches" `Quick
            test_refused_cables_only_hold_possible_matches
      ; Alcotest.test_case "a cable failure keeps its own approval policy" `Quick
            test_approval_is_independent_of_a_bad_route
      ; Alcotest.test_case "a cable as the walk law reads it" `Quick
            test_a_cable_as_the_walk_law_reads_it
      ; Alcotest.test_case
            "a walk's end leaves only by its own patch's cable" `Quick
            test_a_walks_end_leaves_only_by_its_own_patch
      ] )
  ]
