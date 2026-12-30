(* masc.design_studio_worker, what a person changes in a draft by hand. The
   engine writes the texts and measures. Here it is what the engine is asked,
   and what the worker keeps of its answers. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Board = Design_studio_board_shapes
module Call = Lane_addon_call_context

let check = Alcotest.(check string)
let numbers = Alcotest.(check (list int))
let is what expected found = Alcotest.(check bool) what expected found

(* The title is wider at 390, all titles have another colour on wide screens, and one goes behind the bread. *)
let gives mark frame given more : Yojson.Safe.t =
  `Assoc ([ "kind", string "give"; "mark", string mark; "frame", string frame; "given", given ] @ more)
let wider : Yojson.Safe.t = `Assoc [ "width", `Float 240.5 ]
let darker : Yojson.Safe.t = `Assoc [ "ink", string "#222222" ]
let wide_screens : Yojson.Safe.t = `Assoc [ "from", `Int 1440 ]
let changes : Yojson.Safe.t = `List [
    gives "e1" "390" wider [ "every", `Bool false ];
    gives "e1" "1440" darker [ "every", `Bool true; "only", wide_screens ];
    `Assoc [ "kind", string "move"; "mark", string "e1"; "where", string "after"; "of", string "e2/e3" ] ]

let operates run kind more = operates run (action kind (show more))
let tries ?(frame = "390") ?(draft = 1) ?(changes = changes) run =
  operates run "hand_preview" [ "draft", `Int draft; "changes", changes; "frame", string frame ]
let keeps ?(draft = 1) run =
  operates run "hand_apply" [ "draft", `Int draft; "changes", changes; "note", string "제목을 넓게" ]

let by_hand = "<h1 data-by-hand=\"1\">느린빵</h1>"
let changed ?(sheet = by_hand) () = Answers (`Assoc [
    "sheet", string sheet; "parts", `List []; "marks", `List [ `List [ string "e1"; string "e2" ] ];
    "edited", `List [ string "<style>"; string "e2" ] ])

(* What the engine says to a trial and to an edit. *)
let plays ?(trial = Answers (get "hand_preview" Board.example)) ?(edit = changed ()) run =
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> match asked.ask with "try" -> trial | "edit" -> edit | _ -> knows asked)

let asked run ask = List.filter (fun asked -> String.equal asked.ask ask) run.played.heard
let the_last run ask = (List.hd (asked run ask)).question
let of_the_draft what frame = Bytes.name (Printf.sprintf "%s of %s at %s" what page frame)

let a_person_tries_and_keeps ~sw folder =
  let run = two_drafts ~sw folder in
  plays run;
  let drafts_before = drafts run in
  let status, result, does_ = tries run ~frame:"1440" in
  check "tried" "confirmed" status;
  is "as the engine measured it" true (result = get "hand_preview" Board.example);
  is "nothing is written" true (does_ = Some Call.Reads_only && drafts run = drafts_before);
  let question = the_last run "try" in
  check "at the frame that is shown" "1440" (text_of (get "frame" question));
  check "with what was measured there" (of_the_draft "facts" "1440") (text_of (get "facts" question));
  (* Each speaks of the drawing that the person had before them then. *)
  let told = `List [
      `Assoc [ "give", wider; "of", string "e1"; "facts", string (of_the_draft "facts" "390") ];
      `Assoc [ "give", darker; "of", string "e1"; "facts", string (of_the_draft "facts" "1440"); "every", `Bool true;
               "only", wide_screens ];
      `Assoc [ "move", string "e1"; "where", string "after"; "of", string "e2/e3" ] ] in
  is "what is tried" true (get "edits" question = told);

  let status, result, does_ = keeps run in
  check "kept" "confirmed" status;
  is "a write" true (does_ = Some Call.May_change);
  is "it is drawn" true (result = `Assoc [ "draft", `Int 3; "from", `Int 1; "state", string "drawn" ]);
  is "what was tried is what is kept" true (get "edits" (the_last run "edit") = told);
  let draft = List.hd (drafts run) in
  check "by the operator" "operator" draft.who;
  check "with a word" "제목을 넓게" draft.note;
  check "as the engine wrote it" by_hand (ok (Bytes.get run.kit.kept (ok (Words.get run.kit.kept draft.words)).sheet));
  let change = Option.get (ok (Store.read run.kit.store (fun db -> Drafts.change db ~design:"slow-bread" 3))) in
  is "whoever compares the two knows which element is which, and what was meant" true
    (change = { Drafts.marks = Some [ "e1", "e2" ]; edited = [ "<style>"; "e2" ]; stayed = [] });
  is "the others stay" true (List.tl (drafts run) = drafts_before);
  ignore (keeps run : string * Yojson.Safe.t * Call.observation_effect option);
  numbers "sent twice, it is there once" [ 3; 2; 1 ] (kept run)

(* What an older engine wrote down does not say how a thing takes its room. *)
let an_older_drawing_is_made_anew ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let run = start ~sw folder in
  run.played.engine <- "engine-2";
  plays run;
  let tried () = let status, _, _ = tries run in check "tried" "confirmed" status in
  let draws () = List.length (asked run "draw") in
  tried ();
  Alcotest.(check int) "by the engine that is asked now" 1 (draws ());
  tried ();
  Alcotest.(check int) "once" 1 (draws ())

let what_cannot_be_done_changes_nothing ~sw folder =
  let refuses ?(asks = []) ?trial ?edit what expected call =
    let run = start ~sw folder in
    plays run ?trial ?edit;
    let status, result, does_ = call run in
    check what "failed_before_effect" status;
    check what expected (text_of (get "code" result));
    is what true (does_ = Some Call.Reads_only);
    Alcotest.(check (list string)) what asks (List.rev_map (fun asked -> asked.ask) run.played.heard);
    numbers what [ 2; 1 ] (kept run) in
  ignore (two_drafts ~sw folder : run);
  let no = Refuses "not_applied" in
  refuses "no such draft" "missing" (tries ~draft:9);
  refuses "not drawn at this frame" "missing" (tries ~frame:"800");
  refuses "a change at a frame that is not there" "missing"
    (tries ~changes:(`List [ gives "e1" "800" wider [ "every", `Bool false ] ]));
  refuses "a side without a width" "invalid"
    (tries ~changes:(`List [ gives "e1" "390" wider [ "every", `Bool false; "only", `Assoc [] ] ]));
  refuses "the engine cannot try it" "invalid" tries ~trial:no ~asks:[ "try" ];
  refuses "the engine cannot write it" "invalid" keeps ~edit:no ~asks:[ "edit" ];
  refuses "it comes to the same" "invalid" keeps ~edit:(changed ~sheet:page ()) ~asks:[ "edit" ];
  refuses "there is no browser" "unavailable" tries ~trial:(Refuses "no_browser") ~asks:[ "try" ]

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_hand" [
    "a person changes a draft by hand", [
      test "tries it and keeps it" a_person_tries_and_keeps;
      test "draws anew what an older engine drew" an_older_drawing_is_made_anew;
      test "is told what cannot be done" what_cannot_be_done_changes_nothing ] ]
