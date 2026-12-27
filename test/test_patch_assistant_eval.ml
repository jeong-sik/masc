(** Fixed requests and the evaluator for the Patchbay planning assistant.
    No model runs in this suite. Constructed answers exercise the evaluator,
    including wrong routes and an unwarranted proposal for a question. *)

module P = Patchbay_toml
module FC = Patchbay_first_class
module S = Patchbay_signal
open Patch_assistant_cases

let check_case file () =
  let { request; catalog; schedule_targets; silent_outputs; expected } = read file in
  if String.equal (String.trim request) "" then Alcotest.fail "no request";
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
  let verdict label want answer = Alcotest.(check bool) label want (correct expected answer) in
  verdict "runtime failure is never a clarification" false Failed;
  match expected with
  | Reply_only criterion ->
      verdict "needs an answer" false (Replied (" ", Addresses criterion));
      verdict "a reply alone is not a pass" false (Replied ("연결했습니다.", Unreviewed));
      verdict "missed the question" false (Replied ("연결했습니다.", Misses));
      verdict "a review of another criterion does not count" false (Replied ("답변", Addresses "other"));
      verdict "the case was reviewed" true (Replied ("답변", Addresses criterion));
      (match (read "task-done.toml").expected with
      | Wiring patch -> verdict "do not silently substitute an available Keeper" false (Proposed patch)
      | Reply_only _ -> Alcotest.fail "expected a working connection")
  | Wiring patch ->
      let rings = Patchbay_jack_rings.can_ring ~installed:[] (In_patch {patch; others=[]}) in
      List.iter (fun (c : S.cable) ->
        offered c.from_jack.owner;
        offered c.to_jack.target;
        if not (rings c.from_jack) then
          Alcotest.failf "silent source %s" (FC.out_jack_to_string c.from_jack)
      ) patch.cables;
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
    match (read "approval-gate.toml").expected with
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

let () =
  let cases = names () in
  Alcotest.run "patch assistant evaluation"
    [ "requests", List.map (fun file -> Alcotest.test_case file `Quick (check_case file)) cases
    ; "connections", [Alcotest.test_case "gate order" `Quick check_gate_order]
    ]
