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

(* A good final graph cannot redeem a broken earlier edit. Inject each
   fault in isolation, including at turns that only ask a question. *)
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
  check "stopped early" [2, Missing_turn] [List.hd answers];
  check "extra response" [List.length answers + 1, Extra_turn] (answers @ [Failed]);
  List.iteri (fun index answer ->
    let reject label issue bad =
      let submitted = List.mapi (fun i good -> if i = index then bad else good) answers in
      check label [index + 1, issue] submitted
    in
    reject "failed request" Failed_turn Failed;
    match answer with
    | Replied (text, _) -> reject "missed the question" Wrong_answer (Replied (text, Misses))
    | Failed -> Alcotest.fail "a reference answer must succeed"
    | Proposed draft ->
        let wrong label draft = reject label Wrong_answer (Proposed draft) in
        wrong "toggled the patch" { draft with enabled = not draft.enabled };
        wrong "rewrote the document" { draft with description = draft.description ^ "!" };
        List.iter (fun (c : S.cable) ->
          let others = List.filter (fun (other : S.cable) -> other.id <> c.id) draft.cables in
          wrong "lost a required route" { draft with cables = others };
          wrong "changed an exclusion"
            { draft with cables = {c with exclude_actor = not c.exclude_actor} :: others }
        ) draft.cables
  ) answers

let entry step response = `Assoc ["request", `String step.request; "response", response]

let proposal ?(activation = ["activation_blocked", `Null]) draft =
  `Assoc (["kind", `String "proposed"; "toml", `String (P.to_toml_string draft)] @ activation)

let check_recording () =
  let owner = P.Owner.of_string "person-a" in
  let name = "missing-recipient.toml" in
  let case = read ~owner Edits name in
  let run ?decision label code args =
    let exe = Filename.concat (Filename.dirname Sys.executable_name) "score_patch_assistant.exe" in
    let flags = match decision with None -> [] | Some _ -> ["--review"] in
    let command = [exe; "--owner"; P.Owner.to_string owner; "edits"; name] @ args @ flags in
    let ic, oc = Unix.open_process_args exe (Array.of_list command) in
    Option.iter (fun line -> output_string oc (line ^ "\n")) decision;
    close_out oc;
    let output = In_channel.input_all ic in
    (match Unix.close_process (ic, oc) with
     | Unix.WEXITED status -> Alcotest.(check int) label code status
     | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail label);
    output
  in
  let input = run "print the exercise" 0 [] |> Yojson.Safe.from_string in
  let module U = Yojson.Safe.Util in
  let patch = U.member "initial" input |> U.to_string in
  Alcotest.(check bool) "operator starts with only the existing routes"
    true (P.parse_toml ~id:case.initial.id patch = Ok {case.initial with authority = P.Owned owner});
  let recorded_reply = "mia가 보이지 않아 수신자를 그대로 두었습니다." in
  let row ?authority ?activation step =
    let response = match step.expected with
      | Wiring draft ->
          let authority = Option.value authority ~default:draft.authority in
          proposal ?activation {draft with authority}
      | Reply_only _ ->
          `Assoc ["kind", `String "reply"; "message", `String recorded_reply; "review", `String "approved"]
    in
    entry step response
  in
  let rows = List.map (fun step -> row step) case.turns in
  let score ?decision label code entries =
    let file = Filename.temp_file "patch-recording-" ".json" in
    Fun.protect ~finally:(fun () -> Sys.remove file) (fun () ->
      Yojson.Safe.to_file file (`List entries);
      ignore (run ?decision label code [file]))
  in
  score "ignore the recorded approval" 1 rows;
  score ~decision:"" "defer" 1 rows;
  score ~decision:"n" "decline" 1 rows;
  score ~decision:"y" "approve the clarification" 0 rows;
  let approve ~index ~request ~reply ~criterion =
    Alcotest.(check int) "turn to review" 2 index;
    Alcotest.(check string) "the actual reply" recorded_reply reply;
    let question = U.member "requests" input |> U.index (index - 1) |> U.to_string in
    Alcotest.(check string) "the question that prompted it" question request;
    Addresses criterion
  in
  let issues entries = match score_recording ~review:approve case (`List entries) with
    | Ok result -> result
    | Error why -> Alcotest.fail why
  in
  let change_first ?authority ?activation () = match case.turns, rows with
    | step :: _, _ :: rest -> row ?authority ?activation step :: rest
    | _ -> Alcotest.fail "expected an initial edit"
  in
  Alcotest.(check bool) "accept the separately reviewed clarification" true (issues rows = []);
  let reject label authority =
    Alcotest.(check bool) label true (issues (change_first ~authority ()) = [1, Wrong_answer])
  in
  reject "lost personal ownership" P.Shared;
  reject "reassigned personal ownership" (P.Owned (P.Owner.of_string "person-b"));
  let why = "cannot activate" in
  let activation = ["activation_blocked", `String why] in
  let blocked = change_first ~activation () in
  score ~decision:"y" "a later usable draft cannot erase an activation block" 1 blocked;
  Alcotest.(check bool) "correct graph but blocked" true
    (issues blocked = [1, Activation_blocked why]);
  Alcotest.(check bool) "report changed owner and activation independently" true
    (issues (change_first ~authority:P.Shared ~activation ()) =
       [1, Wrong_answer; 1, Activation_blocked why]);
  let personal = single (read ~owner Single "task-done.toml") in
  (match single (read Single "task-done.toml") with
   | Wiring draft ->
       Alcotest.(check bool) "the server assigns the owner of a new personal patch"
         true (correct personal (Proposed {draft with authority = P.Owned owner}));
       Alcotest.(check bool) "a shared proposal cannot satisfy this personal request"
         false (correct personal (Proposed draft))
   | Reply_only _ -> Alcotest.fail "expected a proposal");
  let invalid label entries = score label 2 entries in
  invalid "wrong request order" (List.rev rows);
  let first = List.hd case.turns in
  let bad fields = entry first (`Assoc fields) in
  let malformed label activation =
    Alcotest.(check bool) label true
      (Result.is_error (score_recording case (`List (change_first ~activation ()))))
  in
  invalid "missing activation" (change_first ~activation:[] ());
  malformed "duplicate activation" (("activation_blocked", `Null) :: activation);
  malformed "wrong activation type" ["activation_blocked", `Bool false];
  malformed "empty block" ["activation_blocked", `String "  "];
  invalid "malformed patch" [bad ["kind", `String "proposed"; "toml", `String "not a patch";
                                  "activation_blocked", `Null]];
  invalid "conflicting response" [bad ["kind", `String "reply"; "message", `String "ok"; "toml", `String patch]];
  invalid "activation on a reply" [bad (["kind", `String "reply"; "message", `String "ok"] @ activation)]

let check_restoration () =
  let case = read Edits "undo-all.toml" in
  let review ~index:_ ~request:_ ~reply:_ ~criterion = Addresses criterion in
  let score rows = score_recording ~review case (`List rows) in
  let message kind = `Assoc ["kind", `String kind; "message", `String "확인"] in
  match case.turns with
  | [({expected = Wiring edited; _} as first); question; undo; ({expected = Wiring next; _} as last)] ->
      let start = [entry first (proposal edited); entry question (message "reply")] in
      let restored = start @ [entry undo (message "restored")] in
      let invalid label rows = Alcotest.(check bool) label true (Result.is_error (score rows)) in
      Alcotest.(check bool) "undo after a question, then start from the original" true
        (score (restored @ [entry last (proposal next)]) = Ok []);
      Alcotest.(check bool) "claiming an undo in prose leaves the pending edit" true
        (score (start @ [entry undo (message "reply"); entry last (proposal next)]) = Ok [3, Wrong_answer]);
      invalid "no preview yet" [entry first (message "restored")];
      invalid "already restored" (restored @ [entry last (message "restored")]);
      invalid "an unchanged proposal cannot stand for undo" (start @ [entry undo (proposal case.initial)]);
      invalid "activated yet blocked"
        [entry first (proposal ~activation:["activation_blocked", `String "blocked"] {edited with enabled = true})]
  | _ -> Alcotest.fail "expected edit, question, undo, edit"

let () =
  let tests suite fn = names suite |> List.map (fun file -> Alcotest.test_case file `Quick (fn file)) in
  Alcotest.run "patch assistant evaluation"
    [ "requests", tests Single check_request
    ; "edits", tests Edits check_edit
    ; "recording", [Alcotest.test_case "offline transcript" `Quick check_recording;
                    Alcotest.test_case "undo and resume" `Quick check_restoration]
    ; "connections", [Alcotest.test_case "gate order" `Quick check_gate_order]
    ]
