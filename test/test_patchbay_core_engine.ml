open Test_patchbay_core_fixture

(* --- Layer 2: Patchbay_engine end-to-end tests --- *)

let task_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Task_ref; id; revision_digest = rev }

let verification_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Verification_ref; id; revision_digest = rev }

let woke_keepers effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; _ } -> Some keeper_name
      | _ -> None)
    effects

(* A group hands an event to one member without remembering anything: the
   idle members come before the busy ones and the stopped ones, the event's
   id picks within the first of these that has a member, and a group with no
   member says so. *)
let test_engine_group_hands_an_event_to_one_member () =
  let builders = must_id "builders" in
  let patch ~operator_authority =
    must_parse_patch ~id:"hand-out"
      (Printf.sprintf
         {|
[patch]
name = "Hand out"
operator_authority = %b

[[cables]]
id = "submit-to-one"
from = "domain:tasks.out.task_submitted"
to = "group:builders.in.dispatch_one"
wake = "now"
exclude_actor = true

[[cables]]
id = "reject-to-owner"
from = "domain:tasks.out.task_done"
to = "group:builders.in.route_owner"
wake = "now"
exclude_actor = false
|}
         operator_authority)
  in
  let submitted event_id : Patchbay_signal.trigger_envelope =
    {
      event_id;
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "r1" ];
      actor = Some "outsider";
    }
  in
  let step ?(operator_authority = false) ?receiver
      ?(owner = fun ~subject_key:(_ : string) -> None) members envelope =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
      ~patches:[ patch ~operator_authority ]
      ~rosters:[ { Patchbay_engine.group_id = builders; members } ]
      ~owner_of_subject:owner ?receiver envelope
  in
  let idle name = (name, Patchbay_engine.Member_idle) in
  let busy name = (name, Patchbay_engine.Member_busy) in
  let stopped name = (name, Patchbay_engine.Member_stopped) in
  let events = List.init 40 (Printf.sprintf "submit-%d") in
  let chosen members =
    List.concat_map (fun id -> woke_keepers (step members (submitted id))) events
  in
  let check_set label expected members =
    Alcotest.(check (list string))
      label expected
      (List.sort_uniq String.compare (chosen members))
  in
  (* An idle member is taken before a busy one, a busy one before a stopped
     one, whatever the event. *)
  check_set "the idle member alone is chosen" [ "b2" ]
    [ busy "b1"; idle "b2"; stopped "b3" ];
  check_set "with none idle the busy member is chosen" [ "b1" ]
    [ busy "b1"; stopped "b3" ];
  check_set "with none running a stopped member is chosen" [ "b3" ]
    [ stopped "b3" ];
  (* Among several idle members the event's id picks, so forty events reach
     more than one of them and the same event reaches the same one. *)
  let three = [ idle "b1"; idle "b2"; idle "b3" ] in
  Alcotest.(check bool)
    "forty events spread over the idle members" true
    (List.length (List.sort_uniq String.compare (chosen three)) > 1);
  Alcotest.(check (list string))
    "the same event names the same member, in any roster order"
    (woke_keepers (step three (submitted "submit-7")))
    (woke_keepers (step (List.rev three) (submitted "submit-7")));
  (* A group with no member delivers nothing and says so. *)
  (match step [] (submitted "submit-0") with
   | [ Patchbay_engine.Withheld_no_member { cable_id; _ } ] ->
       Alcotest.(check string) "the cable that had no member" "submit-to-one"
         cable_id
   | effects ->
       Alcotest.failf "an empty group: expected one Withheld_no_member, got %d"
         (List.length effects));
  (* The member that made the event is left out; alone in its group, the
     cable delivers nothing. *)
  Alcotest.(check int)
    "the only member made the event" 0
    (List.length
       (step [ idle "b1" ] { (submitted "submit-0") with actor = Some "b1" }));
  (* A member that takes rows only from operator patches is passed over when
     another member can take the event, and named when none can. *)
  (* [b1] is a person's Keeper; it takes rows only from a patch with
     authority over it. *)
  let only_operator name =
    if String.equal name "b1" then Patchbay_loop_laws.Recipients.Person "person"
    else Patchbay_loop_laws.Recipients.Open
  in
  Alcotest.(check (list string))
    "the unrestricted member takes it" [ "b2" ]
    (woke_keepers
       (step ~receiver:only_operator [ idle "b1"; busy "b2" ]
          (submitted "submit-0")));
  (match
     step ~receiver:only_operator [ idle "b1" ] (submitted "submit-0")
   with
   | [ Patchbay_engine.Withheld_from_keeper { keeper_name; _ } ] ->
       Alcotest.(check string) "the member it would have gone to" "b1"
         keeper_name
   | effects ->
       Alcotest.failf
         "only restricted members: expected one Withheld_from_keeper, got %d"
         (List.length effects));
  (match
     step ~receiver:only_operator [ idle "b1"; idle "b2" ]
       { (submitted "submit-0") with actor = Some "b2" }
   with
   | [ Patchbay_engine.Withheld_from_keeper { keeper_name; _ } ] ->
       Alcotest.(check string)
         "the restricted member is named when the other made the event" "b1"
         keeper_name
   | effects ->
       Alcotest.failf
         "the other member made the event: expected one Withheld_from_keeper, \
          got %d"
         (List.length effects));
  (* [route_owner]: the Task's owner in the group takes its event even when
     busy. An owner that takes no row from this patch is named, and no other
     member is told in its place. *)
  let done_ : Patchbay_signal.trigger_envelope =
    {
      event_id = "done-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_transitioned Patchbay_signal.Task_done;
      refs = [ task_ref "task-1" "r2" ];
      actor = None;
    }
  in
  let owned_by name ~subject_key:(_ : string) = Some name in
  Alcotest.(check (list string))
    "the busy owner takes its own event" [ "b2" ]
    (woke_keepers (step ~owner:(owned_by "b2") [ idle "b1"; busy "b2" ] done_));
  (match
     step ~receiver:only_operator ~owner:(owned_by "b1")
       [ idle "b1"; idle "b2" ] done_
   with
   | [ Patchbay_engine.Withheld_from_keeper { keeper_name; cable_id; _ } ] ->
       Alcotest.(check (pair string string))
         "the restricted owner is named and b2 is not told"
         ("b1", "reject-to-owner") (keeper_name, cable_id)
   | effects ->
       Alcotest.failf
         "a restricted owner: expected one Withheld_from_keeper, got %d"
         (List.length effects));
  Alcotest.(check (list string))
    "a patch with operator authority reaches the restricted owner" [ "b1" ]
    (woke_keepers
       (step ~operator_authority:true ~receiver:only_operator
          ~owner:(owned_by "b1") [ idle "b1"; idle "b2" ] done_))

let test_engine_route_owner_and_broadcast () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"poly-jacks"
      {|
[patch]
name = "Polyphonic jacks"

[[cables]]
id = "reject-to-owner"
from = "group:reviewers.out.verdict_rejected"
to = "group:builders.in.route_owner"
wake = "now"
when = "verdict:rejected"
exclude_actor = true

[[cables]]
id = "bcast"
from = "domain:tasks.out.task_created"
to = "group:builders.in.broadcast"
wake = "at_tick"
exclude_actor = true
|}
  in
  let patches = [ patch ] in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [
            ("b1", Patchbay_engine.Member_idle);
            ("b2", Patchbay_engine.Member_busy);
          ];
      };
    ]
  in
  (* Sticky route_owner picks b2 even though b2 is busy *)
  let rej_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "r1";
      source = Patchbay_first_class.Mod_group reviewers;
      subject_key = "task-9";
      fact =
        Patchbay_signal.Verification_verdict
          {
            verdict = Patchbay_signal.Verdict_rejected;
            producer = None;
            flaw_progress = None;
          };
      refs = [ verification_ref "v1" "vr1" ];
      actor = Some "rev-a";
    }
  in
  let fx_owner =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "b2")
      rej_env
  in
  Alcotest.(check (list string)) "sticky owner b2" [ "b2" ] (woke_keepers fx_owner);
  (* Missing owner falls back to dispatch_one (picks idle b1) *)
  let rej_env2 = { rej_env with event_id = "r2"; subject_key = "task-10" } in
  let fx_fb =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "outsider")
      rej_env2
  in
  Alcotest.(check (list string)) "fallback idle b1" [ "b1" ] (woke_keepers fx_fb);
  (* Broadcast excludes actor b1 *)
  let bcast_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "bc1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "g-1";
      fact = Patchbay_signal.Task_created;
      refs = [ task_ref "a1" "ar1" ];
      actor = Some "b1";
    }
  in
  let fx_bc =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      bcast_env
  in
  Alcotest.(check (list string)) "broadcast excludes b1" [ "b2" ] (woke_keepers fx_bc)

let test_engine_tool_addon_actuation () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"tool-addon-e2e"
      {|
[patch]
name = "Tools and bidirectional addon routing"
operator_authority = true

[[cables]]
id = "tool-refresh"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-failed-queue"
from = "tool:masc_transition.out.failed"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-ok-queue"
from = "tool:masc_transition.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "carry"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "builder-act-pub"
from = "group:builders.out.task_submitted"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
exclude_actor = false

[[cables]]
id = "pub-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false
|}
  in
  let patches = [ patch ] in
  let owner_of_subject ~subject_key:_ = None in
  let rosters_idle : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let rosters_busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_busy) ];
      };
    ]
  in
  (* 1. tool:masc_transition.out.succeeded -> Trigger_addon_refresh *)
  let tool_ok_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tool "masc_transition";
      subject_key = "task-42";
      fact = Patchbay_signal.Tool_succeeded { tool_name = "masc_transition" };
      refs = [ task_ref "task-42" "rev-1" ];
      actor = Some "bob";
    }
  in
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_busy
      ~owner_of_subject tool_ok_env
  in
  let has_refresh fx =
    List.exists
      (function
        | Patchbay_engine.Trigger_addon_refresh
            { run_id = "run1"; installation_id = "wkbl"; cable_id = "tool-refresh"; _ }
          ->
            true
        | _ -> false)
      fx
  in
  Alcotest.(check bool) "emits Trigger_addon_refresh" true (has_refresh fx1);
  (* 2. group:builders.out.artifact_published -> Trigger_addon_act *)
  let art_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ae-1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "card-7";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "card-7" "sha-1" ];
      actor = Some "bob";
    }
  in
  let fx2 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject art_env
  in
  let extract_acts fx =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_addon_act
            {
              patch_id;
              authority;
              run_id;
              installation_id;
              action_id;
              subject_key;
              revision_digest;
              request_id;
              cable_id;
              ends = _;
              envelope = _;
            } ->
            Some
              ( patch_id,
                authority,
                run_id,
                installation_id,
                action_id,
                subject_key,
                revision_digest,
                request_id,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Withheld_from_keeper _
        | Patchbay_engine.Withheld_goal_links_unread _
        | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
        | Patchbay_engine.Withheld_loop _
        | Patchbay_engine.Withheld_quorum_short _
        | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
        | Patchbay_engine.Trigger_fusion_deliberate _ | Patchbay_engine.Trigger_patch_walk _
        | Patchbay_engine.Trigger_addon_refresh _ ->
            None)
      fx
  in
  let act2_req_id =
    match extract_acts fx2 with
    | [
        ( patch_id,
          authority,
          run_id,
          installation_id,
          action_id,
          subject_key,
          revision_digest,
          request_id,
          cable_id );
      ] ->
        Alcotest.(check string) "act patch_id" "tool-addon-e2e" patch_id;
        Alcotest.(check bool) "act authority is Operator_declared" true
          (match authority with Patchbay_engine.Operator_declared -> true);
        Alcotest.(check string) "act run_id" "run1" run_id;
        Alcotest.(check string) "act installation_id" "pub" installation_id;
        Alcotest.(check string) "act action_id" "publish_card" action_id;
        Alcotest.(check string) "act cable_id" "builder-act-pub" cable_id;
        Alcotest.(check string) "act subject_key" "card-7" subject_key;
        Alcotest.(check string) "act revision_digest"
          "task:6:card-7@5:sha-1" revision_digest;
        Alcotest.(check bool) "act request_id has patchbay: prefix" true
          (String.starts_with ~prefix:"patchbay:" request_id);
        Alcotest.(check int) "act request_id sha256 hex length" (9 + 64)
          (String.length request_id);
        request_id
    | other ->
        Alcotest.failf "expected exactly 1 Trigger_addon_act, got %d"
          (List.length other)
  in
  let fx2_same_event =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject art_env
  in
  (match extract_acts fx2_same_event with
  | [ (_, _, _, _, _, _, _, same_event_req_id, _) ] ->
      Alcotest.(check string)
        "the same event names the same request" act2_req_id same_event_req_id
  | other ->
      Alcotest.failf "expected 1 Trigger_addon_act for the same event, got %d"
        (List.length other));
  (* The same card at the same revision, published again: another event. *)
  let fx2_again =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject
      { art_env with event_id = "ae-2" }
  in
  (match extract_acts fx2_again with
  | [ (_, _, _, _, _, _, _, again_req_id, _) ] ->
      Alcotest.(check bool)
        "the same state reached again names another request" false
        (String.equal act2_req_id again_req_id)
  | other ->
      Alcotest.failf "expected 1 Trigger_addon_act for the later event, got %d"
        (List.length other));
  (* 3. addon:run1/pub.out.action_completed:publish_card -> group:reviewers.in.dispatch_one *)
  let act_other_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ac-0";
      source =
        Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" };
      subject_key = "card-7";
      fact = Patchbay_signal.Addon_action_completed { action_id = "other" };
      refs = [ task_ref "card-7" "sha-1" ];
      actor = None;
    }
  in
  let fx_other =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject act_other_env
  in
  Alcotest.(check int) "other action_id ignored" 0 (List.length fx_other);
  let act_done_env =
    {
      act_other_env with
      event_id = "ac-1";
      fact =
        Patchbay_signal.Addon_action_completed { action_id = "publish_card" };
    }
  in
  let fx4 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:rosters_idle
      ~owner_of_subject act_done_env
  in
  Alcotest.(check (list string))
    "action_completed wakes rev-1" [ "rev-1" ] (woke_keepers fx4);
  (* 5. Programmatic cable targeting Mod_tool is output-only no-op in engine *)
  let tool_target_patch : Patchbay_toml.patch_doc =
    {
      id = "prog-tool-target";
      name = "Programmatic tool target";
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
          make_cable ~id:"noop-tool"
            ~from_owner:(Patchbay_first_class.Mod_tool "masc_transition")
            ~from_port:Patchbay_first_class.Out_tool_succeeded
            ~to_target:(Patchbay_first_class.Mod_tool "other_tool")
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
    }
  in
  let fx_noop =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ tool_target_patch ]
      ~rosters:[] ~owner_of_subject tool_ok_env
  in
  Alcotest.(check int) "Mod_tool target is no-op" 0 (List.length fx_noop)

let test_engine_multi_patch_scoping_and_save_round_trip () =
  (* Two enabled patches sharing identical cable ids stay isolated *)
  let make_p id =
    must_parse_patch ~id
      {|
[patch]
name = "Scoped patch"

[[cables]]
id = "c-all"
from = "keeper:alice.out.all"
to = "keeper:bob.in.inbox"
wake = "now"
|}
  in
  let p1 = make_p "patch-one" in
  let p2 = make_p "patch-two" in
  let p_off = { (make_p "patch-off") with enabled = false } in
  let patches = [ p1; p2; p_off ] in
  let owner_of_subject ~subject_key:_ = None in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "e1";
      source = Patchbay_first_class.Mod_keeper "alice";
      subject_key = "s1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "a1" "r1" ];
      actor = Some "alice";
    }
  in
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:[]
      ~owner_of_subject env
  in
  (* Both enabled patches route the event and their Wake_keeper effects merge
     per (keeper_name, event_id); the disabled patch is skipped *)
  Alcotest.(check (list string))
    "two enabled patches merge duplicate wake for (bob, e1)" [ "bob" ]
    (woke_keepers fx1);
  (* save_atomic validates canonical TOML round-trip before touching
     filesystem. Only the round-trip parse checks a cover, so an external
     cover URL reaches it. *)
  with_temp_dir (fun config_root ->
      let bad_cover_doc : Patchbay_toml.patch_doc =
        {
          id = "bad-cover";
          name = "Bad cover";
          description = "";
          enabled = true;
          authority = Patchbay_toml.Shared;
          archetype = None;
          walks = [];
          judges = [];
          outside_text = [];
          cover = Some "https://evil.example/x.png";
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
        }
      in
      match
        save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
          ~existing:None bad_cover_doc
      with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "the round-trip parse names the cover" true
            (let needle = "cover" in
             let nl = String.length needle and ml = String.length msg in
             let rec loop i =
               i + nl <= ml
               && (String.equal (String.sub msg i nl) needle || loop (i + 1))
             in
             loop 0);
          Alcotest.(check bool)
            "patches dir not created on rejected save" false
            (Sys.file_exists (Patchbay_toml.patches_dir ~config_root))
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "an external cover came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "an external cover is a rejection, not a disk failure: %s"
            msg
      | Ok () -> Alcotest.fail "expected an external cover rejected by save_atomic")

(* #58023: a disk the server cannot use is a storage failure, not a fault in
   the patch. A regular file sits where the patches directory belongs: the
   enabled save fails reading that directory for cross-patch cycles, the
   disabled save fails creating it, and each failure names its own step. *)
let test_save_atomic_storage_failure_is_not_a_rejection () =
  with_temp_dir (fun config_root ->
      (match
         Fs_compat.save_file_atomic
           (Patchbay_toml.patches_dir ~config_root)
           "not a directory"
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "seed a file at patches/ failed: %s" msg);
      let doc : Patchbay_toml.patch_doc =
        {
          id = "disk";
          name = "Disk";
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
          cables = [];
        }
      in
      let step_name = function
        | Patchbay_toml.Read_patches_dir -> "Read_patches_dir"
        | Patchbay_toml.Make_patches_dir -> "Make_patches_dir"
        | Patchbay_toml.Write_patch_file -> "Write_patch_file"
      in
      List.iter
        (fun (enabled, expected) ->
          match
            save_atomic ~config_root
              ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator")) ~existing:None
              { doc with enabled }
          with
          | Error (Patchbay_toml.Save_storage_failed { step; detail = _ }) ->
              Alcotest.(check string)
                (Printf.sprintf "enabled=%b names the failed step" enabled)
                (step_name expected) (step_name step)
          | Error (Patchbay_toml.Save_rejected msg) ->
              Alcotest.failf
                "enabled=%b: a disk failure came back as a rejection: %s"
                enabled msg
          | Error (Patchbay_toml.Save_walk_refused refusals) ->
              Alcotest.failf "unexpected walk refusal: %s"
                (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
          | Error (Patchbay_toml.Save_unproduced_cables errs) ->
              Alcotest.failf
                "enabled=%b: a disk failure came back as unproduced cables: %s"
                enabled
                (errs
                |> List.map Patchbay_toml.unproduced_cable_to_string
                |> String.concat "; ")
          | Ok () ->
              Alcotest.failf "enabled=%b: a save over a patches file succeeded"
                enabled)
        [
          (true, Patchbay_toml.Read_patches_dir);
          (false, Patchbay_toml.Make_patches_dir);
        ])

(* #58023: the write step itself fails. A directory sits where
   patches/<id>.toml belongs, so the atomic rename cannot replace it. The
   disabled save skips the cycle scan and reaches the write. *)
let test_save_atomic_write_failure_names_the_write_step () =
  with_temp_dir (fun config_root ->
      let path = Patchbay_toml.patch_file_path ~config_root ~id:"disk" in
      Fs_compat.mkdir_p path;
      let doc : Patchbay_toml.patch_doc =
        {
          id = "disk";
          name = "Disk";
          description = "";
          enabled = false;
          authority = Patchbay_toml.Shared;
          archetype = None;
          walks = [];
          judges = [];
          outside_text = [];
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
        }
      in
      (match
         save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
           ~existing:None doc
       with
      | Error
          (Patchbay_toml.Save_storage_failed
             { step = Patchbay_toml.Write_patch_file; detail = _ }) ->
          ()
      | Error
          (Patchbay_toml.Save_storage_failed
             { step = Patchbay_toml.(Read_patches_dir | Make_patches_dir); detail })
        ->
          Alcotest.failf "the failure should name the write step: %s" detail
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf "a failed write came back as a rejection: %s" msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf "a failed write came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Ok () -> Alcotest.fail "a save over a directory at <id>.toml succeeded");
      Alcotest.(check bool)
        "the directory at <id>.toml is still a directory" true
        (Sys.is_directory path))

let test_cross_patch_union_save_scan_and_engine () =
  let has_sub ~sub text =
    let sl = String.length sub and tl = String.length text in
    let rec loop i =
      if i > tl - sl then false
      else if String.equal (String.sub text i sl) sub then true
      else loop (i + 1)
    in
    sl = 0 || (tl >= sl && loop 0)
  in
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let p1 : Patchbay_toml.patch_doc =
    {
      id = "p1";
      name = "P1 a to b";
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
          make_cable ~id:"ab" ~from_owner:a
            ~from_port:(Patchbay_first_class.Out_addon_output "x") ~to_target:b
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
    }
  in
  let p2 : Patchbay_toml.patch_doc =
    {
      id = "p2";
      name = "P2 b to a";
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
          make_cable ~id:"ba" ~from_owner:b
            ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:a
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
    }
  in
  let p3 : Patchbay_toml.patch_doc =
    {
      id = "p3";
      name = "P3 healthy";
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
          make_cable ~id:"tk"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let keeper = Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice") in
  with_temp_dir (fun config_root ->
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None p1
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p1 failed: %s"
            (save_error_text err));
      (* Enabled p2 closing cycle with p1 is refused naming 'p1' *)
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None p2
       with
      | Ok () -> Alcotest.fail "expected cross-patch cycle save p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "a cross-patch cycle came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "save error names peer 'p1'" true (has_sub ~sub:"'p1'" msg);
          Alcotest.(check bool)
            "p2.toml not written on rejection" false
            (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p2")));
      (* Disabled p2 skips union-graph check and succeeds *)
      let p2_disabled = { p2 with enabled = false } in
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None
           p2_disabled
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save disabled p2 failed: %s"
            (save_error_text err));
      (* Toggling p2 enabled = false -> true is refused naming 'p1' *)
      (match
         save_atomic ~config_root ~caller:keeper
           ~existing:(Some p2_disabled) p2
       with
      | Ok () -> Alcotest.fail "expected re-enable p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables errs) ->
          Alcotest.failf
            "re-enable cross-patch cycle came back as unproduced cables: %s"
            (errs
            |> List.map Patchbay_toml.unproduced_cable_to_string
            |> String.concat "; ")
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "re-enable error names peer 'p1'" true (has_sub ~sub:"'p1'" msg));
      (* Offline cyclic p1.toml + p2.toml quarantined by scan_dir; p3 stays active *)
      (match
         save_atomic ~config_root ~caller:keeper ~existing:None p3
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p3 failed: %s"
            (save_error_text err));
      (match
         Fs_compat.save_file_atomic
           (Patchbay_toml.patch_file_path ~config_root ~id:"p2")
           (Patchbay_toml.to_toml_string p2)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "offline write p2 failed: %s" msg);
      let scan = Patchbay_toml.scan_dir ~config_root in
      Alcotest.(check (list string))
        "scan_dir keeps only unrelated p3 active" [ "p3" ]
        (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.active_patches);
      let find_refused id =
        List.find_opt
          (fun (r : Patchbay_toml.refused_patch) -> String.equal r.id_or_file id)
          scan.refused_patches
      in
      (match find_refused "p1" with
      | Some { reason = Patchbay_toml.Refused_invalid_graph; detail; _ } ->
          Alcotest.(check bool)
            "quarantined p1 names 'p2'" true (has_sub ~sub:"'p2'" detail)
      | _ -> Alcotest.fail "expected p1 quarantined with Refused_invalid_graph");
      (match find_refused "p2" with
      | Some { reason = Patchbay_toml.Refused_invalid_graph; detail; _ } ->
          Alcotest.(check bool)
            "quarantined p2 names 'p1'" true (has_sub ~sub:"'p1'" detail)
      | _ -> Alcotest.fail "expected p2 quarantined with Refused_invalid_graph"));
  (* step_trigger defense-in-depth skips cyclic p1/p2 while routing healthy p3 *)
  let owner_of_subject ~subject_key:_ = None in
  let fx_cyc =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ p1; p2; p3 ] ~rosters:[]
      ~owner_of_subject
      {
        event_id = "ev-cyc";
        source = a;
        subject_key = "s1";
        fact = Patchbay_signal.Addon_output_committed { output_id = "x" };
        refs = [];
        actor = None;
      }
  in
  Alcotest.(check int)
    "step_trigger excludes cyclic p1/p2" 0 (List.length fx_cyc);
  let fx_ok =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ p1; p2; p3 ] ~rosters:[]
      ~owner_of_subject
      {
        event_id = "ev-ok";
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "t1";
        fact = Patchbay_signal.Task_submitted;
        refs = [ task_ref "t1" "r1" ];
        actor = None;
      }
  in
  Alcotest.(check (list string))
    "step_trigger still routes healthy p3" [ "alice" ] (woke_keepers fx_ok);
  (* Unflagged in-memory in.act patch fails closed in step_trigger *)
  let unflagged_act : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "unflagged";
      authority = Patchbay_toml.Shared;
      cables =
        [
          make_cable ~id:"bad-act"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:b
            ~to_port:(Patchbay_first_class.In_addon_act "do_it") ();
        ];
    }
  in
  let fx_unflagged =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ unflagged_act ]
      ~rosters:[] ~owner_of_subject
      {
        event_id = "ev-unflagged";
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "t2";
        fact = Patchbay_signal.Task_submitted;
        refs = [ task_ref "t2" "r1" ];
        actor = None;
      }
  in
  Alcotest.(check int)
    "unflagged in-memory in.act emits no effect" 0 (List.length fx_unflagged);
  (* Duplicate patch.id among enabled in-memory patches fails closed *)
  let dup_a : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "dup-patch";
      cables =
        [
          make_cable ~id:"dup-a-wake"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "bob")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let dup_b : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "dup-patch";
      cables =
        [
          make_cable ~id:"dup-b-wake"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "carol")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let dup_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-dup";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "t3";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t3" "r1" ];
      actor = None;
    }
  in
  let fx_dup =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ dup_a; dup_b; p3 ]
      ~rosters:[] ~owner_of_subject dup_env
  in
  Alcotest.(check (list string))
    "duplicate patch.id excluded while distinct p3 still routes" [ "alice" ]
    (woke_keepers fx_dup)

(* --- First-class modules through TOML and the engine --- *)

let goal_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Goal_ref; id; revision_digest = rev }

let first_class_patch_toml ~operator_authority ~recipient =
  Printf.sprintf
    {|
[patch]
name = "Done task to fusion, goal to group"
operator_authority = %b

[[utilities]]
id = "question"
kind = "fusion_input"
preset = "joj"

[[utilities]]
id = "speaker"
kind = "fusion_panel"
preset = "joj"
seat = "expert"
instructions = "Answer the question."

[[utilities]]
id = "judge"
kind = "fusion_final"
preset = "joj"
instructions = "Assess the answer."

[[utilities]]
id = "answer"
kind = "fusion_output"
preset = "joj"

[[cables]]
id = "ask"
from = "utility:question.out.fire"
to = "utility:speaker.in.trigger"

[[cables]]
id = "assess"
from = "utility:speaker.out.fire"
to = "utility:judge.in.trigger"

[[cables]]
id = "reply"
from = "utility:judge.out.fire"
to = "utility:answer.in.trigger"

[[cables]]
id = "done-deliberate"
from = "domain:tasks.out.task_done"
to = "fusion:joj.in.deliberate"
wake = "now"
exclude_actor = false

[[cables]]
id = "goal-group"
from = "goal:g-1.out.verifying"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false

[[cables]]
id = "settled"
from = "fusion:joj.out.settled"
to = %S

[[cables]]
id = "degraded"
from = "fusion:joj.out.degraded"
to = %S
|}
    operator_authority recipient recipient

let test_first_class_modules_parse_and_route () =
  let reviewers = must_id "reviewers" in
  let recipient = "group:reviewers.in.dispatch_one" in
  let patch =
    must_parse_patch ~id:"task-fusion"
      (first_class_patch_toml ~recipient ~operator_authority:true)
  in
  Alcotest.(check bool)
    "in.deliberate needs operator authority" true
    (Patchbay_toml.needs_operator_authority patch);
  let patch = must_parse_patch ~id:patch.id (Patchbay_toml.to_toml_string patch) in
  (match
     Patchbay_toml.parse_toml ~id:"task-fusion"
       (first_class_patch_toml ~recipient ~operator_authority:false)
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "expected Invalid_schema without operator authority, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "in.deliberate without operator authority must fail");
  (match
     authorize_write ~caller:(Patchbay_toml.Person (Patchbay_toml.Owner.of_string "alice"))
       ~existing:None ~candidate:patch
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | Error
      ( Patchbay_toml.Protected_patch_immutable_by_keeper _
      | Patchbay_toml.Owned_by_another _
      | Patchbay_toml.Owner_set_by_server _
      | Patchbay_toml.Connector_path_unvouched _
      | Patchbay_toml.Keeper_owner_unread _ )
  | Ok _ ->
      Alcotest.fail "a Keeper must not wire in.deliberate");
  let patches = [ patch ] in
  let owner_of_subject ~subject_key:_ = None in
  let busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let deliberations fx =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_fusion_deliberate
            {
              patch_id;
              authority = Patchbay_engine.Operator_declared;
              wiring;
              subject_key;
              envelope = _;
              cable_id;
              ends = _;
            } ->
            Some
              ( patch_id,
                Patchbay_first_class.slug_to_string (Patchbay_fusion_wiring.preset wiring),
                subject_key,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Withheld_from_keeper _
        | Patchbay_engine.Withheld_goal_links_unread _
        | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
        | Patchbay_engine.Withheld_loop _
        | Patchbay_engine.Withheld_quorum_short _
        | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_patch_walk _ ->
            None)
      fx
  in
  let task_env transition : Patchbay_signal.trigger_envelope =
    {
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-9";
      fact = Patchbay_signal.Task_transitioned transition;
      refs = [ task_ref "task-9" "rev-1" ];
      actor = Some "bob";
    }
  in
  (* A started Task does not fire out.task_done. *)
  let fx0 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (task_env Patchbay_signal.Task_started)
  in
  Alcotest.(check int) "task_started fires nothing" 0 (List.length fx0);
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (task_env Patchbay_signal.Task_done)
  in
  (match deliberations fx1 with
  | [ (patch_id, preset, subject_key, cable_id) ] ->
      Alcotest.(check string) "deliberate patch_id" "task-fusion" patch_id;
      Alcotest.(check string) "deliberate preset" "joj" preset;
      Alcotest.(check string) "deliberate subject" "task-9" subject_key;
      Alcotest.(check string) "deliberate cable" "done-deliberate" cable_id
  | other ->
      Alcotest.failf "expected one Trigger_fusion_deliberate, got %d"
        (List.length other));
  (* goal:g-1.out.verifying hears that Goal entering Verifying, not Paused. *)
  let goal_env phase : Patchbay_signal.trigger_envelope =
    {
      event_id = "ge-1";
      source = Patchbay_first_class.Mod_goal (Patchbay_first_class.Specific_goal "g-1");
      subject_key = "g-1";
      fact = Patchbay_signal.Goal_phase_changed phase;
      refs = [ goal_ref "g-1" "phase-2" ];
      actor = None;
    }
  in
  let fx2 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (goal_env Patchbay_signal.Goal_paused)
  in
  Alcotest.(check int) "paused does not fire out.verifying" 0 (List.length fx2);
  let fx3 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches ~rosters:busy
      ~owner_of_subject
      (goal_env Patchbay_signal.Goal_verifying)
  in
  Alcotest.(check int)
    "verifying fires out.verifying into the group" 1
    (List.length (woke_keepers fx3))

let test_panel_ends_stay_in_their_patch () =
  let module E = Patchbay_engine in
  let module P = Patchbay_producer in
  let patch id recipient =
    must_parse_patch ~id (first_class_patch_toml ~operator_authority:true ~recipient)
  in
  let first = patch "first" "keeper:alpha.in.inbox" in
  let second = patch "second" "keeper:beta.in.inbox" in
  let patches = [ first; second ] in
  let recipients ?(patches = patches) (route : E.step) envelope =
    route ~patches ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens) envelope
    |> woke_keepers
  in
  let from_first = E.step_panel_end ~patch_id:first.id in
  List.iter
    (fun ending ->
      let envelope =
        P.envelope
          (P.Fusion_finished
             { event_id = "event"; preset = must_id "joj"; subject_key = "task-9";
               ending; run_id = "run"; evidence_digest = "revision" })
      in
      let check = Alcotest.(check (list string)) in
      check "a panel result has no workspace-wide route" [] (recipients E.step_trigger envelope);
      check "only the originating patch" [ "alpha" ] (recipients from_first envelope);
      check "the other panel has its own listener" [ "beta" ]
        (recipients (E.step_panel_end ~patch_id:second.id) envelope);
      check "a removed patch has no listener" []
        (recipients ~patches:[ second ] from_first envelope);
      check "a disabled patch has no listener" []
        (recipients ~patches:[ { first with enabled = false }; second ] from_first envelope);
      check "ambiguous patch ids do not route" []
        (recipients ~patches:[ first; { second with id = first.id } ] from_first envelope))
    P.[ Settled; Degraded ]

(* A cable delivers every event it matches. Two events for the same subject
   and revision differ only in their event id, and each wakes the Keeper. *)
let test_engine_same_revision_wakes_a_keeper_each_time () =
  let patch =
    must_parse_patch ~id:"every-event"
      {|
[patch]
name = "every event is delivered"

[[cables]]
id = "to-inbox"
from = "group:builders.out.task_submitted"
to = "keeper:bob.in.inbox"
wake = "now"
exclude_actor = false
|}
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "submit-1";
      source = Patchbay_first_class.Mod_group (must_id "builders");
      subject_key = "t-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t-1" "d1" ];
      actor = Some "carol";
    }
  in
  let route event =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) event
  in
  let wakes effects =
    List.filter_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; cable_id; envelope; _ } ->
            Some (keeper_name, cable_id, envelope.event_id)
        | Patchbay_engine.Withheld_from_keeper _
        | Patchbay_engine.Withheld_goal_links_unread _
        | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
        | Patchbay_engine.Withheld_loop _
        | Patchbay_engine.Withheld_quorum_short _
        | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ | Patchbay_engine.Trigger_patch_walk _ ->
            None)
      effects
  in
  let fx1 = route env in
  let fx2 = route { env with event_id = "submit-2" } in
  let wake = Alcotest.(list (triple string string string)) in
  Alcotest.check wake "the first event wakes the Keeper"
    [ ("bob", "to-inbox", "submit-1") ]
    (wakes fx1);
  Alcotest.check wake "the same subject and revision wakes the Keeper again"
    [ ("bob", "to-inbox", "submit-2") ]
    (wakes fx2);
  Alcotest.(check int)
    "the second pass yields that wake and nothing else" 1 (List.length fx2)

(* A [steer] cable takes an add-on's named output into one Keeper's inbox,
   and saving refuses it anywhere else. Where it and a [now] cable carry one
   event to one Keeper, the one effect is the [steer] cable's in either order,
   and only a [steer] delivery names the add-on output a running turn is
   shown. *)
let test_engine_steer_takes_a_named_addon_output_to_one_keeper () =
  let module FC = Patchbay_first_class in
  let cable id source target wake =
    Printf.sprintf "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=%S\n" id source
      target wake
  in
  let header = "[patch]\nname=\"Show\"\n" in
  let output = "addon:show/live.out.return" and inbox = "keeper:host.in.inbox" in
  let refused source target =
    match
      Patchbay_toml.parse_toml ~id:"show"
        (header ^ cable "direct" source target "steer")
    with
    | Error (Patchbay_toml.Invalid_graph errors) ->
        Alcotest.(check bool)
          (Printf.sprintf "steer from %s to %s is refused" source target)
          true
          (List.mem (Patchbay_signal.Invalid_steer_route "direct") errors)
    | Error err -> Alcotest.fail (Patchbay_toml.parse_error_to_string err)
    | Ok (_ : Patchbay_toml.patch_doc) ->
        Alcotest.failf "steer from %s to %s was saved" source target
  in
  refused "addon:show/live.out.all" inbox;
  refused "addon:show/live.out.action_completed:send" inbox;
  refused "schedule:alarm.out.tick" inbox;
  refused output "group:hosts.in.dispatch_one";
  let envelope =
    Patchbay_producer.envelope
      (Patchbay_producer.Addon_output_committed
         {
           event_id = "cue-1";
           run_id = "show";
           installation_id = "live";
           output_id = "return";
           output_ref =
             {
               FC.kind = FC.Addon_output_ref;
               id = "show/live:return";
               revision_digest = "break-1";
             };
         })
  in
  let steer = cable "return" output inbox "steer"
  and now = cable "now" output inbox "now" in
  List.iter
    (fun cables ->
      let patch = must_parse_patch ~id:"show" (header ^ cables) in
      match
        Patchbay_engine.step_trigger
          ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
          ~patches:[ patch ] ~rosters:[]
          ~owner_of_subject:(fun ~subject_key:_ -> None)
          envelope
      with
      | [ Patchbay_engine.Wake_keeper { keeper_name; wake; cable_id; also_via; _ } ]
        ->
          Alcotest.(check (triple string string string))
            "the steer cable delivers, whatever the order"
            ("host", "steer", "return")
            (keeper_name, FC.wake_mode_to_string wake, cable_id);
          Alcotest.(check (list string))
            "the now cable is named with it" [ "now" ]
            (List.map
               (fun (other : Patchbay_engine.cable_ref) -> other.ref_cable_id)
               also_via);
          Alcotest.(check (option (pair string string)))
            "the delivery names the add-on output"
            (Some ("live", "return"))
            (Patchbay_engine.steering_output ~wake envelope)
      | effects ->
          Alcotest.failf "expected one Keeper wake, got %d effects"
            (List.length effects))
    [ steer ^ now; now ^ steer ];
  Alcotest.(check (option (pair string string)))
    "a now delivery names no add-on output" None
    (Patchbay_engine.steering_output ~wake:FC.Wake_now envelope)

(* A Keeper that takes rows only from operator patches. A patch without the
   authority delivers nothing to it and names it, for its inbox and for a
   broadcast. A patch with the authority delivers and marks the wake. *)
let test_engine_operator_patch_only_keeper () =
  let patch ~id ~authority =
    must_parse_patch ~id
      (Printf.sprintf
         {|
[patch]
name = "to a person's keeper"
operator_authority = %b

[[cables]]
id = "to-inbox"
from = "group:builders.out.task_submitted"
to = "keeper:pat.in.inbox"
wake = "now"
exclude_actor = false

[[cables]]
id = "to-group"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.broadcast"
wake = "now"
exclude_actor = false
|}
         authority)
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-1";
      source = Patchbay_first_class.Mod_group (must_id "builders");
      subject_key = "t-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t-1" "d1" ];
      actor = Some "carol";
    }
  in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = must_id "reviewers";
        members =
          [
            ("pat", Patchbay_engine.Member_idle);
            ("rob", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let route ?(pat = Patchbay_loop_laws.Recipients.Person "pat-owner") patch =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~receiver:(fun name ->
          if String.equal name "pat" then pat
          else Patchbay_loop_laws.Recipients.Open)
      env
  in
  let withheld effects =
    List.filter_map
      (function
        | Patchbay_engine.Withheld_from_keeper { keeper_name; cable_id; _ } ->
            Some (keeper_name, cable_id)
        | _ -> None)
      effects
  in
  let held effects =
    List.filter_map
      (function
        | Patchbay_engine.Withheld_from_keeper { held; _ } ->
            Some
              (match held with
               | Patchbay_engine.Awaits_reading -> "awaits a reading"
               | Patchbay_engine.Withheld Patchbay_loop_laws.Recipients.Operator_patch_required ->
                   "operator patch required"
               | Patchbay_engine.Withheld Patchbay_loop_laws.Recipients.Owner_mismatch ->
                   "owner mismatch"
               | Patchbay_engine.Withheld Patchbay_loop_laws.Recipients.Patch_owner_inactive ->
                   "owner inactive")
        | _ -> None)
      effects
  in
  let open_fx = route (patch ~id:"open" ~authority:false) in
  Alcotest.(check (list string))
    "a patch without the authority wakes only the others" [ "rob" ]
    (woke_keepers open_fx);
  Alcotest.(check (list (pair string string)))
    "and names the Keeper it left out, once per cable"
    [ ("pat", "to-inbox"); ("pat", "to-group") ]
    (withheld open_fx);
  Alcotest.(check (list string))
    "and says the Keeper needs an operator patch"
    [ "operator patch required"; "operator patch required" ]
    (held open_fx);
  Alcotest.(check (list string))
    "a Keeper whose owner was not read waits for the reading"
    [ "awaits a reading"; "awaits a reading" ]
    (held (route ~pat:Patchbay_loop_laws.Recipients.Unread (patch ~id:"open" ~authority:false)));
  let vouched_fx = route (patch ~id:"vouched" ~authority:true) in
  Alcotest.(check (list (pair string bool)))
    "an operator patch delivers to it and marks the wake"
    [ ("pat", true); ("rob", true) ]
    (List.filter_map
       (function
         | Patchbay_engine.Wake_keeper { keeper_name; operator_authority; _ } ->
             Some (keeper_name, operator_authority)
         | _ -> None)
       vouched_fx);
  Alcotest.(check int) "and leaves nobody out" 0
    (List.length (withheld vouched_fx))

let test_heard_at_address_sets_and_wake_deduplication () =
  let module FC = Patchbay_first_class in
  let builders = must_id "builders" in
  let rfc_board = must_id "rfc" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [
            ("alice", Patchbay_engine.Member_idle);
            ("bob", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let heard_strings env =
    Patchbay_engine.heard_at ~rosters env
    |> List.map FC.module_addr_to_string
  in
  (* 1. goal:<id> -> [goal:<id>; domain:goals] *)
  Alcotest.(check (list string))
    "goal:<id> heard at goal:<id> and domain:goals"
    [ "goal:g-42"; "domain:goals" ]
    (heard_strings
       {
         Patchbay_signal.event_id = "e-goal";
         source = FC.Mod_goal (FC.Specific_goal "g-42");
         subject_key = "g-42";
         fact = Patchbay_signal.Goal_phase_changed Patchbay_signal.Goal_verifying;
         refs = [ goal_ref "g-42" "rev-1" ];
         actor = None;
       });
  (* 2. board:<slug> -> [board:<slug>; domain:board] *)
  Alcotest.(check (list string))
    "board:<slug> heard at board:<slug> and domain:board"
    [ "board:rfc"; "domain:board" ]
    (heard_strings
       {
         Patchbay_signal.event_id = "e-board";
         source = FC.Mod_board (FC.Sub_board rfc_board);
         subject_key = "post-1";
         fact = Patchbay_signal.Turn_closed;
         refs = [];
         actor = Some "alice";
       });
  (* A group check's end is heard at the group that defines the check and at
     the Keeper that ran it, and not at the group that Keeper is in now. *)
  let check_end actor : Patchbay_signal.trigger_envelope =
    {
      event_id = "check-end:run-1";
      source = FC.Mod_group (must_id "pages");
      subject_key = "t-1";
      fact = Check_ended { check = must_id "page"; ending = Passed };
      refs = [];
      actor;
    }
  in
  Alcotest.(check (list string))
    "a check alice ran for the pages group"
    [ "group:pages"; "keeper:alice" ]
    (heard_strings (check_end (Some "alice")));
  Alcotest.(check (list string))
    "a check end that names no Keeper" [ "group:pages" ]
    (heard_strings (check_end None));
  (* 3. domain:tasks Task_submitted (grouped vs ungrouped) vs other transitions *)
  let submit_alice =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-a";
           task_id = "t-1";
           move = Patchbay_producer.Submitted None;
           goals = Patchbay_producer.Goals_linked [];
           revision_digest = "rev-1";
           actor = Some "alice";
         })
  in
  Alcotest.(check (list string))
    "Task_submitted by grouped alice"
    [ "domain:tasks"; "keeper:alice"; "group:builders" ]
    (heard_strings submit_alice);
  let submit_solo =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-s";
           task_id = "t-2";
           move = Patchbay_producer.Submitted None;
           goals = Patchbay_producer.Goals_linked [];
           revision_digest = "rev-1";
           actor = Some "solo";
         })
  in
  Alcotest.(check (list string))
    "Task_submitted by ungrouped solo"
    [ "domain:tasks"; "keeper:solo" ]
    (heard_strings submit_solo);
  let done_alice =
    Patchbay_producer.envelope
      (Patchbay_producer.Task_moved
         {
           event_id = "e-done";
           task_id = "t-1";
           move =
             Patchbay_producer.Transitioned Patchbay_signal.Task_done;
           goals = Patchbay_producer.Goals_linked [];
           revision_digest = "rev-2";
           actor = Some "alice";
         })
  in
  Alcotest.(check (list string))
    "Task_done stays at domain:tasks only" [ "domain:tasks" ]
    (heard_strings done_alice);
  (* 4. domain:verifier verdict with producer P keeps judge actor *)
  let verdict_env =
    Patchbay_producer.envelope
      (Patchbay_producer.Verdict_given
         {
           event_id = "e-ver";
           task_id = "t-1";
           verification_id = "ver-1";
           verdict = Patchbay_signal.Verdict_approved;
           flaw_progress = None;
           goals = Patchbay_producer.Goals_linked [];
           producer = Some "alice";
           actor = Some "judge-rt";
         })
  in
  Alcotest.(check (option string))
    "verdict actor remains judge-rt" (Some "judge-rt") verdict_env.actor;
  Alcotest.(check (list string))
    "verdict heard at domain:verifier, keeper:alice, group:builders"
    [ "domain:verifier"; "keeper:alice"; "group:builders" ]
    (heard_strings verdict_env);
  (* 5. keeper:K Turn_closed -> [keeper:K; group:G(K)] *)
  let turn_env =
    Patchbay_producer.envelope
      (Patchbay_producer.Keeper_turn_closed
         { event_id = "e-turn"; keeper_name = "alice" })
  in
  Alcotest.(check (list string))
    "keeper turn_closed heard at keeper and group"
    [ "keeper:alice"; "group:builders" ]
    (heard_strings turn_env);
  (* 6. Single-routing wake merge upgrades Wake_carry + Wake_now -> single Wake_now *)
  let patch =
    must_parse_patch ~id:"heard-merge"
      {|
[patch]
name = "Heard-at and wake merge"

[[cables]]
id = "c-keeper-carry"
from = "keeper:alice.out.task_submitted"
to = "keeper:watcher.in.inbox"
wake = "carry"

[[cables]]
id = "c-group-now"
from = "group:builders.out.all"
to = "keeper:watcher.in.inbox"
wake = "now"

[[cables]]
id = "c-group-verdict"
from = "group:builders.out.verdict_approved"
to = "keeper:lead.in.inbox"
wake = "at_tick"
|}
  in
  let fx1 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None)
      submit_alice
  in
  let watcher_wakes =
    List.filter_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; wake; cable_id; _ }
          when String.equal keeper_name "watcher" ->
            Some (FC.wake_mode_to_string wake, cable_id)
        | _ -> None)
      fx1
  in
  Alcotest.(check (list (pair string string)))
    "merged single Wake_now for (watcher, e-sub-a)"
    [ ("now", "c-group-now") ]
    watcher_wakes;
  (* The verdict is heard at group:builders (producer=alice), so both the
     group out.all cable (-> watcher) and out.verdict_approved (-> lead) ring. *)
  let fx2 =
    Patchbay_engine.step_trigger ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens) ~patches:[ patch ]
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) verdict_env
  in
  Alcotest.(check (list string))
    "verdict producer fires group:builders.out.verdict_approved"
    [ "watcher"; "lead" ]
    (woke_keepers fx2)

let suites =
  [ ( "patchbay_engine"
    , [ Alcotest.test_case "a group hands an event to one member" `Quick
            test_engine_group_hands_an_event_to_one_member
      ; Alcotest.test_case "route_owner, broadcast" `Quick
            test_engine_route_owner_and_broadcast
      ; Alcotest.test_case "tool, addon actuation" `Quick
            test_engine_tool_addon_actuation
      ; Alcotest.test_case "multi-patch scoping, save round-trip" `Quick
            test_engine_multi_patch_scoping_and_save_round_trip
      ; Alcotest.test_case
            "cross-patch union save_atomic, scan_dir quarantine, engine defense"
            `Quick test_cross_patch_union_save_scan_and_engine
      ; Alcotest.test_case
            "save_atomic storage failure is not a rejection" `Quick
            test_save_atomic_storage_failure_is_not_a_rejection
      ; Alcotest.test_case "save_atomic write failure names the write step"
            `Quick test_save_atomic_write_failure_names_the_write_step
      ; Alcotest.test_case
            "first-class modules: TOML, fusion deliberate, goal port"
            `Quick test_first_class_modules_parse_and_route
      ; Alcotest.test_case "each patch hears its own panel's result"
            `Quick test_panel_ends_stay_in_their_patch
      ; Alcotest.test_case
            "heard_at address sets, verdict producer, and (keeper, event_id) wake merge"
            `Quick test_heard_at_address_sets_and_wake_deduplication
      ; Alcotest.test_case
            "the same subject and revision wakes a Keeper each time it passes a cable"
            `Quick test_engine_same_revision_wakes_a_keeper_each_time
      ; Alcotest.test_case
            "a Keeper that takes operator patches only is left out of the others"
            `Quick test_engine_operator_patch_only_keeper
      ; Alcotest.test_case
            "a steer cable takes a named add-on output to one Keeper" `Quick
            test_engine_steer_takes_a_named_addon_output_to_one_keeper
      ] )
  ]
