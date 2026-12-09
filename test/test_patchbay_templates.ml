(** The patch templates this masc build ships
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.9).

    Every template reads and saves as a patch does, every cable starts from a
    jack that rings, and masc reads templates from the binary instead of
    seeding them into a workspace. [make-and-review] is walked through the
    routing engine with the envelopes its producers ring. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer

let shipped = Patchbay_templates.shipped ()

let refusal_to_string (r : Patchbay_toml.refused_patch) =
  Printf.sprintf "%s (%s): %s" r.id_or_file
    (Patchbay_toml.refused_reason_to_string r.reason)
    r.detail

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
    (fun r -> Alcotest.failf "template refused: %s" (refusal_to_string r))
    shipped.refused;
  Alcotest.(check bool)
    "this build ships a template" true (shipped.templates <> [])

(* Saving runs the checks a patch gets before it lands: id, authority, graph,
   canonical round trip, and cycles with the other enabled patches. The saved
   file reads back as the template. *)
let test_every_template_saves_as_a_patch () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      with_temp_dir (fun config_root ->
          (match
             Patchbay_toml.save_atomic ~config_root
               ~caller:Patchbay_toml.Operator ~existing:None template
           with
          | Ok () -> ()
          | Error detail ->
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

(* The jacks the engine rings itself rather than a producer: a stall notice
   and a utility's output. Any other port needs a producer, which is the
   stricter answer for a port added later. *)
let engine_rings (port : FC.out_port) =
  match port with
  | FC.Out_stalled | FC.Out_utility_fire | FC.Out_switch_branch _ -> true
  | _ -> false

let test_every_cable_starts_from_a_ringing_jack () =
  List.iter
    (fun (template : Patchbay_toml.patch_doc) ->
      List.iter
        (fun (cable : S.cable) ->
          let jack = cable.from_jack in
          Alcotest.(check bool)
            (Printf.sprintf "%s cable %s starts from %s, which rings"
               template.id cable.id
               (FC.out_jack_to_string jack))
            true
            (P.produces jack || engine_rings jack.port))
        template.cables)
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
  let contents =
    [
      ("patch-templates/ok.toml", "[patch]\nname = \"ok\"\n");
      ("patch-templates/Bad_Name.toml", "[patch]\nname = \"bad\"\n");
      ("patch-templates/nested/deep.toml", "[patch]\nname = \"deep\"\n");
      ("patch-templates/broken.toml", "[patch\n");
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
  Alcotest.(check (list (pair string string)))
    "refused"
    [
      ("patch-templates/Bad_Name.toml", "invalid_filename");
      ("broken", "invalid_toml");
      ("gone", "io_error");
      ("patch-templates/nested/deep.toml", "invalid_filename");
    ]
    (List.map
       (fun (r : Patchbay_toml.refused_patch) ->
         (r.id_or_file, Patchbay_toml.refused_reason_to_string r.reason))
       scan.refused)

(* make-and-review, run under the role names it ships with. *)

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let make_and_review () =
  match
    List.find_opt
      (fun (d : Patchbay_toml.patch_doc) -> String.equal d.id "make-and-review")
      shipped.templates
  with
  | Some doc -> doc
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

(* The Keepers the patch wakes for [producer]'s envelope, each with its cable. *)
let step state producer =
  let state, effects =
    Patchbay_engine.step_trigger ~patches:[ make_and_review () ]
      ~eval_gate:(fun (_ : S.gate_condition) -> true)
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      state (P.envelope producer)
  in
  ( state,
    List.map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; cable_id; _ } ->
            (keeper_name, cable_id)
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            Alcotest.fail "make-and-review only wakes Keepers")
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

let () =
  Alcotest.run "Patchbay_templates"
    [
      ( "shipped",
        [
          Alcotest.test_case "every template reads" `Quick
            test_every_template_reads;
          Alcotest.test_case "every template saves as a patch" `Quick
            test_every_template_saves_as_a_patch;
          Alcotest.test_case "every cable starts from a jack that rings" `Quick
            test_every_cable_starts_from_a_ringing_jack;
          Alcotest.test_case "templates are read in place" `Quick
            test_templates_are_read_in_place;
        ] );
      ( "scan",
        [
          Alcotest.test_case "reports what it cannot offer" `Quick
            test_scan_reports_what_it_cannot_offer;
        ] );
      ( "make-and-review",
        [
          Alcotest.test_case "an approval wakes the coordinator" `Quick
            test_approval_wakes_the_coordinator;
          Alcotest.test_case "a rejection wakes no one through the patch"
            `Quick test_rejection_wakes_no_one_through_the_patch;
          Alcotest.test_case "an approval outside the group wakes no one"
            `Quick test_approval_outside_the_group_wakes_no_one;
          Alcotest.test_case "a redone approval wakes the coordinator again"
            `Quick test_a_redone_approval_wakes_the_coordinator_again;
        ] );
    ]
