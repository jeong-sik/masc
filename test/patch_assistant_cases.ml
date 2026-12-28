(** One fixed catalog per conversation. No deployed configuration and no reading
    a target from the wording of a plan or its expected answer. *)

module P = Patchbay_toml
module FC = Patchbay_first_class
module Changes = Patchbay_cable_changes

type suite = Single | Edits
type expected = Wiring of P.patch_doc | Reply_only of string
type turn = { request : string; expected : expected }
type case = {
  suite : suite;
  initial : P.patch_doc;
  catalog : FC.module_addr list;
  schedule_targets : (string * string) list;
  silent_outputs : FC.out_jack list;
  turns : turn list;
}

(* The person scoring an actual transcript judges the case's criterion.
   Neither the assistant nor punctuation in its prose supplies this fact. *)
type review = Unreviewed | Addresses of string | Misses
type answer = Proposed of P.patch_doc | Replied of string * review | Failed

let correct expected answer =
  match expected, answer with
  | Wiring wanted, Proposed candidate ->
      candidate.enabled = wanted.enabled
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

type problem =
  | Wrong_answer
  | Needs_review of string
  | Failed_turn
  | Missing_turn
  | Extra_turn
  | Activation_blocked of string

let problems ?review case answers =
  let check index {request; expected} answer =
    let verdict answer = if correct expected answer then None else Some Wrong_answer in
    match answer with
    | Failed -> Some Failed_turn
    | Proposed patch ->
        (match case.suite with
         | Single -> verdict answer
         | Edits when {patch with cables = []} = {case.initial with cables = []} -> verdict answer
         | Edits -> Some Wrong_answer)
    | Replied (reply, decision) ->
        match expected, decision with
        | Reply_only criterion, Unreviewed when String.trim reply <> "" ->
            let decision = match review with
              | None -> Unreviewed
              | Some ask -> ask ~index ~request ~reply ~criterion
            in
            (match decision with
             | Unreviewed -> Some (Needs_review criterion)
             | Addresses _ | Misses -> verdict (Replied (reply, decision)))
        | (Wiring _ | Reply_only _), (Unreviewed | Addresses _ | Misses) -> verdict answer
  in
  let rec compare index turns answers =
    match turns, answers with
    | [], [] -> []
    | [], _ :: _ -> [index, Extra_turn]
    | _ :: _, [] -> [index, Missing_turn]
    | turn :: rest, answer :: tail ->
        let issue = check index turn answer in
        let later = compare (index + 1) rest tail in
        match issue with
        | None -> later
        | Some problem -> (index, problem) :: later
  in
  compare 1 case.turns answers

(* Both the test alias and dune exec must see the same declared cases. *)
let directory suite =
  let folder = match suite with Single -> "patch_assistant_eval" | Edits -> "patch_assistant_edits" in
  let fixtures = match Sys.getenv_opt "DUNE_SOURCEROOT" with
    | Some root -> Filename.concat root "test/fixtures"
    | None -> Filename.concat (Filename.dirname Sys.executable_name) "fixtures"
  in
  Filename.concat fixtures folder

let names suite =
  let cases = Sys.readdir (directory suite) |> Array.to_list |> List.sort String.compare in
  if List.is_empty cases then Alcotest.fail "no assistant cases";
  cases

let read ?owner suite name =
  let path = Filename.concat (directory suite) name in
  let fail why = Alcotest.failf "%s: %s" path why in
  let parse text =
    let candidate = match P.parse_toml ~id:"example" text with
      | Ok patch -> patch
      | Error error -> fail (P.parse_error_to_string error)
    in
    match owner with
    | None -> candidate
    | Some person ->
        (* Prepare the reference as a new personal fixture. Never apply
           this to a submission: a dropped or changed owner must fail. *)
        let receiver _ = fail "these cases have no connector ownership registry" in
        match P.authorize_write ~receiver ~caller:(P.Person person) ~existing:None ~candidate with
        | Ok patch -> patch
        | Error error -> fail (P.auth_error_to_string error)
  in
  let doc = match Otoml_strings.parse (In_channel.with_open_bin path In_channel.input_all) with
    | Ok doc -> doc
    | Error reason -> fail reason
  in
  let catalog = Otoml.find doc (Otoml.get_array Otoml.get_string) ["catalog"]
    |> List.map (fun addr -> match FC.parse_module_addr addr with
      | Ok parsed -> parsed
      | Error reason -> fail reason)
  in
  let fields = Otoml.get_table doc in
  let offered address =
    if not (List.exists (FC.equal_module_addr address) catalog) then
      fail ("undeclared module " ^ FC.module_addr_to_string address)
  in
  let optional key decode =
    if List.mem_assoc key fields then Otoml.find doc decode [key] else []
  in
  let schedule_targets = optional "schedule_targets" Otoml.get_table
    |> List.map (fun (id, value) ->
      let keeper = Otoml.get_string value in
      offered (FC.Mod_schedule id);
      offered (FC.Mod_keeper keeper);
      id, keeper)
  in
  let silent_outputs = optional "silent_outputs" (Otoml.get_array Otoml.get_string)
    |> List.map (fun address -> match FC.parse_out_jack address with
      | Ok jack -> offered jack.owner; jack
      | Error reason -> fail reason)
  in
  let required = List.remove_assoc "silent_outputs" (List.remove_assoc "schedule_targets" fields) in
  let keys fields = List.sort String.compare (List.map fst fields) in
  let nonempty row key =
    let text = Otoml.find row Otoml.get_string [key] in
    if String.trim text = "" then fail ("empty " ^ key);
    text
  in
  let turn wiring row fields =
    let request = nonempty row "request" in
    let expected = match keys fields with
      | ["expected"; "request"] -> Wiring (wiring row)
      | ["reply_criterion"; "request"] -> Reply_only (nonempty row "reply_criterion")
      | _ -> fail "expected one patch or a request for clarification"
    in
    { request; expected }
  in
  let initial, turns = match suite with
    | Single ->
        let initial = parse "[patch]\nname = \"Example\"\nenabled = false\n" in
        let wiring row =
          let patch = parse (nonempty row "expected") in
          if patch.enabled then fail "a new draft must be disabled";
          patch
        in
        initial, [turn wiring doc (List.remove_assoc "catalog" required)]
    | Edits ->
        if keys required <> ["catalog"; "initial"; "routes"; "turns"] then
          fail "expected an initial selection, reference routes and turns";
        (* These names are local to the fixture. Only the selected cables
           enter a draft. The model never sees the bank of possible edits. *)
        let routes = parse (nonempty doc "routes") in
        let select row key =
          let ids = Otoml.find row (Otoml.get_array Otoml.get_string) [key] in
          let cables = List.filter (fun (c : Patchbay_signal.cable) -> List.mem c.id ids) routes.cables in
          if List.length ids <> List.length cables then fail ("unknown or repeated cable in " ^ key);
          {routes with cables}
        in
        let initial = select doc "initial" in
        if List.is_empty initial.cables then fail "an edit must start with a connected patch";
        let turns = Otoml.find doc (Otoml.get_array Fun.id) ["turns"]
          |> List.map (fun row -> turn (fun item -> select item "expected") row (Otoml.get_table row))
        in
        (match turns with
         | [] | [_] -> fail "an edit needs a follow-up"
         | _ :: _ :: _ -> initial, turns)
  in
  { suite; initial; catalog; schedule_targets; silent_outputs; turns }

let inputs case : Yojson.Safe.t =
  let strings f rows = `List (List.map (fun row -> `String (f row)) rows) in
  `Assoc [
    "catalog", strings FC.module_addr_to_string case.catalog;
    "schedule_targets", `Assoc (List.map (fun (id, name) -> id, `String name) case.schedule_targets);
    "silent_outputs", strings FC.out_jack_to_string case.silent_outputs;
    "initial", `String (P.to_toml_string case.initial);
    "requests", strings (fun turn -> turn.request) case.turns
  ]

let score_recording ?review case (raw : Yojson.Safe.t) =
  let open Result.Syntax in
  let field name row = List.filter_map (fun (key, value) ->
      if String.equal name key then Some value else None) row in
  let response index pending result =
    let invalid () = Error (Printf.sprintf "turn %d: invalid response" index) in
    match field "kind" result, field "toml" result,
          field "message" result, field "activation_blocked" result with
    | [`String "proposed"], [`String toml], [], [activation] ->
        let* draft = P.parse_toml ~id:case.initial.id toml
          |> Result.map_error (fun err ->
               Printf.sprintf "turn %d: %s" index (P.parse_error_to_string err))
        in
        (* A net undo has its own response and leaves no preview to apply. *)
        if Changes.is_empty (Changes.between ~before:case.initial.cables ~after:draft.cables)
        then invalid ()
        else
          (match activation with
           | `Null -> Ok (Proposed draft, true, None)
           | `String why when not draft.enabled && String.trim why <> "" ->
               Ok (Proposed draft, true, Some (Activation_blocked why))
           | _ -> invalid ())
    | [`String "reply"], [], [`String text], [] ->
        Ok (Replied (text, Unreviewed), pending, None)
    | [`String "restored"], [], [`String text], [] when pending && String.trim text <> "" ->
        Ok (Proposed case.initial, false, None)
    | [`String "failed"], [], [], [] -> Ok (Failed, pending, None)
    | _ -> invalid ()
  in
  (* Bind even a recorded failure to the exact request and position. *)
  let decode index pending turn = function
    | `Assoc row ->
        (match field "request" row, field "response" row with
         | [`String request], [`Assoc result] when String.equal request turn.request ->
             response index pending result
         | _ -> Error (Printf.sprintf "turn %d: expected this request and its response" index))
    | _ -> Error (Printf.sprintf "turn %d: expected an object" index)
  in
  let rec collect index pending answers blocks turns rows =
    match turns, rows with
    | _, [] ->
        let issues = problems ?review case (List.rev answers) in
        Ok (List.merge (fun (a, _) (b, _) -> Int.compare a b) issues (List.rev blocks))
    | [], _ :: _ -> Error (Printf.sprintf "turn %d: extra response" index)
    | turn :: rest, row :: tail ->
        let* answer, pending, block = decode index pending turn row in
        let blocks = match block with None -> blocks | Some issue -> (index, issue) :: blocks in
        collect (index + 1) pending (answer :: answers) blocks rest tail
  in
  match raw with
  | `List rows -> collect 1 false [] [] case.turns rows
  | _ -> Error "expected an array of recorded turns"
