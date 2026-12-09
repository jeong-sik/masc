(** The patch templates this masc build ships
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.9).

    Every template reads and saves as a patch does, ships turned off, and
    starts every cable from a jack a producer rings. masc reads templates from
    the binary instead of seeding them into a workspace, and Query.patchbay
    offers them. [make-and-review] is walked through the routing engine with
    the envelopes its producers ring. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module Patchbay_templates = Masc.Patchbay_templates

let shipped = Patchbay_templates.shipped ()

let refusal_to_string (r : Patchbay_toml.refused_patch) =
  Printf.sprintf "%s (%s): %s" r.id_or_file
    (Patchbay_toml.refused_reason_to_string r.reason)
    r.detail

(* A refusal names a file by its path and a template by its id. *)
let refusal_key : Patchbay_templates.refusal -> string = function
  | Patchbay_templates.Invalid_file_name { file; detail = _ } ->
      "file " ^ file
  | Patchbay_templates.Unreadable { template_id } ->
      "unreadable " ^ FC.slug_to_string template_id
  | Patchbay_templates.Unparsable { template_id; error } ->
      Printf.sprintf "%s %s"
        (Patchbay_toml.refused_reason_to_string
           (Patchbay_toml.refused_reason_of_parse_error error))
        (FC.slug_to_string template_id)

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | st ->
      if st.Unix.st_kind = Unix.S_DIR then (
        Array.iter (fun entry -> rm_rf (Filename.concat path entry)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_templates_test_" "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> fn dir)

let test_every_template_reads () =
  List.iter
    (fun r ->
      Alcotest.failf "template refused: %s"
        (refusal_to_string (Patchbay_templates.to_refused_patch r)))
    shipped.refused;
  Alcotest.(check bool)
    "this build ships a template" true (shipped.templates <> [])

(* Saving runs the checks a patch gets before it lands: id, name, authority,
   graph and a canonical round trip. The saved file reads back as the
   template. *)
let test_every_template_saves_as_a_patch () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      with_temp_dir (fun config_root ->
          (match
             Patchbay_toml.save_atomic ~config_root
               ~caller:Patchbay_toml.Operator ~existing:None template
           with
          | Ok () -> ()
          | Error (Patchbay_toml.Save_rejected detail)
          | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
              Alcotest.failf "%s does not save: %s" template.id detail);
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
    shipped.templates

(* Every cable starts from a jack a producer rings. The engine rings a
   utility's output and a stall notice itself, and whether they ring depends
   on the subjects, filters and progress it matches at run time. A template
   that starts a cable from one needs an engine walk of its own, like
   make-and-review's below, and an exception here that names that walk. *)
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
            (P.produces cable.from_jack))
        template.cables)
    shipped.templates

(* A template names roles, not the modules of a workspace. *)
let test_every_template_ships_turned_off () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      Alcotest.(check bool) (template.id ^ " is enabled") false template.enabled)
    shipped.templates

(* A copy seeded into a workspace's config root would sit where nothing reads
   it. *)
let test_templates_are_read_in_place () =
  Alcotest.(check bool)
    "the directory is not seeded" false
    (Common.seeds_into_fresh_config_root Common.patch_templates_dirname);
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      let rel =
        Printf.sprintf "%s/%s.toml" Common.patch_templates_dirname template.id
      in
      Alcotest.(check bool)
        (rel ^ " is not seeded") false
        (Common.seeds_into_fresh_config_root rel))
    shipped.templates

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
    (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.templates);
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
        id_detail "nested/deep" );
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
    (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.templates)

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
      shipped.templates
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
      reading = Patchbay_engine.Every_member_read;
    };
  ]

let created ?created_by task_id =
  P.Task_moved
    {
      event_id = "ev-" ^ task_id;
      task_id;
      move = P.Created { goal_id = None };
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
      producer = Some producer;
      actor = Some "verifier-run";
    }

(* A turn takes every wake before the next envelope comes: a wake of an
   earlier envelope was taken, and none of [envelope] was sent yet. *)
let taken_before ~rosters (envelope : S.trigger_envelope) :
    Patchbay_wake_guard.wake_fates =
 fun ~keeper_name:_ ~wake_id ->
  let of_this_envelope =
    String.equal wake_id envelope.event_id
    || List.exists
         (fun (roster : Patchbay_engine.group_roster) ->
           String.equal wake_id
             (Patchbay_engine.inbox_item_id ~group_id:roster.group_id
                ~event_id:envelope.event_id))
         rosters
  in
  if of_this_envelope then Patchbay_wake_guard.Wake_never_sent
  else Patchbay_wake_guard.Wake_taken

(* Where the patch sends [producer]'s envelope, once for each cable that
   reached it: a Keeper it wakes, or a group it leaves the envelope with until
   a member is idle. *)
let step ?(rosters = rosters) state producer =
  let envelope =
    match P.envelope producer with
    | Ok envelope -> envelope
    | Error detail -> Alcotest.failf "the producer refused the event: %s" detail
  in
  let state, effects =
    Patchbay_engine.step_trigger ~wakes:(taken_before ~rosters envelope)
      ~patches:[ make_and_review () ]
      ~eval_gate:(fun (_ : S.gate_condition) -> true)
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      state envelope
  in
  ( state,
    List.concat_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; sources = first, rest; _ }
          ->
            List.map
              (fun (source : Patchbay_engine.cable_source) ->
                (keeper_name, source.cable_id))
              (first :: rest)
        | Patchbay_engine.Enqueued_group_inbox item ->
            let first, rest = item.Patchbay_engine.sources in
            List.map
              (fun (source : Patchbay_engine.cable_source) ->
                ( FC.module_addr_to_string
                    (FC.Mod_group item.Patchbay_engine.group_id),
                  source.cable_id ))
              (first :: rest)
        | Patchbay_engine.Announce_stall _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            Alcotest.fail "make-and-review only reaches Keepers and groups")
      effects )

let woken = Alcotest.(list (pair string string))
let coordinator = [ ("coordinator", "approved-to-coordinator") ]

let test_approval_wakes_the_coordinator () =
  let _, woke =
    step Patchbay_engine.empty_state
      (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  Alcotest.check woken "woken" coordinator woke

(* The verifier's own delivery returns a rejection to the worker that
   submitted (lib/completion_authority_wakeup.mli). A cable here would wake
   that worker twice. *)
let test_rejection_wakes_no_one_through_the_patch () =
  let _, woke =
    step Patchbay_engine.empty_state
      (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_rejected)
  in
  Alcotest.check woken "woken" [] woke

let test_approval_outside_the_group_wakes_no_one () =
  let _, woke =
    step Patchbay_engine.empty_state
      (verdict ~producer:"outsider" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  Alcotest.check woken "woken" [] woke

let test_a_task_the_coordinator_creates_wakes_an_idle_worker () =
  let _, woke =
    step Patchbay_engine.empty_state (created ~created_by:"coordinator" "task-2")
  in
  Alcotest.check woken "woken" [ ("w1", "created-to-workers") ] woke

(* A worker's own Task, or one made outside the patch, is not the
   coordinator's hand-out. *)
let test_a_task_another_keeper_creates_wakes_no_one () =
  List.iter
    (fun created_by ->
      let _, woke =
        step Patchbay_engine.empty_state (created ~created_by "task-2")
      in
      Alcotest.check woken created_by [] woke)
    [ "w1"; "outsider" ]

let test_a_task_with_no_creator_wakes_no_one () =
  let _, woke = step Patchbay_engine.empty_state (created "task-2") in
  Alcotest.check woken "woken" [] woke

let test_with_every_worker_busy_the_task_waits_for_the_group () =
  let busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = slug "workers";
        members =
          [ ("w1", Patchbay_engine.Member_busy); ("w2", Patchbay_engine.Member_busy) ];
        reading = Patchbay_engine.Every_member_read;
      };
    ]
  in
  let _, reached =
    step ~rosters:busy Patchbay_engine.empty_state
      (created ~created_by:"coordinator" "task-2")
  in
  Alcotest.check woken "reached" [ ("group:workers", "created-to-workers") ] reached

(* Every submission gets a new verification id, so the approval of a redone
   task is new to Sample & Hold. This is why the template has no stalled cable
   yet. *)
let test_a_redone_approval_wakes_the_coordinator_again () =
  let state, first =
    step Patchbay_engine.empty_state
      (verdict ~producer:"w1" ~verification_id:"vrf-1" S.Verdict_approved)
  in
  let _, second =
    step state
      (verdict ~producer:"w1" ~verification_id:"vrf-2" S.Verdict_approved)
  in
  Alcotest.check woken "first approval" coordinator first;
  Alcotest.check woken "second approval" coordinator second

(* Query.patchbay offers what this build ships, each template projected as a
   patch under its own id. *)
let test_query_offers_the_shipped_templates () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir (fun base_path ->
      let config = Workspace_utils.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:None : string);
      let response =
        Masc.Graphql_api.handle_query ~config
          ~caller:(Masc_test_deps.operator_caller ())
          ~query:
            "{ patchbay { templates { templateId patch { id cables { id } } } \
             refusedTemplates { idOrFile } } }"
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
           shipped.templates)
        offered;
      Alcotest.(check int)
        "refusedTemplates" 0
        (List.length (patchbay |> field "refusedTemplates" |> items)))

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
          Alcotest.test_case "every template ships turned off" `Quick
            test_every_template_ships_turned_off;
          Alcotest.test_case "templates are read in place" `Quick
            test_templates_are_read_in_place;
        ] );
      ( "scan",
        [
          Alcotest.test_case "reports what it cannot offer" `Quick
            test_scan_reports_what_it_cannot_offer;
          Alcotest.test_case "sorts templates by id" `Quick
            test_scan_sorts_templates_by_id;
        ] );
      ( "make-and-review",
        [
          Alcotest.test_case "a Task the coordinator creates wakes an idle worker"
            `Quick test_a_task_the_coordinator_creates_wakes_an_idle_worker;
          Alcotest.test_case "a Task another Keeper creates wakes no one" `Quick
            test_a_task_another_keeper_creates_wakes_no_one;
          Alcotest.test_case "a Task with no creator wakes no one" `Quick
            test_a_task_with_no_creator_wakes_no_one;
          Alcotest.test_case "with every worker busy the Task waits for the group"
            `Quick test_with_every_worker_busy_the_task_waits_for_the_group;
          Alcotest.test_case "an approval wakes the coordinator" `Quick
            test_approval_wakes_the_coordinator;
          Alcotest.test_case "a rejection wakes no one through the patch"
            `Quick test_rejection_wakes_no_one_through_the_patch;
          Alcotest.test_case "an approval outside the group wakes no one"
            `Quick test_approval_outside_the_group_wakes_no_one;
          Alcotest.test_case "a redone approval wakes the coordinator again"
            `Quick test_a_redone_approval_wakes_the_coordinator_again;
        ] );
      ( "query",
        [
          Alcotest.test_case "Query.patchbay offers the shipped templates"
            `Quick test_query_offers_the_shipped_templates;
        ] );
    ]
