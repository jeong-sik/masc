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
  Option.get (structured (State.answer run.worker Tools.host_requests (Some (`Assoc after))))

let listed ?after run = ok (Host.page_of_json ~after (listing ?after run))
let names ?after run = List.map Host.request_id (listed ?after run)

let questions run = match listed run with
  | [ Host.Ask { questions; _ } ] -> questions
  | _ -> Alcotest.fail "the host is not asked one question"

(* Whether the worker accepts it. [None]: the host has to bring it again. *)
let delivers run name result =
  let arguments : Yojson.Safe.t = `Assoc [ "request_id", string name; "result", `Assoc result ] in
  Option.map (fun answer -> ok (Host.accepted_of_json answer))
    (structured (State.answer run.worker Tools.host_result (Some arguments)))

(* What is shown to everybody, and rings a bell when it is new. *)
let rows run =
  let output = ok (Lane.output_of_json (Option.get (structured (observed run)))) in
  List.map (fun (row : Lane.row) -> row.lane_id ^ " " ^ row.id) output.rows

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
  let taken = List.map (fun (export : Tools.export) -> export.name, Argument_shape.schema export.takes) Tools.exports in
  List.iter (fun (name, schema) ->
      is name true (Result.is_ok (Masc.Lane_addon_action.validate_value_schema schema)))
    ((Operator.tool.name, Operator.tool.input_schema) :: taken)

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
  let run = two_drafts ~sw folder in
  ignore (shows run (ask [ 1; 2 ]) : told);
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
  let heard = call ~keeper:"sign-painter" run "design_read" [ "of", string "slow-bread" ] in
  is "whoever hears of it can read it" false heard.refused;
  has heard.text "제목은 작게요";
  ignore (shows run (ask [ 1; 2 ]) : told);
  let in_words = answered asked [ "which", Wrote "1번이 좋은데 색만 바꿔 주세요"; "why", Skipped; "words", Skipped ] in
  is "the same question can be asked again" true (delivers run (List.hd (names run)) in_words = Some true);
  texts "and words pick no draft"
    [ "the-owner words 1번이 좋은데 색만 바꿔 주세요"; "the-owner 2 colour 제목은 작게요" ] (state run);
  texts "each of them is a row"
    [ "design/drafts slow-bread/2"; "design/drafts slow-bread/1"; "design/to-choose slow-bread:2";
      "design/to-choose slow-bread:1"; "design/picks slow-bread:2:answer"; "design/picks slow-bread:1:answer" ] (rows run)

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
  let answer = match listed run with
    | Host.Ask { questions; _ } :: _ -> answered questions [ "which", chose "none"; "why", Skipped; "words", Skipped ]
    | _ -> Alcotest.fail "the first question is not listed" in
  is "and counts" true (delivers run (fst before) answer = Some true);
  texts "with the other one still open" [ "open"; "the-owner none " ] (state run);
  ignore (shows run (take_back 2) : told);
  is "the host closes a question" true (delivers run (after ^ ":withdraw") (ended "withdrawn") = Some true);
  texts "for the reason that was given" [ "withdrawn: 전화로 들었습니다"; "the-owner none " ] (state run)

let nobody_is_asked_in_vain ~sw folder =
  let run = start ~sw folder in
  is_refused "a design that is not there" run (ask [ 1 ]);
  ignore (does run "design_draw" first : told);
  is_refused "a draft that is not there" run (ask [ 1; 7 ]);
  is_refused "a round that is not there" run (take_back 1);
  is_refused "somebody who was not let in" ~keeper:"sign-painter" run (ask [ 1 ]);
  let mended = start ~sw folder in
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  holding "draw" mended;
  let answer = later ~sw (fun () -> call mended "design_show" (ask [ 1 ])) in
  pass mended.clock 20.;
  is "a draft without a picture" true (match answer () with Some told -> told.refused | None -> false);
  texts "nothing was asked" [] (names mended);
  answers mended.played (last mended.played).id (`Assoc []); settle ()

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_rounds" [
    "a tool", [ test "the host can check what it takes" the_host_can_check_what_tools_take ];
    "a round", [
      test "the host can ask it" the_host_can_ask_it;
      test "an answer counts once" an_answer_counts_once;
      test "a design has one open question" a_design_has_one_open_question;
      test "nobody is asked in vain" nobody_is_asked_in_vain ] ]
