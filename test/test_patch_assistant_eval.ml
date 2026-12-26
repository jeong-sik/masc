(** Fixed requests and the evaluator for the Patchbay planning assistant.
    No model runs in this suite. Constructed answers exercise the evaluator,
    including wrong routes and an unwarranted proposal for a question. *)

module P = Patchbay_toml
module FC = Patchbay_first_class
module S = Patchbay_signal
module Changes = Patchbay_cable_changes

type expected = Wiring of P.patch_doc | Reply_only of string
type case = { request : string; catalog : FC.module_addr list; expected : expected }
(* The person scoring an actual transcript judges the case's criterion.
   Neither the assistant nor punctuation in its prose supplies this fact. *)
type review = Unreviewed | Addresses of string | Misses
type answer = Proposed of P.patch_doc | Replied of string * review | Failed

let correct expected answer =
  match expected, answer with
  | Wiring wanted, Proposed candidate ->
      not candidate.enabled
      && candidate.authority = wanted.authority
      && candidate.mounted = wanted.mounted
      && candidate.bays = wanted.bays
      && candidate.utilities = wanted.utilities
      && candidate.walks = wanted.walks
      && candidate.judges = wanted.judges
      && candidate.outside_text = wanted.outside_text
      && Changes.is_empty (Changes.between ~before:wanted.cables ~after:candidate.cables)
  | Reply_only criterion, Replied (reply, Addresses reviewed) ->
      String.equal criterion reviewed && not (String.equal (String.trim reply) "")
  | Reply_only _, Replied (_, (Unreviewed | Misses))
  | Wiring _, Replied _ | Reply_only _, Proposed _ | (Wiring _ | Reply_only _), Failed -> false

let directory = "fixtures/patch_assistant_eval"

let read name =
  let path = Filename.concat directory name in
  let fail why = Alcotest.failf "%s: %s" path why in
  let doc = match Otoml_strings.parse (In_channel.with_open_bin path In_channel.input_all) with
    | Ok doc -> doc
    | Error reason -> fail reason
  in
  let request = Otoml.find doc Otoml.get_string ["request"] in
  let catalog = Otoml.find doc (Otoml.get_array Otoml.get_string) ["catalog"]
    |> List.map (fun addr -> match FC.parse_module_addr addr with
      | Ok parsed -> parsed
      | Error reason -> fail reason)
  in
  let expected =
    match List.sort String.compare (List.map fst (Otoml.get_table doc)) with
    | ["catalog"; "expected"; "request"] ->
        (match P.parse_toml ~id:"example" (Otoml.find doc Otoml.get_string ["expected"]) with
        | Ok patch -> Wiring patch
        | Error error -> fail (P.parse_error_to_string error))
    | ["catalog"; "reply_criterion"; "request"] ->
        let criterion = Otoml.find doc Otoml.get_string ["reply_criterion"] in
        if String.equal (String.trim criterion) "" then fail "no review criterion";
        Reply_only criterion
    | _ -> fail "expected one patch or a request for clarification"
  in
  { request; catalog; expected }

let check_case file () =
  let { request; catalog; expected } = read file in
  if String.equal (String.trim request) "" then Alcotest.fail "no request";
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

let () =
  let cases = Sys.readdir directory |> Array.to_list |> List.sort String.compare in
  if List.is_empty cases then Alcotest.fail "no assistant cases";
  Alcotest.run "patch assistant evaluation"
    ["requests", List.map (fun file -> Alcotest.test_case file `Quick (check_case file)) cases]
