(* A patch's tool cable takes a call from the Gate mode (RFC
   a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)

open Alcotest
module AQ = Masc.Keeper_approval_queue
module Cable = Tool_cable_fixture
module Gate = Masc.Keeper_gate
module Kind = Outside_text_laws
module Laws = Tool_cable_laws
module Mode = Masc.Keeper_gate_mode
module Refusal = Masc.Keeper_gate_refusal
module Rule_types = Keeper_approval_queue_rules_types

let taken : Gate.taken_call =
  { patch_id = "a-patch"; cable_id = "a-cable"; judge_id = "a-judge"; call_id = "a-call" }
;;

let failure_class =
  testable Tool_result.pp_tool_failure_class (fun a b -> a = b)
;;

(* A Keeper whose call is stopped has only this text to go on. It says who
   stopped the call and why. A template that is missing or names another
   variable would leave the bare answer in its place. *)
let test_a_stopped_call_says_who_and_why () =
  List.iter
    (fun (label, stop, facts, class_) ->
      let refusal : Gate.refusal = { taken; stop } in
      let message = Refusal.message refusal in
      let bare = Yojson.Safe.to_string (Gate.decision_to_yojson (Gate.Refused refusal)) in
      check bool (label ^ ": it is a sentence, not the bare answer") false
        (String.equal message bare);
      List.iter
        (fun fact ->
          check bool
            (label ^ ": it says " ^ fact)
            true
            (String_util.contains_substring message fact))
        ("a-patch" :: facts);
      check bool (label ^ ": no variable is left open") false
        (String_util.contains_substring message "{{");
      check failure_class label class_ (Refusal.failure_class refusal);
      let execution = Refusal.to_execution refusal in
      check bool (label ^ ": the effect did not begin") true
        (execution.failure_effect_disposition = Tool_result.Proven_pre_effect
         && execution.disposition = Tool_result.Failed class_))
    [ ( "a closed cable"
      , Laws.Stop_closed Patchbay_passage.Gate_shut
      , [ "a-cable"; Patchbay_passage.not_delivered_to_string Patchbay_passage.Gate_shut ]
      , Tool_result.Workflow_rejection )
    ; ( "a judge that stops it"
      , Laws.Stop_judged (Patch_walk_laws.Secret, "the third line holds a token")
      , [ "a-judge"
        ; Patch_walk_names.block_reason_name Patch_walk_laws.Secret
        ; "the third line holds a token"
        ]
      , Tool_result.Workflow_rejection )
    ; ( "a judge without a model"
      , Laws.Stop_unjudged Patchbay_judges.Nobody_to_ask
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a judge whose models rest"
      , Laws.Stop_unjudged Patchbay_judges.Every_model_resting
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a judge that gives no verdict"
      , Laws.Stop_unjudged Patchbay_judges.No_verdict
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a call its client withdrew"
      , Laws.Stop_unjudged Patchbay_judges.Call_withdrawn
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a cable that changed"
      , Laws.Stop_path_changed
      , [ "a-cable" ]
      , Tool_result.Dependency_unavailable )
    ; ( "patches that could not be read again"
      , Laws.Stop_path_unread
      , [ "a-cable" ]
      , Tool_result.Dependency_unavailable )
    ]
;;

let get show = function
  | Ok value -> value
  | Error error -> fail (show error)
;;

let storage_error = Masc.Keeper_approval_queue_result.storage_error_to_string
let keeper_name = "cable-owner"

let owner () =
  Masc_test_deps.meta_of_json_fixture
    (`Assoc [ "name", `String keeper_name; "trace_id", `String "cable-owner" ])
  |> get Fun.id
;;

let with_gate f =
  Eio_main.run
  @@ fun env ->
  (* A judgment that should have ended would wait for ever. *)
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 120.0
  @@ fun () ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env)
  @@ fun config ->
  let base_path = config.Masc.Workspace.base_path in
  let reset () =
    AQ.For_testing.reset_runtime_state ();
    Keeper_approval.Audit.For_testing.reset_store ()
  in
  reset ();
  Fun.protect ~finally:reset (fun () ->
    Masc.Keeper_meta_store.replace_snapshot config (owner ()) |> get Fun.id;
    ignore
      (AQ.install_persistence ~base_path
       |> get Masc.Keeper_approval_queue_result.install_error_to_string);
    f config base_path)
;;

let set_mode config mode = ignore (Mode.set config ~actor:"operator" mode |> get Fun.id)
let for_posts = Cable.patch ~takes:"effect:posts_elsewhere" ~keeper:keeper_name

let post ?(does = Kind.Posts_elsewhere) ~base_path text : Gate.request =
  { keeper_name
  ; base_path
  ; operation = Gate.connector_post_gate_operation
  ; effect_kind = does
  ; input = `Assoc [ "text", `String text ]
  ; call_summary = None
  ; causal_context = None
  ; task_id = None
  ; continuation_channel = None
  ; sandbox_profile = None
  }
;;

(* The same call, made while the Keeper works on a request of its own. *)
let asked_by operation (call : Gate.request) =
  let origin =
    Keeper_approval_origin.direct_operation
      ~operation_id:(Keeper_operation_id.of_string operation |> get Fun.id)
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:operation ~absolute_turn:1)
  in
  { call with causal_context = Some { Gate.turn_id = Some 1; origin; snapshot = (fun () -> `Null) } }
;;

let decide ?cycle_grant ?(keeper_always_allow = false) request =
  Gate.decide ?cycle_grant ~keeper_always_allow request
;;

(* What a decision says, without the ids that each run makes anew. *)
let said = function
  | Gate.Allow { source = Gate.Judged_by_cable { patch_id; cable_id; judge_id; call_id = _ }; _ }
    -> Printf.sprintf "%s let %s of %s run" judge_id cable_id patch_id
  | Gate.Allow { source = Gate.One_shot_resolution _; _ } -> "its approval let it run"
  | Gate.Allow { source = Gate.Exact_always_rule _; _ } -> "a rule let it run"
  | Gate.Allow { source; _ } -> Gate.authorization_source_to_string source
  | Gate.Refused { stop = Laws.Stop_closed why; _ } ->
    "closed: " ^ Patchbay_passage.not_delivered_to_string why
  | Gate.Refused { stop = Laws.Stop_judged (reason, note); _ } ->
    Printf.sprintf "stopped for %s: %s" (Patch_walk_names.block_reason_name reason) note
  | Gate.Refused { stop = Laws.Stop_unjudged silence; _ } ->
    "no verdict: " ^ Patchbay_judges.silence_name silence
  | Gate.Refused { stop = Laws.Stop_path_changed; _ } -> "the cable changed"
  | Gate.Refused { stop = Laws.Stop_path_unread; _ } -> "nobody can read the cable again"
  | Gate.Deferred { reason = Gate.Cable_handover (Rule_types.Judge_asks { note; judge_id; _ }); _ }
    -> Printf.sprintf "%s asks a person: %s" judge_id note
  | Gate.Deferred { reason = Gate.Cable_handover Rule_types.Patches_unread; _ } ->
    "a person, for unread patches"
  | Gate.Deferred { reason = Gate.Already_asked; _ } -> "already asked"
  | Gate.Deferred { reason; _ } -> Masc.Keeper_gate_projection.deferred_reason_to_string reason
  | Gate.Unavailable reason -> Gate.unavailable_reason_to_string reason
;;

let approval_id = function
  | Gate.Deferred { approval_id; _ } -> approval_id
  | (Gate.Allow _ | Gate.Refused _ | Gate.Unavailable _) as decision ->
    failf "no approval was asked for: %s" (said decision)
;;

let lets_run = Cable.lets_run
let stops = Laws.Said (Laws.Stop_it (Patch_walk_laws.Secret, "a token is in it"))
let asks = Laws.Said (Laws.Ask_a_person "is this for everyone?")

let check_ends label expected (heard : Cable.heard) =
  check (list string) label expected (List.rev heard.ends)
;;

let not_judged (heard : Cable.heard) =
  check int "nobody judged it" 0 (List.length heard.judged)
;;

(* The mode of the workspace neither lets a taken call past its judge nor asks
   anyone about a call that the judge let run. *)
let test_the_judge_answers_in_every_mode () =
  with_gate (fun config base_path ->
    Cable.write ~base_path (for_posts ());
    List.iter
      (fun mode ->
         set_mode config mode;
         List.iter
           (fun (label, judgment, answer, ended) ->
              Cable.with_host (fun () -> judgment) (fun heard ->
                check string label answer (said (decide (post ~base_path (label ^ Mode.to_string mode))));
                check int (label ^ ": judged once") 1 (List.length heard.judged);
                check_ends (label ^ ": the record") [ ended ] heard))
           [ "run", lets_run, "first-judge let calls-to-run of calls run", "ran"
           ; "stop", stops, "stopped for secret: a token is in it", "stopped"
           ; "ask", asks, "first-judge asks a person: is this for everyone?", "asked a person"
           ; ( "silence"
             , Laws.Said_nothing Patchbay_judges.No_verdict
             , "no verdict: no_verdict"
             , "stopped" )
           ])
      [ Mode.Always_allow; Mode.Auto_judge; Mode.Manual ])
;;

(* The tools that manage Keepers answer with a plain result. It says too that
   nothing began, or the turn would end over an effect that nobody can tell. *)
let test_a_stopped_management_call_began_nothing () =
  with_gate (fun config base_path ->
    Cable.write ~base_path (Cable.patch ~takes:"effect:hands_off" ~keeper:keeper_name ());
    Cable.with_host (fun () -> stops) (fun _ ->
      match
        Masc.Keeper_external_gate.with_external_gate_tool_result_option
          ~config
          ~meta:(owner ())
          ~operation:"masc_keeper_down"
          ~effect_kind:Kind.Hands_off
          ~destination:Masc.Keeper_call_destination.nowhere
          ~input:(`Assoc [])
          ~call_summary:None
          (fun () -> fail "the stopped call ran")
      with
      | Some (Tool_result.Failed { effect_disposition; _ }) ->
        check bool "the effect did not begin" true
          (effect_disposition = Tool_result.Proven_pre_effect)
      | Some (Tool_result.Completed _ | Tool_result.Deferred _) | None ->
        fail "the call was not stopped"))
;;

(* What a person allowed for the whole Keeper, or for this very call, stands. *)
let test_a_permission_needs_no_judge () =
  with_gate (fun config base_path ->
    set_mode config Mode.Manual;
    let call = post ~base_path "every morning" in
    let id = approval_id (decide call) in
    ignore
      (AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
         ~source:Rule_types.Human_operator ~remember_rule:true ()
       |> get AQ.resolve_error_to_string);
    Cable.write ~base_path (for_posts ());
    Cable.with_host (fun () -> stops) (fun heard ->
      check string "an exact rule" "a rule let it run" (said (decide call));
      check string "the Keeper's own switch"
        (Gate.authorization_source_to_string Gate.Keeper_always_allow)
        (said (decide ~keeper_always_allow:true (post ~base_path "anything")));
      not_judged heard;
      check_ends "and no cable took it" [] heard))
;;

let test_a_call_the_cable_is_not_for_stays_with_the_mode () =
  with_gate (fun config base_path ->
    Cable.write ~base_path (for_posts ());
    Cable.with_host (fun () -> stops) (fun heard ->
      let saves = post ~does:Kind.Persists ~base_path "a note" in
      let of_another = { (post ~base_path "a post") with keeper_name = "another" } in
      set_mode config Mode.Always_allow;
      List.iter
        (fun (label, call) ->
           check string label
             (Gate.authorization_source_to_string Gate.Workspace_always_allow)
             (said (decide call)))
        [ "another kind of call", saves; "another Keeper", of_another ];
      set_mode config Mode.Manual;
      check string "and the mode asks a person"
        (Masc.Keeper_gate_projection.deferred_reason_to_string Gate.Human_requested)
        (said (decide saves));
      not_judged heard;
      check_ends "and no cable took it" [] heard))
;;

let test_effects_choose_their_own_judges () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    let wire ~file ~judge takes =
      Cable.write ~base_path ~file
        (Cable.patch ~takes ~judge ~keeper:keeper_name ())
    in
    let routes first second =
      wire ~file:first ~judge:"first-judge" "effect:posts_elsewhere";
      wire ~file:second ~judge:"second-judge" "effect:persists,runs_code"
    in
    let route does =
      match decide (post ~base_path ~does "a call") with
      | Gate.Allow { source = Gate.Judged_by_cable { patch_id; judge_id; _ }; _ } ->
        patch_id, judge_id
      | result -> failf "expected a decision on the selected cable, got %s" (said result)
    in
    Cable.with_host (fun () -> lets_run) (fun heard ->
      List.iter
        (fun (a, b) ->
           routes (a ^ ".toml") (b ^ ".toml");
           check (pair string string) "the posting judge" (a, "first-judge") (route Kind.Posts_elsewhere);
           check (pair string string) "the other judge" (b, "second-judge") (route Kind.Runs_code);
           check (pair string string) "both effects" (b, "second-judge") (route Kind.Persists);
           match decide (post ~base_path ~does:Kind.Hands_off "another call") with
           | Gate.Allow { source = Gate.Workspace_always_allow; _ } -> ()
           | result -> failf "an unselected effect changed policy: %s" (said result))
        [ "a", "b"; "b", "a" ];
      check int "one judgment per selected call" 6 (List.length heard.judged));
    (* Switching the matching path during a judgment cannot move a verdict
       to the new cable, even if both declarations are independently sound. *)
    Cable.with_host
      (fun () ->
         routes "a.toml" "b.toml";
         lets_run)
      (fun _ ->
         match decide (post ~base_path "move while reading") with
         | Gate.Refused { stop = Laws.Stop_path_changed; _ } -> ()
         | result -> failf "the first verdict survived a move: %s" (said result)))
;;

let waits_for_person ~base_path id =
  match AQ.get_pending_entry_for_workspace ~base_path ~id |> get storage_error with
  | Some entry -> Masc.Keeper_gate_person.waits_for_person ~base_path entry
  | None -> failf "approval %s is gone" id
;;

(* A file that may hold the Keeper's cable and cannot be read. *)
let break_a_patch ~base_path =
  Cable.write ~base_path ~file:"broken.toml"
    (Printf.sprintf "[patch\nfrom = \"keeper:%s.out.tool_input\"\n" keeper_name)
;;

(* Nobody knows who judges the call. *)
let test_an_unread_patch_leaves_the_call_to_a_person () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    Cable.write ~base_path (for_posts ());
    break_a_patch ~base_path;
    Cable.with_host (fun () -> lets_run) (fun heard ->
      let asked = decide (post ~base_path "a post") in
      check string "a person is asked" "a person, for unread patches" (said asked);
      set_mode config Mode.Auto_judge;
      check bool "and the Auto Judge does not take it" true
        (waits_for_person ~base_path (approval_id asked));
      check string "a call no cable can take"
        (Gate.authorization_source_to_string Gate.Workspace_always_allow)
        (set_mode config Mode.Always_allow;
         said (decide (post ~does:Kind.Within ~base_path "a look")));
      not_judged heard))
;;

let grant_of ~base_path id =
  Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
  |> get Fun.id
  |> Keeper_event_queue.to_list
  |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
    match stimulus.payload with
    | Keeper_event_queue.Hitl_resolved resolution
      when String.equal resolution.approval_id id ->
      Gate.cycle_grant_of_resolution resolution
    | _ -> None)
  |> Option.get
;;

(* One question about one call of a request. A second judgment could let the call
   run while a person still decides on the first, or run it once more after that.
   The approval of another request is not waited for: when that request is called
   off, its approval runs nothing. *)
let test_a_call_left_to_a_person_is_asked_about_once () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    Cable.write ~base_path (for_posts ());
    Cable.with_host (fun () -> asks) (fun heard ->
      let call = post ~base_path "to everyone" in
      let id = approval_id (decide call) in
      check bool "a person decides" true (waits_for_person ~base_path id);
      let again label =
        let decision = decide call in
        check string label "already asked" (said decision);
        check string (label ^ ": the same approval") id (approval_id decision)
      in
      again "while it waits";
      check int "judged once" 1 (List.length heard.judged);
      let other = decide (asked_by "another-request" call) in
      check string "the same call of another request is judged on its own"
        "first-judge asks a person: is this for everyone?" (said other);
      check bool "and has an approval of its own" false
        (String.equal id (approval_id other));
      ignore
        (AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
           ~source:Rule_types.Human_operator ()
         |> get AQ.resolve_error_to_string);
      again "approved and not run yet";
      check string "the approval runs it" "its approval let it run"
        (said (decide ~cycle_grant:(grant_of ~base_path id) call));
      check int "and no judge is asked" 2 (List.length heard.judged);
      check string "the same words later are a new call"
        "first-judge asks a person: is this for everyone?"
        (said (decide call));
      check_ends "the record"
        [ "asked a person"
        ; "waited already"
        ; "asked a person"
        ; "waited already"
        ; "asked a person"
        ]
        heard))
;;

(* The same call made twice at once is judged twice, because nobody was asked
   about it yet. Once one judgment has left it to a person, the other neither lets
   it run nor asks again. *)
let test_a_call_judged_twice_at_once_is_asked_about_once () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    Cable.write ~base_path (for_posts ());
    List.iter
      (fun (label, verdict, ended) ->
         let call = post ~base_path label in
         let of_the_other = ref None in
         let judge () =
           match !of_the_other with
           | Some _ -> asks
           | None ->
             of_the_other := Some "";
             of_the_other := Some (approval_id (decide call));
             verdict
         in
         Cable.with_host judge (fun heard ->
           let decision = decide call in
           check string label "already asked" (said decision);
           check (option string) (label ^ ": one approval for both") !of_the_other
             (Some (approval_id decision));
           check_ends (label ^ ": the record") [ "asked a person"; ended ] heard))
      [ "it may run", lets_run, "waited already"
      ; "a person is to decide", asks, "asked a person"
      ])
;;

(* The question is out. If a judge let the call run now, the answer to it would
   have the call run again. *)
let test_a_call_asked_about_before_the_cable_waits_for_its_answer () =
  List.iter
    (fun (mode, who) ->
      with_gate (fun config base_path ->
        set_mode config mode;
        let call = post ~base_path "a post" in
        let id = approval_id (decide call) in
        Cable.write ~base_path (for_posts ());
        Cable.with_host (fun () -> lets_run) (fun heard ->
          let decision = decide call in
          check string "the same call" "already asked" (said decision);
          check string "it waits for the same approval" id (approval_id decision);
          ignore
            (AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
               ~source:who ()
             |> get AQ.resolve_error_to_string);
          check string "the answer of the one who was asked runs it"
            "its approval let it run"
            (said (decide ~cycle_grant:(grant_of ~base_path id) call));
          not_judged heard;
          check string "another call is judged"
            "first-judge let calls-to-run of calls run"
            (said (decide (post ~base_path "another post"))))))
    [ Mode.Manual, Rule_types.Human_operator; Mode.Auto_judge, Rule_types.Auto_judge ]
;;

(* Whoever was asked before the file broke may still answer, the Auto Judge too, so
   the Keeper is not told that only a person can. *)
let test_a_call_asked_about_before_a_patch_broke_keeps_its_question () =
  with_gate (fun config base_path ->
    set_mode config Mode.Auto_judge;
    let call = post ~base_path "a post" in
    let id = approval_id (decide call) in
    break_a_patch ~base_path;
    Cable.with_host (fun () -> lets_run) (fun heard ->
      let again = decide call in
      check string "the same call" "already asked" (said again);
      check string "it waits for the same approval" id (approval_id again);
      check string "a call nobody was asked about" "a person, for unread patches"
        (said (decide (post ~base_path "another post")));
      not_judged heard))
;;

(* What was asked about the call is what keeps it from running twice. *)
let test_a_queue_that_cannot_be_read_lets_nothing_run () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    Cable.write ~base_path (for_posts ());
    AQ.For_testing.reset_runtime_state ();
    Cable.with_host (fun () -> lets_run) (fun heard ->
      (match decide (post ~base_path "a post") with
       | Gate.Unavailable (Gate.Queue_storage_unavailable _) -> ()
       | decision -> failf "no store holds the approvals: %s" (said decision));
      not_judged heard;
      check_ends "the record" [ "queue unread" ] heard))
;;

(* The turn is made before the person's answer joins it, so the judge would let
   the refused call run without this. *)
let test_the_judge_is_told_what_a_person_refused () =
  with_gate (fun _config base_path ->
    Cable.write ~base_path (for_posts ());
    Cable.with_host (fun () -> asks) (fun heard ->
      let json = testable Yojson.Safe.pp Yojson.Safe.equal in
      let call = post ~base_path "to everyone" in
      let id = approval_id (decide call) in
      check json "nobody refused it yet" `Null (Cable.shown heard "refused_by_person");
      ignore
        (AQ.resolve_with_policy ~base_path ~id
           ~decision:(Rule_types.Decision.Reject "not before noon")
           ~source:Rule_types.Human_operator ()
         |> get AQ.resolve_error_to_string);
      ignore (decide call : Gate.decision);
      check json "why a person refused it" (`String "not before noon")
        (Cable.shown heard "refused_by_person");
      ignore (decide (post ~base_path "to one") : Gate.decision);
      check json "another call was not refused" `Null
        (Cable.shown heard "refused_by_person")))
;;

(* A judgment takes as long as a model needs. A cable that was moved, cut or shut
   in the meantime no longer lets the call through, and neither does the verdict
   of a judge that is told something else by now. *)
let test_the_cable_is_read_again_after_the_judgment () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    let during change judgment =
      Cable.write ~base_path (for_posts ());
      Cable.with_host
        (fun () ->
           Cable.write ~base_path change;
           judgment)
        (fun _ -> said (decide (post ~base_path "a post")))
    in
    let changed = "the cable changed" in
    List.iter
      (fun (label, change, answer) ->
         check string label answer (during change lets_run);
         check string (label ^ ": a stop stands") "stopped for secret: a token is in it"
           (during change stops))
      [ "another judge", for_posts ~judge:"second-judge" (), changed
      ; "other instructions", for_posts ~instructions:"Stop every call." (), changed
      ; ( "another kind of call"
        , Cable.patch ~takes:"effect:writes_outside" ~keeper:keeper_name ()
        , changed )
      ; "the patch is off", for_posts ~enabled:false (), changed
      ; ( "a file nobody can read"
        , "[patch\n" ^ for_posts ()
        , "nobody can read the cable again" )
      ];
    check string "the same cable" "first-judge let calls-to-run of calls run"
      (during (for_posts ()) lets_run);
    let patch =
      Patchbay_toml.parse_toml ~id:Cable.patch_id (for_posts ())
      |> get Patchbay_toml.parse_error_to_string
    in
    let renamed = Patchbay_toml.to_toml_string { patch with name = "renamed" } in
    check string "the name changes the revision but leaves the same judge and path"
      "first-judge let calls-to-run of calls run" (during renamed lets_run);
    let asked = ref 0 in
    let closed () =
      incr asked;
      if !asked > 1 then Some Patchbay_passage.Gate_shut else None
    in
    Cable.with_host ~closed (fun () -> lets_run) (fun _ ->
      check string "shut during the judgment"
        ("closed: " ^ Patchbay_passage.not_delivered_to_string Patchbay_passage.Gate_shut)
        (said (decide (post ~base_path "a post")))))
;;

(* A client that stopped waiting may make the call again. The first must not run
   when a verdict comes after that, and nobody needs the verdict any more. *)
let test_a_withdrawn_call_does_not_run () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    Cable.write ~base_path (for_posts ());
    let does_not_run call ~closed judge =
      Cable.with_host ~closed judge (fun heard ->
        check string "it does not run" "no verdict: call_withdrawn"
          (said
             (Runtime_tool_withdrawal.during call (fun () ->
                decide (post ~base_path "a post"))));
        check_ends "the record" [ "stopped" ] heard)
    in
    let withdrawn_while judge =
      let call = Runtime_tool_withdrawal.create () in
      does_not_run call
        ~closed:(fun () -> None)
        (fun () ->
           Runtime_tool_withdrawal.withdraw call;
           judge ())
    in
    withdrawn_while Eio.Fiber.await_cancel;
    withdrawn_while (fun () -> lets_run);
    (* The judge has let it run by then, and the patches are read again. *)
    let call = Runtime_tool_withdrawal.create () in
    let judged = ref false in
    does_not_run call
      ~closed:(fun () ->
        if !judged then Runtime_tool_withdrawal.withdraw call;
        None)
      (fun () ->
         judged := true;
         lets_run))
;;

let test_a_closed_cable_asks_nobody () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    Cable.write ~base_path (for_posts ());
    let closed () = Some Patchbay_passage.Owner_mismatch in
    Cable.with_host ~closed (fun () -> lets_run) (fun heard ->
      check string "it does not run"
        ("closed: " ^ Patchbay_passage.not_delivered_to_string Patchbay_passage.Owner_mismatch)
        (said (decide (post ~base_path "a post")));
      not_judged heard;
      check_ends "the record" [ "stopped" ] heard);
    (* A command-line process has no server above its Gate. *)
    check string "a Gate with no host" "no verdict: nobody_to_ask"
      (said (decide (post ~base_path "a post"))))
;;

(* The judge decides on what it is shown, and it is a model of an outside
   provider: it gets the turn and the call, and no secret of the Keeper. *)
let test_what_the_judge_is_shown () =
  with_gate (fun _config base_path ->
    Cable.write ~base_path (for_posts ());
    let token = "sk-abcdefghijklmnopqrstuvwx" in
    let snapshot () =
      `Assoc
        [ "user_message", `String "tell the others"
        ; "db_password", `String "plain snapshot fixture value"
        ; "completed_tool_calls", `List [ `Assoc [ "input", `String ("login " ^ token) ] ]
        ; token, `Int 1
        ]
    in
    let call =
      { (post ~base_path "") with
        input =
          `Assoc
            [ "text", `String ("done with " ^ token)
            ; token, `Int 1
            ; "db_password", `String "plain call fixture value"
            ]
      ; causal_context =
          Some { Gate.turn_id = Some 3; origin = Keeper_approval_origin.unavailable; snapshot }
      }
    in
    Cable.with_host (fun () -> lets_run) (fun heard ->
      ignore (decide call : Gate.decision);
      ignore (decide (post ~base_path "a call of no turn") : Gate.decision);
      match heard.judged with
      | [ without_turn, _; turn, shown ] ->
        let json = testable Yojson.Safe.pp Yojson.Safe.equal in
        let member name = Yojson.Safe.Util.member name (Yojson.Safe.from_string shown) in
        let contains = String_util.contains_substring in
        check bool "the turn" true (contains turn "tell the others" && contains turn "login");
        check json "a call of no turn" `Null (Yojson.Safe.from_string without_turn);
        let field name json = Yojson.Safe.Util.member name json in
        check json "the turn follows display masking" (`String "[REDACTED]")
          (field "db_password" (Yojson.Safe.from_string turn));
        check json "the call follows display masking" (`String "[REDACTED]")
          (field "db_password" (member "arguments"));
        check json "the tool" (`String call.operation) (member "tool");
        check json "what the call does"
          (`String (Outside_text_vocabulary.effect_name call.effect_kind))
          (member "effect");
        check bool "the arguments" true
          (contains (Yojson.Safe.to_string (member "arguments")) "done with");
        List.iter
          (fun text -> check bool "without the secret" false (contains text token))
          [ turn; shown ]
      | judged -> failf "expected two judgments, got %d" (List.length judged)))
;;

(* Its model can belong to another provider than the Keeper's. The turn goes there because
   the patch says so. What the tools gave back goes there when the operator says that too. *)
let test_the_judge_is_shown_results_only_where_the_operator_says_so () =
  with_gate (fun _config base_path ->
    Cable.write ~base_path (for_posts ());
    let turn = Masc_test_deps.Judge_turn.capture ~base_path ~keeper_name in
    let check_shown label ~turn ~expected ~tells =
      let call = { (post ~base_path "a post") with causal_context = Some turn } in
      Cable.with_host (fun () -> lets_run) (fun heard ->
        check string (label ^ ": its verdict counts") "first-judge let calls-to-run of calls run"
          (said (decide call));
        match heard.judged with
        | [ shown, (_ : string) ] ->
          check (testable Yojson.Safe.pp Yojson.Safe.equal) (label ^ ": the turn") expected
            (Yojson.Safe.from_string shown);
          check (list bool) (label ^ ": what its text is asked to explain") [ tells ]
            heard.tells_results
        | judged -> failf "%s: expected one judgment, got %d" label (List.length judged))
    in
    Masc_test_deps.with_judges_told_more (fun () ->
      check_shown "while enabled" ~turn ~tells:true
        ~expected:(Masc_test_deps.Judge_turn.expected ~reads_results:true);
      let incomplete label calls ordinary_omitted =
        let expected =
          [ Gate.completed_calls_key, `List calls; Gate.omitted_calls_key, `Int 0 ]
        in
        let snapshot () = `Assoc ((Gate.ordinary_omitted_key, ordinary_omitted) :: expected) in
        check_shown label ~turn:{ turn with snapshot } ~expected:(`Assoc expected) ~tells:false
      in
      incomplete "a missing result is not text" [ `Assoc [ Gate.returned_key, `Null ] ] (`Int 0);
      incomplete "contradictory counts do not prove a first call" [] (`Int 1);
      let turn, expected = Masc_test_deps.Judge_turn.media () in
      check_shown "attachment without results" ~turn ~expected ~tells:false;
      check_shown "the first call of a turn" ~tells:true
        ~turn:(Masc_test_deps.Judge_turn.first_call ~base_path ~keeper_name)
        ~expected:(Masc_test_deps.Judge_turn.without_calls ~omitted:0);
      check_shown "saved before the operator allowed it" ~tells:false
        ~turn:(Masc_test_deps.Judge_turn.saved_before ())
        ~expected:(Masc_test_deps.Judge_turn.without_calls ~omitted:0);
      check_shown "behind a call too long to be listed" ~tells:false
        ~turn:(Masc_test_deps.Judge_turn.behind_a_long_call ~base_path ~keeper_name)
        ~expected:(Masc_test_deps.Judge_turn.without_calls ~omitted:1));
    check_shown "after the operator turns it off" ~turn ~tells:false
      ~expected:(Masc_test_deps.Judge_turn.expected ~reads_results:false);
    (* The ordinary window itself can have omissions. Two ordinary inputs
       displaced by a later service result must return in their old order. *)
    let module E = Masc.Keeper_gate_causal_context in
    let module History = Masc_test_deps.Judge_turn in
    let history = History.start () in
    let ordinary input =
      E.record history
        (E.completed_call ~operation:"read" ~input:(`String input)
           ~returned:"only when enabled" (Tool_result.Completed ()))
    in
    let large = String.make E.evidence_budget_bytes 'x' in
    ordinary large;
    ordinary "one";
    ordinary "two";
    History.record_additional history large;
    ordinary "three";
    let expected = (E.snapshot history).snapshot () in
    let saved = (E.for_judge ~base_path ~keeper_name history).snapshot () in
    let omitted view = Yojson.Safe.Util.(member Gate.omitted_calls_key view |> to_int) in
    check int "ordinary calls outside the window" 1 (omitted expected);
    check int "all calls outside the window" 4 (omitted saved);
    check_shown "restore every displaced input with ordinary omissions"
      ~turn:{ turn with snapshot = (fun () -> saved) } ~expected ~tells:false)
;;

(* Finding out where a call goes can cost a request to a service, so the judge that
   the call is shown to is the only one it is found out for. *)
let test_the_judge_is_told_where_a_call_goes () =
  with_gate (fun config base_path ->
    set_mode config Mode.Auto_judge;
    Cable.write ~base_path (for_posts ());
    let json = testable Yojson.Safe.pp Yojson.Safe.equal in
    let place = `Assoc [ "place", `String "discord"; "name", `String "release" ] in
    let looks = ref 0 in
    let destination () =
      incr looks;
      Some place
    in
    Cable.with_host (fun () -> asks) (fun heard ->
      let call = post ~base_path "to everyone" in
      let id = approval_id (Gate.decide ~destination ~keeper_always_allow:false call) in
      check json "the place" place (Cable.shown heard Gate.destination_key);
      check bool "a person decides now" true (waits_for_person ~base_path id);
      check string "the call waits for that person" "already asked"
        (said (Gate.decide ~destination ~keeper_always_allow:false call));
      check string "a call nobody judges"
        (Gate.authorization_source_to_string Gate.Keeper_always_allow)
        (said (Gate.decide ~destination ~keeper_always_allow:true (post ~base_path "to one")));
      check int "looked at once" 1 !looks;
      ignore (decide (post ~base_path "a call that leaves no words") : Gate.decision);
      check json "no place" `Null (Cable.shown heard Gate.destination_key);
      check (list bool) "the judge's text is asked to explain a place where there is one"
        [ true; false ] (List.rev heard.tells_place)))
;;

(* The Keeper's own tools, up to the Gate. The judge stops each call, so none is
   sent. *)
let test_the_tools_say_where_their_calls_go () =
  with_gate (fun config base_path ->
    Cable.write ~base_path (Cable.patch ~keeper:keeper_name ());
    let channel = "100000000000000001" in
    let (_ : Yojson.Safe.t) =
      Channel_gate_discord_state.bind ~channel_id:channel ~keeper_name ~actor_name:"operator"
      |> get Channel_gate_binding_store.mutation_error_to_string
    in
    Masc.Keeper_connector_names.remember ~base_dir:base_path ~connector:"discord"
      ~scope:Masc.Keeper_connector_names.Channel ~id:channel ~name:"dev-review" ();
    let meta = owner () in
    let release_post _ ~draft:_ = Ok () in
    let on_a_message =
      [ "channel_id", `String channel; "message_id", `String "400000000000000001" ]
    in
    let react () =
      Masc.Keeper_surface_react_tool.handle_surface_react_with_outcome ~config ~meta
        ~args:
          (`Assoc (("surface", `String "discord") :: ("emoji", `String "👀") :: on_a_message))
        ()
    in
    let start_a_thread () =
      Masc.Keeper_surface_thread_tool.handle_surface_start_thread_with_outcome ~config ~meta
        ~release_post
        ~args:(`Assoc (("name", `String "The plan") :: on_a_message))
        ()
    in
    let post () =
      Masc.Keeper_surface_post_tool.surface_post_with_outcome ~config ~meta ~release_post
        ~args:
          (`Assoc
             [ "surface", `String "discord"
             ; "channel_id", `String channel
             ; "content", `String "Done."
             ])
        ()
    in
    let json = testable Yojson.Safe.pp Yojson.Safe.equal in
    List.iter
      (fun (label, call) ->
         Cable.with_host (fun () -> stops) (fun heard ->
           let (result : Masc.Keeper_tool_execution.t) = call () in
           (match result.disposition with
            | Tool_result.Failed _ -> ()
            | Tool_result.Completed _ | Tool_result.Deferred _ ->
              failf "%s was not stopped: %s" label result.raw_output);
           check json label
             (`Assoc [ "place", `String "discord"; "name", `String "dev-review" ])
             (Cable.shown heard Gate.destination_key)))
      [ "a reaction", react; "a thread", start_a_thread; "a post", post ])
;;

(* What the server answers the Gate with. Only the judge is a stand-in: its
   models run elsewhere. *)
let test_the_servers_host_keeps_a_line_of_each_taken_call () =
  with_gate (fun config base_path ->
    set_mode config Mode.Always_allow;
    let host judgment =
      { Masc.Patchbay_tool_gate.host with
        Masc.Keeper_gate_cable.judge =
          (fun ~base_path:_ ~keeper_name:_ ~patch_id:_ ~judge:_ ~call_id:_ ~tells_place:_
               ~tells_results:_ ~turn:_ ~call:_ -> judgment)
      }
    in
    let secret = "meet at noon" in
    let decided ?gate ?does judgment =
      Cable.write ~base_path (for_posts ?gate ());
      let remove = Masc.Keeper_gate_cable.install (host judgment) in
      Fun.protect ~finally:remove (fun () -> decide (post ?does ~base_path secret))
    in
    let ran = decided lets_run in
    let call_id =
      match ran with
      | Gate.Allow { source = Gate.Judged_by_cable { call_id; _ }; _ } -> call_id
      | decision -> failf "the judge let it run: %s" (said decision)
    in
    check string "a condition that is shut"
      ("closed: " ^ Patchbay_passage.not_delivered_to_string Patchbay_passage.Gate_shut)
      (said (decided ~gate:"false" lets_run));
    ignore (decided ~gate:"true" stops : Gate.decision);
    ignore (decided asks : Gate.decision);
    ignore (decided ~does:Kind.Persists stops : Gate.decision);
    let ({ newest; total = _ } : Masc.Patchbay_passage_store.cable_lines) =
      Masc.Patchbay_passage_store.cable_lines
        ~masc_root:(Masc.Workspace.masc_dir config)
        ~now:(Unix.gettimeofday ())
        ~patch_id:Cable.patch_id
        ~cable_id:Cable.cable_id
        ~limit:10
      |> get Fun.id
    in
    let of_line (line : Patchbay_passage.t) =
      match line.outcome with
      | Patchbay_passage.Delivered { row_id } when row_id = Some call_id -> "ran"
      | Patchbay_passage.Not_delivered Patchbay_passage.Gate_shut -> "shut"
      | Patchbay_passage.Refused _ -> "refused"
      | _ -> "something else"
    in
    check (list string) "one line for each call the cable took"
      [ "ran"; "shut"; "refused"; "refused" ]
      (List.rev_map of_line newest);
    let expected gate =
      Patchbay_toml.parse_toml ~id:Cable.patch_id (for_posts ?gate ())
      |> get Patchbay_toml.parse_error_to_string
      |> Patchbay_toml.revision |> Agent_core_sha256.to_hex |> Option.some
    in
    check (list (option string)) "each line keeps the condition that governed its call"
      (List.map expected [None; Some "false"; Some "true"; None])
      (List.rev_map (fun (line : Patchbay_passage.t) ->
        Option.map Agent_core_sha256.to_hex line.patch_revision) newest);
    List.iter
      (fun (line : Patchbay_passage.t) ->
         check bool "the line says whose call of which tool it was" true
           (line.receiver = Patchbay_passage.Tool_run { keeper = keeper_name }
            && line.envelope.fact
               = Patchbay_signal.Tool_input
                   { tool_name = Gate.connector_post_gate_operation
                   ; does = Kind.Posts_elsewhere
                   });
         let text = Yojson.Safe.to_string (Patchbay_passage.to_yojson line) in
         List.iter
           (fun words ->
              check bool ("it keeps no word of: " ^ words) false
                (String_util.contains_substring text words))
           [ secret; "a token is in it"; "is this for everyone?" ])
      newest)
;;

let () =
  run
    "Keeper Gate cable"
    [ ( "a taken call"
      , [ test_case "the judge answers in every mode" `Quick
            test_the_judge_answers_in_every_mode
        ; test_case "a stopped management call began nothing" `Quick
            test_a_stopped_management_call_began_nothing
        ; test_case "a permission needs no judge" `Quick test_a_permission_needs_no_judge
        ; test_case "a call the cable is not for" `Quick
            test_a_call_the_cable_is_not_for_stays_with_the_mode
        ; test_case "effects select one judge across patches" `Quick test_effects_choose_their_own_judges
        ; test_case "unread patches leave it to a person" `Quick
            test_an_unread_patch_leaves_the_call_to_a_person
        ; test_case "a person is asked once" `Quick
            test_a_call_left_to_a_person_is_asked_about_once
        ; test_case "judged twice at once" `Quick
            test_a_call_judged_twice_at_once_is_asked_about_once
        ; test_case "asked about before the cable was there" `Quick
            test_a_call_asked_about_before_the_cable_waits_for_its_answer
        ; test_case "asked about before a patch broke" `Quick
            test_a_call_asked_about_before_a_patch_broke_keeps_its_question
        ; test_case "a queue that cannot be read" `Quick
            test_a_queue_that_cannot_be_read_lets_nothing_run
        ; test_case "what a person refused" `Quick
            test_the_judge_is_told_what_a_person_refused
        ; test_case "the cable is read again" `Quick
            test_the_cable_is_read_again_after_the_judgment
        ; test_case "a withdrawn call does not run" `Quick
            test_a_withdrawn_call_does_not_run
        ; test_case "a closed cable asks nobody" `Quick test_a_closed_cable_asks_nobody
        ; test_case "what the judge is shown" `Quick test_what_the_judge_is_shown
        ; test_case "results only where the operator says so" `Quick
            test_the_judge_is_shown_results_only_where_the_operator_says_so
        ; test_case "where the call goes" `Quick test_the_judge_is_told_where_a_call_goes
        ; test_case "the tools say where their calls go" `Quick
            test_the_tools_say_where_their_calls_go
        ; test_case "each taken call leaves a line" `Quick
            test_the_servers_host_keeps_a_line_of_each_taken_call
        ] )
    ; ( "a stopped call"
      , [ test_case "says who stopped it and why" `Quick test_a_stopped_call_says_who_and_why ] )
    ]
;;
