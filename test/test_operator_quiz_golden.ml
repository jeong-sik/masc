(* Observations based on three logs of the Python worker at
   8b99be90f7c. Each fixtures/operator_quiz/<case>/ holds the
   log that worker wrote (operator-quiz/log.jsonl), the observation's
   inputs (input.json: zone, now, scopes and export) and Python's output
   (observation.json: json.dumps with ensure_ascii=False, compact
   separators and the keys in written order). Python 3.14.4 wrote them
   from addons/operator-quiz as of 8b99be90f7c.

   - export: the two-week Seoul history of the projection tests, observed
     for an export. Python did not write the artifact's mark [preserve]: it
     was added to the output by hand.
   - grading: New York. A multiple-choice key answered in another order, a
     skip, a failed grade with its detail, a void judgment, a dispute judged
     right and a second one whose grade waits, one question answered twice
     in one answer (judged, and not), an author refusal, an asked session,
     a refused ask, a superseded session and two scopes. For twice and
     twice-judged the two review responses were corrected to match the
     last answers graded from the log, as in the question rows.
     The log and question row use the worker's [multi] mode for [s01-ask/q1].
   - ties: UTC. Two sessions answering one item at one time, more missed
     topics than the scorecard lists with tied counts, sources posed twice
     and two quotes of one blob, a topic whose last item was judged void,
     and an item asked again later and judged void. *)

module Q = Operator_quiz
module Json = Addon_records.Json

let fixtures = "fixtures/operator_quiz"
let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)
let read_file path = In_channel.with_open_bin path In_channel.input_all

let dumps value =
  match Json.dumps ~sort_keys:false ~separators:Json.Compact ~allow_nan:false value with
  | Ok text -> text
  | Error problem -> Alcotest.fail (Json.describe problem)

let parse what text = match Json.of_string text with Ok value -> value | Error reason -> Alcotest.failf "%s: %s" what reason

let field what fields key =
  match List.assoc_opt key fields with Some value -> value | None -> Alcotest.failf "%s has no %s" what key

let text what = function `String text -> text | _ -> Alcotest.failf "%s is not a string" what

let scopes fields session_id =
  match List.assoc_opt session_id fields with
  | Some (`String name) -> Q.Parts.History_scope.of_string name
  | Some _ | None -> None

let export = function
  | `Null -> None
  | `Assoc fields ->
    let get key = text key (field "export" fields key) in
    Some { Q.Projection.id = get "id"; mime_type = get "mime_type"; data_base64 = get "data_base64" }
  | _ -> Alcotest.fail "export is neither null nor an object"

(* The first row whose text differs, to name it when the output does. *)
let first_difference expected actual =
  let rows value = match value with
    | `Assoc fields -> (match List.assoc_opt "rows" fields with Some (`List rows) -> rows | _ -> [])
    | _ -> [] in
  let rec go index = function
    | left :: more, right :: rest ->
      let left = dumps left and right = dumps right in
      if String.equal left right then go (index + 1) (more, rest)
      else Printf.sprintf "row %d\n  expected: %s\n  actual:   %s" index left right
    | [], [] -> "the rows are equal; the rest differs"
    | _, [] | [], _ -> Printf.sprintf "row %d: one output ends there" index in
  go 0 (rows expected, rows actual)

let observation_matches_fixture case () =
  let case = Filename.concat fixtures case in
  let input = match parse "input.json" (read_file (Filename.concat case "input.json")) with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "input.json is not an object" in
  let zone = match Iana_zone.load (text "zone" (field "input" input "zone")) with
    | Ok zone -> zone
    | Error reason -> Alcotest.fail reason in
  let now = match field "input" input "now" with
    | `Float now -> now
    | `Int now -> Float.of_int now
    | _ -> Alcotest.fail "now is not a number" in
  let scope_fields = match field "input" input "scopes" with `Assoc fields -> fields | _ -> Alcotest.fail "scopes" in
  let log = Q.Log.create case in
  let events = ok "read" (Q.Log.read log) in
  (* Written again, the events are the bytes Python wrote. *)
  let state = Filename.temp_dir "operator-quiz-golden" "" in
  let written = Fun.protect ~finally:(fun () -> Fs_compat.remove_tree state) (fun () ->
      let again = Q.Log.create state in
      ok "append" (Q.Log.append again events);
      read_file (Q.Log.path again)) in
  Alcotest.(check bool) "the log is written again byte for byte" true (String.equal written (read_file (Q.Log.path log)));
  let sessions = ok "fold" (Q.Session.fold events) in
  let output =
    ok "observation"
      (Q.Projection.observation ~scopes:(scopes scope_fields) ~zone ~now ?export:(export (field "input" input "export"))
         sessions) in
  let actual = dumps (Q.Projection.output_to_json output) ^ "\n" in
  let expected = read_file (Filename.concat case "observation.json") in
  if not (String.equal actual expected) then
    Alcotest.failf "observation differs from the fixture: %s"
      (first_difference (parse "observation.json" expected) (parse "the observation" actual))

let () =
  Alcotest.run "operator_quiz_golden"
    [ "observation",
      List.map (fun case -> Alcotest.test_case case `Quick (observation_matches_fixture case)) [ "export"; "grading"; "ties" ] ]
