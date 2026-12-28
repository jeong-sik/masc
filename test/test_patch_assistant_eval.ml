(** Fixed requests and the evaluator for the Patchbay planning assistant.
    No model runs in this suite. Constructed answers exercise the evaluator,
    including wrong routes and an unwarranted proposal for a question. *)

module P = Patchbay_toml
module FC = Patchbay_first_class
module S = Patchbay_signal
open Patch_assistant_cases

let single case =
  match case.turns with
  | [step] -> step.expected
  | [] | _ :: _ :: _ -> Alcotest.fail "expected an independent request"

let check_case case =
  let { catalog; schedule_targets; silent_outputs; _ } = case in
  let schedules = List.filter_map FC.schedule_id_of_module_addr catalog in
  Alcotest.(check (list string)) "every schedule names its recipient"
    (List.sort String.compare schedules) (List.map fst schedule_targets |> List.sort String.compare);
  List.iter (fun jack ->
    if Patchbay_jack_rings.can_ring ~installed:[] Outside_patch jack then
      Alcotest.failf "an output marked silent actually rings: %s" (FC.out_jack_to_string jack))
    silent_outputs;
  let offered address =
    if not (List.exists (FC.equal_module_addr address) catalog) then
      Alcotest.failf "unavailable module %s" (FC.module_addr_to_string address)
  in
  let check_patch (patch : P.patch_doc) =
    let rings = Patchbay_jack_rings.can_ring ~installed:[] (In_patch {patch; others=[]}) in
    List.iter (fun (c : S.cable) ->
      offered c.from_jack.owner;
      offered c.to_jack.target;
      if not (rings c.from_jack) then
        Alcotest.failf "silent source %s" (FC.out_jack_to_string c.from_jack)
    ) patch.cables
  in
  check_patch case.initial;
  List.iter (fun step -> match step.expected with
    | Wiring patch -> check_patch patch
    | Reply_only _ -> ()) case.turns

let check_request file () =
  let case = read Single file in
  check_case case;
  let expected = single case in
  let verdict label want answer = Alcotest.(check bool) label want (correct expected answer) in
  verdict "runtime failure is never a clarification" false Failed;
  match expected with
  | Reply_only criterion ->
      verdict "needs an answer" false (Replied (" ", Addresses criterion));
      verdict "a reply alone is not a pass" false (Replied ("연결했습니다.", Unreviewed));
      verdict "missed the question" false (Replied ("연결했습니다.", Misses));
      verdict "a review of another criterion does not count" false (Replied ("답변", Addresses "other"));
      verdict "the case was reviewed" true (Replied ("답변", Addresses criterion));
      (match single (read Single "task-done.toml") with
      | Wiring patch -> verdict "do not silently substitute an available Keeper" false (Proposed patch)
      | Reply_only _ -> Alcotest.fail "expected a working connection")
  | Wiring patch ->
      let first, rest = match patch.cables with
        | [] -> Alcotest.fail "no connection"
        | head :: tail -> head, tail
      in
      let proposal cables = Proposed {patch with cables} in
      verdict "no proposal" false (Replied ("설명", Unreviewed));
      let renamed = List.mapi (fun n (c : S.cable) -> {c with id = Printf.sprintf "wire-%d" n}) patch.cables in
      verdict "names and display order" true (Proposed {patch with name="another"; cables=List.rev renamed});
      verdict "lost a route" false (proposal rest);
      verdict "same route twice" false (proposal ({first with id="extra"} :: patch.cables));
      verdict "changed exclusion" false (proposal ({first with exclude_actor=not first.exclude_actor} :: rest));
      let gate = match first.gate with None -> Some S.Gate_approval_clear | Some _ -> None in
      verdict "changed gate" false (proposal ({first with gate} :: rest));
      let wake = if FC.equal_wake_mode first.wake FC.Wake_now then FC.Wake_at_tick else FC.Wake_now in
      verdict "changed wake" false (proposal ({first with wake} :: rest));
      let filter = if first.filter = S.Filter_any then S.Filter_goal_id "launch" else S.Filter_any in
      verdict "changed filter" false (proposal ({first with filter} :: rest));
      let to_jack = {first.to_jack with target = FC.Mod_keeper "unrequested"} in
      verdict "changed recipient" false (proposal ({first with to_jack} :: rest));
      verdict "changed authority" false (Proposed {patch with authority=P.Operator_authority});
      verdict "changed owner" false (Proposed {patch with authority=P.Owned (P.Owner.of_string "someone")});
      verdict "enabled without consent" false (Proposed {patch with enabled=true})

let check_gate_order () =
  let patch, cable =
    match single (read Single "approval-gate.toml") with
    | Wiring ({ cables = [cable]; _ } as patch) -> patch, cable
    | Wiring _ | Reply_only _ -> Alcotest.fail "expected one gated connection"
  in
  let gated id text =
    match P.parse_gate text with
    | Ok condition -> {cable with id; gate = Some condition}
    | Error message -> Alcotest.fail message
  in
  let original = gated "original" "all(approval_clear,not(all(group_has_idle:release,true)))" in
  let reordered = gated "reordered" "all(not(all(true,group_has_idle:release)),approval_clear)" in
  let expected = Wiring {patch with cables = [original]} in
  let accepts cables = correct expected (Proposed {patch with cables}) in
  Alcotest.(check bool) "nested order under not" true (accepts [reordered]);
  Alcotest.(check bool) "removing not changes delivery" false
    (accepts [gated "positive" "all(all(true,group_has_idle:release),approval_clear)"]);
  Alcotest.(check bool) "reordered duplicate still counts twice" false
    (accepts [original; reordered]);
  let changes = Patchbay_cable_changes.between ~before:[original] ~after:[original; reordered] in
  Alcotest.(check bool) "the extra cable keeps its submitted order" true
    (changes.removed = [] && changes.added = [reordered])

(* A good final graph cannot redeem a broken earlier edit. Change a
   connection shared by the original and the first proposal, then give
   the scorer the correct remainder of the conversation. *)
let check_edit file () =
  let case = read Edits file in
  check_case case;
  let reference step = match step.expected with
    | Wiring patch -> Proposed patch
    | Reply_only why -> Replied ("human-reviewed response", Addresses why)
  in
  let answers = List.map reference case.turns in
  let check label expected submitted =
    Alcotest.(check bool) label true (problems case submitted = expected)
  in
  check "reviewed conversation" [] answers;
  let first, rest = match answers with
    | Proposed patch :: rest -> patch, rest
    | [] | (Replied _ | Failed) :: _ -> Alcotest.fail "expected an edit first"
  in
  let original = List.find_opt (fun (c : S.cable) ->
      List.exists (Patchbay_cable_changes.same_route c) case.initial.cables) first.cables
  in
  let kept = match original with
    | Some c -> c
    | None -> Alcotest.fail "expected an existing connection to preserve"
  in
  let without = List.filter (fun (c : S.cable) -> c.id <> kept.id) first.cables in
  let reject label draft = check label [1, Wrong_answer] (Proposed draft :: rest) in
  reject "briefly lost the existing route" { first with cables = without };
  reject "changed an exclusion" { first with cables = {kept with exclude_actor = not kept.exclude_actor} :: without };
  reject "toggled the patch" { first with enabled = not first.enabled };
  reject "rewrote the document" { first with description = first.description ^ "!" };
  check "failed before a valid follow-up" [1, Failed_turn] (Failed :: rest);
  check "stopped early" [2, Missing_turn] [Proposed first];
  check "extra response" [List.length answers + 1, Extra_turn] (answers @ [Failed])

let check_recording () =
  let case = read Edits "missing-recipient.toml" in
  let input = inputs case in
  let module U = Yojson.Safe.Util in
  let patch = U.member "initial" input |> U.to_string in
  Alcotest.(check bool) "operator starts with only the existing routes"
    true (P.parse_toml ~id:case.initial.id patch = Ok case.initial);
  let recorded_reply = "mia가 보이지 않아 수신자를 그대로 두었습니다." in
  let row step =
    let response = match step.expected with
      | Wiring draft -> `Assoc ["kind", `String "proposed"; "toml", `String (P.to_toml_string draft)]
      | Reply_only _ ->
          `Assoc ["kind", `String "reply"; "message", `String recorded_reply; "review", `String "approved"]
    in
    `Assoc ["request", `String step.request; "response", response]
  in
  let rows = List.map row case.turns in
  let answers = match recording case (`List rows) with
    | Ok answers -> answers
    | Error why -> Alcotest.fail why
  in
  (match problems case answers with
   | [2, Needs_review _] -> ()
   | _ -> Alcotest.fail "a recorded reply must not review itself");
  let approve ~index ~request ~reply ~criterion =
    Alcotest.(check int) "turn to review" 2 index;
    Alcotest.(check string) "the actual reply" recorded_reply reply;
    let question = U.member "requests" input |> U.index (index - 1) |> U.to_string in
    Alcotest.(check string) "the question that prompted it" question request;
    Addresses criterion
  in
  Alcotest.(check bool) "accept the separately reviewed clarification" true
    (problems ~review:approve case answers = []);
  let invalid label rows = Alcotest.(check bool) label true (Result.is_error (recording case (`List rows))) in
  invalid "wrong request order" (List.rev rows);
  let request = U.member "request" (U.index 0 (`List rows)) in
  let bad fields = `Assoc ["request", request; "response", `Assoc fields] in
  invalid "malformed patch" [bad ["kind", `String "proposed"; "toml", `String "not a patch"]];
  invalid "conflicting response" [bad ["kind", `String "reply"; "message", `String "ok"; "toml", `String patch]]

let () =
  let tests suite fn = names suite |> List.map (fun file -> Alcotest.test_case file `Quick (fn file)) in
  Alcotest.run "patch assistant evaluation"
    [ "requests", tests Single check_request
    ; "edits", tests Edits check_edit
    ; "recording", [Alcotest.test_case "offline transcript" `Quick check_recording]
    ; "connections", [Alcotest.test_case "gate order" `Quick check_gate_order]
    ]
