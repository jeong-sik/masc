(* masc.design_studio_worker, what it asks a person through the host. The host
   reads the questions and checks the answers here with its own code: a question
   is asked in the same words after a restart, an answer is on the disk before it
   is accepted, the first one stays, and so do the pictures that the person saw. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Ask = Masc.Keeper_ask
module Host = Masc.Lane_addon_host_request
module Lane = Masc.Lane_addon_types

let texts = Alcotest.(check (list string))
let is what expected found = Alcotest.(check bool) what expected found

(* -- What a Keeper calls. -- *)

let shows run arguments = does run "design_show" arguments
let take_back round = show [ "withdraw", `Int round; "because", string "전화로 들었습니다" ]
let is_refused what ?keeper run arguments = is what true (call ?keeper run "design_show" arguments).refused

(* -- What the host calls. -- *)

let listing ?after run =
  let after = Option.to_list (Option.map (fun name -> "after", string name) after) in
  Option.get (structured (State.answer run.worker Ports.host_requests (Some (`Assoc after))))

let listed ?after run = ok (Host.page_of_json ~after (listing ?after run))
let names ?after run = List.map Host.request_id (listed ?after run)

let questions run = match listed run with
  | [ Host.Ask { questions; _ } ] -> questions
  | _ -> Alcotest.fail "the host is not asked one question"

(* Whether the worker accepts it. [None]: the host has to bring it again. *)
let delivers run name result =
  let arguments : Yojson.Safe.t = `Assoc [ "request_id", string name; "result", `Assoc result ] in
  Option.map (fun answer -> ok (Host.accepted_of_json answer))
    (structured (State.answer run.worker Ports.host_result (Some arguments)))

(* What is shown to everybody. *)
let shown run : Lane.output = ok (Lane.output_of_json (Option.get (structured (observed run))))
let rows run = List.map (fun (row : Lane.row) -> row.lane_id ^ " " ^ row.id) (shown run).rows

let chose id = Ask.Chose { choice_ids = [ id ] }

(* As the host hands on what somebody answered. *)
let answered questions submissions = match Ask.parse_question_answers ~questions ~submissions with
  | Error _ -> Alcotest.fail "the host does not take this answer"
  | Ok answers ->
    [ "status", string "answered"; "answers", `List (List.map Ask.answer_to_json answers); "answered_at", `Float 7.;
      "responder", Ask.responder_to_json { surface = Masc.Surface_ref.Dashboard { session_id = None };
                                           actor_id = Some "the-owner"; display_name = None } ]

let ended status = [ "status", string status ]

(* -- What became of the rounds, the newest first. -- *)

let rounds run = ok (Store.read run.kit.store (fun db -> Rounds.newest db ~most:10))

let stands (round : Rounds.t) = match round.state with
  | Rounds.Open -> "open"
  | Taken_back why -> "taken back: " ^ why
  | Ended (Withdrawn why) -> "withdrawn: " ^ why
  | Ended (Reached_nobody why) -> "reached nobody: " ^ why
  | Ended (Answered { said; because; words; who; at = _ }) ->
    String.concat " " (
      Option.value who ~default:"nobody"
      :: (match said with
          | This n -> string_of_int n
          | Alike -> "alike"
          | None_of_them -> "none"
          | In_words -> "words")
      :: List.map Foundation.facet_text because @ [ words ])

let state run = List.map stands (rounds run)

(* -- The tests. -- *)

(* It checks every call before the worker sees it, and lets no worker in whose
   schemas it cannot read. *)
let the_host_can_check_what_tools_take ~sw:_ (_ : string) =
  let taken = List.map (fun (export : Exports.t) -> export.name, Argument_shape.schema export.takes) Exports.all in
  List.iter (fun (name, schema) ->
      is name true (Result.is_ok (Masc.Lane_addon_action.validate_value_schema schema)))
    ((Operator.tool.name, Operator.tool.input_schema) :: taken)

let stored_file_marker_validation () =
  let marker = Lane_addon_call_context.stored_file_marker in
  let valid_mark = Lane_addon_call_context.stored_file_mark ~max_bytes:1024 in
  let obj_schema properties =
    `Assoc
      [ "type", `String "object"
      ; "additionalProperties", `Bool false
      ; "properties", `Assoc properties
      ]
  in
  let valid_prop = `Assoc [ "type", `String "string"; valid_mark ] in
  let top_level_valid = obj_schema [ "artifact", valid_prop ] in
  let nested_valid =
    obj_schema
      [ "pictures", `Assoc [ "type", `String "array"; "items", obj_schema [ "artifact", valid_prop ] ] ]
  in
  is "valid top-level stored-file marker" true
    (Result.is_ok (Masc.Lane_addon_action.validate_value_schema top_level_valid));
  is "valid nested stored-file marker" true
    (Result.is_ok (Masc.Lane_addon_action.validate_value_schema nested_valid));
  is "value validation accepts string under stored-file marker" true
    (Result.is_ok
       (Masc.Lane_addon_action.validate_value ~schema:top_level_valid ~name:"design_import"
          (`Assoc [ "artifact", `String "abc" ])));
  is "value validation rejects non-string under stored-file marker" true
    (Result.is_error
       (Masc.Lane_addon_action.validate_value ~schema:top_level_valid ~name:"design_import"
          (`Assoc [ "artifact", `Int 1 ])));
  List.iter
    (fun (label, schema) ->
      is label true (Result.is_error (Masc.Lane_addon_action.validate_value_schema schema)))
    [ "boolean marker value", obj_schema [ "artifact", `Assoc [ "type", `String "string"; marker, `Bool true ] ]
    ; "integer marker value", obj_schema [ "artifact", `Assoc [ "type", `String "string"; marker, `Int 1 ] ]
    ; "zero max_bytes", obj_schema [ "artifact", `Assoc [ "type", `String "string"; marker, `Assoc [ "max_bytes", `Int 0 ] ] ]
    ; "above max_served_bytes",
      obj_schema
        [ "artifact", `Assoc [ "type", `String "string"; marker, `Assoc [ "max_bytes", `Int (Tool_blob_store.max_served_bytes + 1) ] ] ]
    ; "extra marker field",
      obj_schema
        [ "artifact", `Assoc [ "type", `String "string"; marker, `Assoc [ "max_bytes", `Int 1; "extra", `Bool true ] ] ]
    ; "marker on non-string", obj_schema [ "artifact", `Assoc [ "type", `String "integer"; valid_mark ] ]
    ; "marker inside oneOf",
      obj_schema
        [ "artifact", `Assoc [ "type", `String "string"; "oneOf", `List [ valid_prop ] ] ]
    ; "marker inside object under oneOf",
      obj_schema
        [ "artifact", `Assoc [ "type", `String "object"; "oneOf", `List [ obj_schema [ "file", valid_prop ] ] ] ]
    ; "marker at root", valid_prop
    ];
  let req_obj properties =
    `Assoc
      [ "type", `String "object"
      ; "additionalProperties", `Bool false
      ; "required", `List (List.map (fun (k, _) -> `String k) properties)
      ; "properties", `Assoc properties
      ]
  in
  let action_envelope =
    req_obj
      [ "context", req_obj [ "instance_id", `Assoc [ "type", `String "string" ]; "incarnation", `Assoc [ "type", `String "string" ] ]
      ; "request_id", `Assoc [ "type", `String "string" ]
      ; "action", req_obj [ "artifact", valid_prop ]
      ]
  in
  is "marker rejected in closed action envelope" true
    (Result.is_error (Masc.Lane_addon_action.validate_schema action_envelope))

let the_host_can_ask_it ~sw folder =
  let run = two_drafts ~sw folder in
  let told = shows run (ask [ 1; 2 ]) in
  texts "a picture of each" [ "glance of <h1>느린빵</h1> at 390"; "glance of <h1>바쁜빵</h1> at 390" ] told.pictures;
  let choices = List.map (fun (question : Ask.question) ->
      String.concat " " (List.map (fun (choice : Ask.choice) -> choice.choice_id) question.choices)) (questions run) in
  texts "the drafts as they lie, and in what they differ"
    [ "slow-bread/2 slow-bread/1 alike none"; "colour"; "" ] choices;
  let before = listing run in
  is "the same words after a restart" true (before = listing (start ~sw folder));
  texts "and an end of the pages" [] (names run ~after:(List.hd (names run)));
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  let shown = List.concat_map snd (List.hd (rounds run)).shown in
  texts "the pictures stay without the drawings" [ "picture of <h1>느린빵</h1> at 390"; "picture of <h1>느린빵</h1> at 1440" ]
    (List.map (fun (shot : Rounds.shot) -> ok (Bytes.get run.kit.kept shot.picture)) (List.take 2 shown))

let an_answer_counts_once ~sw folder =
  let run = two_drafts ~sw folder and asks_about_the_build = ask ~decides:"build" [ 1; 2 ] in
  ignore (shows run asks_about_the_build : told);
  let name = List.hd (names run) and asked = questions run in
  is "a word that this worker does not know is brought again" true (delivers run name (ended "postponed") = None);
  texts "and ends nothing" [ "open" ] (state run);
  let first = answered asked [ "which", chose "slow-bread/2"; "why", chose "colour"; "words", Wrote "제목은 작게요" ] in
  is "it is accepted" true (delivers run name first = Some true);
  texts "and on the disk" [ "the-owner 2 colour 제목은 작게요" ] (state (start ~sw folder));
  let second = answered asked [ "which", chose "alike"; "why", Skipped; "words", Skipped ] in
  is "nobody waits for another one" true (delivers run name second = Some false);
  texts "the first one stays" [ "the-owner 2 colour 제목은 작게요" ] (state run);
  texts "and nothing is asked any more" [] (names run);
  is_refused "it is not taken back" run (take_back 1);
  (* The words of a cable name neither the design nor the draft. *)
  List.iter (fun arguments ->
      let heard = call ~keeper:"sign-painter" run "design_read" arguments in
      is "whoever hears of it can read it" false heard.refused;
      List.iter (has heard.text) [ "slow-bread/2"; "build"; "제목은 작게요" ];
      is "and it is told no account" false (String_util.contains_substring heard.text "the-owner"))
    [ []; [ "what", string "answers" ]; [ "of", string "slow-bread" ] ];
  ignore (shows run asks_about_the_build : told);
  let in_words = answered asked [ "which", Wrote "1번이 좋은데 색만 바꿔 주세요"; "why", Skipped; "words", Skipped ] in
  is "the same question can be asked again" true (delivers run (List.hd (names run)) in_words = Some true);
  texts "and words pick no draft"
    [ "the-owner words 1번이 좋은데 색만 바꿔 주세요"; "the-owner 2 colour 제목은 작게요" ] (state run);
  ignore (does run "design_release" [ "draft", string "slow-bread/2" ] : told);
  texts "a bell rings for each question, for an answer that takes a draft, and for a release"
    [ "design/drafts slow-bread/2"; "design/drafts slow-bread/1"; "design/to-choose slow-bread:2";
      "design/to-choose slow-bread:1"; "design/picks slow-bread:1:answer"; "design/releases slow-bread@1.0.0" ] (rows run)

(* Whoever drew them would only guess at what was wrong. *)
let a_no_without_a_reason_says_so ~sw folder =
  let run = two_drafts ~sw folder in
  let lines () =
    String.split_on_char '\n' (does run "design_read" [ "of", string "slow-bread"; "what", string "answers" ]).text in
  let told_after submissions =
    let before = lines () in
    ignore (shows run (ask [ 1; 2 ]) : told);
    let answer = answered (questions run) (("which", chose "none") :: submissions) in
    is "it is accepted" true (delivers run (List.hd (names run)) answer = Some true);
    let after = lines () in
    (* Under the title, the newest round stands first. *)
    List.take (List.length after - List.length before) (List.tl after) in
  let for_a_facet = told_after [ "why", chose "colour"; "words", Skipped ] in
  let in_words = told_after [ "why", Skipped; "words", Wrote "둘 다 어두워요" ] in
  let alone = told_after [ "why", Skipped; "words", Skipped ] in
  let last lines = String.trim (List.nth lines (List.length lines - 1)) in
  texts "their words are the end of it" [ "둘 다 어두워요" ] [ last in_words ];
  Alcotest.(check int) "without a reason there is a line more" (List.length for_a_facet + 1) (List.length alone)

let a_design_has_one_open_question ~sw folder =
  let run = two_drafts ~sw folder in
  List.iter (fun asked -> ignore (shows run asked : told)) [ ask [ 1; 2 ]; ask [ 2; 1 ]; ask [ 2 ] ];
  texts "the same one is not asked twice, and another one takes its place" [ "open"; "taken back: 새 물음으로 바꿨습니다." ]
    (state run);
  let before, after = match names run with
    | [ first; back; second ] -> (first, back), second
    | _ -> Alcotest.fail "the host hears of three things" in
  is "an answer that came first" true (delivers run (snd before) (ended "already_answered") = Some true);
  texts "is waited for" [ "open"; "taken back: 새 물음으로 바꿨습니다." ] (state run);
  (* The host stops at a request that it finds again right after it has settled it. *)
  texts "and the host does not hear of the withdrawal again" [ fst before; after ] (names run);
  let answer = match listed run with
    | Host.Ask { questions; _ } :: _ -> answered questions [ "which", chose "none"; "why", Skipped; "words", Skipped ]
    | _ -> Alcotest.fail "the first question is not listed" in
  is "and counts" true (delivers run (fst before) answer = Some true);
  texts "with the other one still open" [ "open"; "the-owner none " ] (state run);
  ignore (shows run (take_back 2) : told);
  is "the host closes a question" true (delivers run (after ^ ":withdraw") (ended "withdrawn") = Some true);
  texts "for the reason that was given" [ "withdrawn: 전화로 들었습니다"; "the-owner none " ] (state run)

(* Whatever these leave out or say twice, the question that waits is none the worse for it. *)
let a_call_asks_or_takes_back ~sw folder =
  let run = two_drafts ~sw folder in
  ignore (shows run (ask [ 1; 2 ]) : told);
  let because letters = "because", string (String.concat "" (List.init letters (Fun.const "빵"))) in
  is_refused "a question and a withdrawal" run (("withdraw", `Int 1) :: ask [ 1 ]);
  is_refused "a withdrawal without a reason" run (show [ "withdraw", `Int 1 ]);
  is_refused "a reason for nothing" run (show [ because 1 ]);
  is_refused "a reason that is longer than a question" run (because 201 :: ask [ 1 ]);
  texts "it still waits" [ "open" ] (state run);
  ignore (shows run (because 200 :: ask [ 1; 2 ]) : told);
  texts "for another reason it is another question" [ "open"; "taken back: 새 물음으로 바꿨습니다." ] (state run)

let a_question_can_reach_nobody ~sw folder =
  let run = two_drafts ~sw folder in
  ignore (shows run (ask [ 1; 2 ]) : told);
  let why = "a manual Attach has no installation to ask from" in
  is "the host asks nobody" true
    (delivers run (List.hd (names run)) (("reason", string why) :: ended "not_allowed") = Some true);
  texts "that is no answer and no withdrawal" [ "reached nobody: " ^ why ] (state (start ~sw folder));
  is "nobody chose anything" false (List.exists (String.starts_with ~prefix:"design/picks") (rows run));
  List.iter (fun (tool, arguments) -> has (does run tool arguments).text why)
    [ "design_read", [ "of", string "slow-bread" ]; "design_show", take_back 1; "design_show", ask [ 1; 2 ] ];
  texts "and it can be asked again" [ "open"; "reached nobody: " ^ why ] (state run)

(* Goes on from one answer to the next, as each of them says. *)
let rec read_on run arguments =
  let { text; _ } = does run "design_read" arguments in
  let goes_on line = match String_util.find_substring line "design_read {\"from\"" with
    | None -> None
    | Some at ->
      (match Yojson.Safe.from_string (String.sub line (at + 12) (String.length line - at - 12)) with
       | `Assoc further -> Some further
       | _ -> Alcotest.fail "this is no call") in
  match List.find_map goes_on (String.split_on_char '\n' text) with
  | None -> [ text ]
  | Some further -> text :: read_on run further

(* What people said stands above them, and it can be long. *)
let a_long_list_loses_no_design ~sw folder =
  let run = two_drafts ~sw folder in
  ignore (shows run (ask [ 1 ]) : told);
  let long = String.concat "\n" (List.init 260 (Printf.sprintf "%d번째 줄은 조금 더 크게요")) in
  let answer = answered (questions run) [ "which", chose "slow-bread/1"; "words", Wrote long ] in
  is "somebody has much to say" true (delivers run (List.hd (names run)) answer = Some true);
  let designs = List.init 25 (Printf.sprintf "bread-%d-of-a-long-row-of-breads") in
  List.iter (fun design ->
      ignore (does run "design_draw" (("design", string design) :: List.remove_assoc "design" first) : told)) designs;
  let read = read_on run [] in
  is "it takes more than one answer" true (List.compare_length_with read 1 > 0);
  List.iter (fun design ->
      is design true (List.exists (fun text -> String_util.contains_substring text (design ^ ",")) read)) designs

(* The host observes a worker that asks people after each of its calls, also
   after a reading, and rings for the outputs whose rows are not as they were. *)
let a_reading_rings_no_bell ~sw folder =
  let run = two_drafts ~sw folder in
  let rings (tool, arguments) =
    let committed = (shown run).rows in
    ignore (does run tool arguments : told);
    Lane.changed_outputs ~instance_id:"" [ "all", Lane.All_lanes ] ~committed ~next:(shown run).rows <> [] in
  is "a question does" true (rings ("design_show", ask [ 1; 2 ]));
  List.iter (fun (tool, arguments) -> is tool false (rings (tool, arguments))) [
    "design_read", []; "design_read", [ "of", string "slow-bread" ]; "design_read", [ "of", string "slow-bread/2" ];
    "design_look", [ "of", `List [ string "slow-bread/1"; string "slow-bread/2" ] ] ]

let nobody_is_asked_in_vain ~sw folder =
  let run = start ~sw folder in
  is_refused "a design that is not there" run (ask [ 1 ]);
  ignore (does run "design_draw" first : told);
  is_refused "a draft that is not there" run (ask [ 1; 7 ]);
  is_refused "a question that does not say what it decides" run (List.remove_assoc "decides" (ask [ 1 ]));
  is_refused "a word that nobody knows" run (ask ~decides:"direction" [ 1 ]);
  is_refused "a round that is not there" run (take_back 1);
  is_refused "somebody who was not let in" ~keeper:"sign-painter" run (ask [ 1 ]);
  let mended = start ~sw folder in
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  holding "draw" mended;
  let told = as_long_as_it_waits ~sw mended "design_show" (ask [ 1 ]) in
  is "a draft without a picture" true told.refused;
  texts "nothing was asked" [] (names mended);
  answers mended.played (last mended.played).id (`Assoc []); settle ()

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_rounds" [
    "a tool", [
      test "the host can check what it takes" the_host_can_check_what_tools_take;
      Alcotest.test_case "stored-file marker validation" `Quick stored_file_marker_validation ];
    "a round", [
      test "the host can ask it" the_host_can_ask_it;
      test "an answer counts once" an_answer_counts_once;
      test "a no without a reason says so" a_no_without_a_reason_says_so;
      test "a design has one open question" a_design_has_one_open_question;
      test "a call asks or takes back" a_call_asks_or_takes_back;
      test "a question can reach nobody" a_question_can_reach_nobody;
      test "a long list loses no design" a_long_list_loses_no_design;
      test "a reading rings no bell" a_reading_rings_no_bell;
      test "nobody is asked in vain" nobody_is_asked_in_vain ] ]
