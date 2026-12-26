(* masc.design_studio_worker, what the board of the dashboard reads. The board
   shows nothing of an answer when a part of it does not fit, and the host ends a
   worker whose tool for the operator fails. So each answer is read here as the
   board reads it, and a refusal is an answer, too. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Call = Lane_addon_call_context

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let is what expected found = Alcotest.(check bool) what expected found

(* dashboard/src/workspaces/design-board/design-answers.ts *)
module Board = struct
  open Argument_shape

  let from_one = whole ~least:1 ~most:largest
  let word words = one_of (List.map (fun word -> word, word) words)

  let or_null shape = checked (function
      | `Null -> Ok None
      | value -> Result.map Option.some (read shape "it" value)) anything

  let shot = closed (
      let+ frame = need "frame" text and+ _ = need "width" from_one and+ _ = need "height" from_one
      and+ _ = need "picture" Words.sha and+ _ = need "glance" Words.sha in
      frame)

  let promise = closed (
      let+ what = need "text" text
      and+ verdict = need "verdict" (word [ "kept"; "broken"; "not_measured"; "not_comparable" ])
      and+ say = need "say" any_text in
      String.concat ", " [ verdict; what; say ])

  type draft = {
    n : int; state : string; why : string option; frames : string list; faults : int; promises : string list }

  let draft = closed (
      let+ n = need "n" from_one and+ _ = need "from" (or_null from_one) and+ _ = need "took" (Foundation.by_facet text)
      and+ _ = need "wears" (or_null text) and+ _ = need "note" any_text and+ _ = need "who" any_text
      and+ _ = need "at" number and+ state = need "state" (word [ "drawn"; "drawing"; "not_drawn"; "never_drawn" ])
      and+ why = may "why" text and+ frames = need "shots" (many shot) and+ faults = need "faults" count
      and+ _ = need "report" (many any_text) and+ promises = need "promises" (many promise) in
      { n; state; why; frames; faults; promises })

  let answer = closed (
      let+ said = need "answer" (word [ "this"; "alike"; "none"; "words" ]) and+ draft = may "draft" from_one
      and+ _ = need "because" (many Foundation.facet) and+ words = need "words" any_text
      and+ who = need "who" any_text and+ _ = need "at" number in
      draft, String.concat " " [ who; said; words ])

  let round = closed (that (function
      | _, order, Some (Some draft, _), _ when not (List.mem draft order) ->
        Error "the answer names a draft that was not shown"
      | n, _, Some (_, answer), None -> Ok (Printf.sprintf "%d %s" n answer)
      | n, _, None, Some why -> Ok (Printf.sprintf "%d withdrawn: %s" n why)
      | n, _, None, None -> Ok (Printf.sprintf "%d open" n)
      | _, _, Some _, Some _ -> Error "it was answered and withdrawn")
      (let+ _ = need "design" text and+ n = need "round" from_one and+ _ = need "ask" text
       and+ _ = need "question" any_text and+ order = need "order" (many ~least:1 from_one)
       and+ _ = need "differ" (many Foundation.facet) and+ _ = need "shown" (by_name (many shot))
       and+ _ = need "who" any_text and+ _ = need "at" number and+ answer = need "answer" (or_null answer)
       and+ withdrawn = need "withdrawn" (or_null any_text) in
       n, order, answer, withdrawn))

  let card = closed (
      let+ design = need "design" text and+ _ = need "brief" any_text and+ _ = need "owner" any_text
      and+ drafts = need "drafts" from_one and+ last = need "last" draft and+ _ = need "releases" nothing_in_it
      and+ _ = need "at" number in
      Printf.sprintf "%s: %d drafts, the last one is %d" design drafts last.n)

  let next = may "next_offset" from_one

  let front = closed (
      let+ waiting = need "waiting" (many round) and+ cards = need "cards" (by_name card)
      and+ designs = need "designs" (many card) and+ next = next in
      waiting, cards, designs, next)

  let pin = closed (
      let+ id = need "id" from_one and+ draft = need "draft" from_one and+ frame = need "frame" text
      and+ x = need "x" count and+ y = need "y" count and+ mark = may "mark" any_text and+ on = may "on" any_text
      and+ say = need "say" any_text and+ _ = need "at" number in
      let there = String.concat " " (Option.to_list mark @ Option.to_list on) in
      id, Printf.sprintf "%d at %s (%d, %d) [%s]: %s" draft frame x y there say)

  let readers = need "readers" (many any_text)

  type story = {
    drafts : draft list; rounds : string list; pins : (int * string) list; let_in : string list; next : int option }

  let story = closed (
      let+ _ = need "design" text and+ _ = need "brief" any_text and+ _ = need "lang" any_text
      and+ _ = need "frames" (many text) and+ _ = need "owner" any_text and+ let_in = readers
      and+ drafts = need "drafts" (many draft) and+ rounds = need "rounds" (many round)
      and+ pins = need "pins" (many pin) and+ _ = need "releases" nothing_in_it and+ next = next in
      { drafts; rounds; pins; let_in; next })

  type piece = { media : string; bytes : int; from : int; base64 : string; next : int option }

  let piece = closed (
      let+ _ = need "sha" Words.sha and+ media = need "type" text and+ bytes = need "bytes" from_one
      and+ from = need "from" count and+ base64 = need "base64" text and+ next = may "next" from_one in
      { media; bytes; from; base64; next })
end

(* -- What the operator calls. -- *)

let action kind more : Yojson.Safe.t = `Assoc [ "action", `Assoc (("kind", string kind) :: more) ]

(* How it ended and what it says, and what it does to the lanes. *)
let operates run arguments = match structured (State.answer run.worker Operator.tool.name (Some arguments)) with
  | None -> Alcotest.fail "the host ends this worker"
  | Some answer ->
    let does_, answer = Call.inspect_operator_reply answer in
    text_of (get "status" answer), get "result" answer, does_

let confirms does_ run shape kind more = match operates run (action kind more) with
  | "confirmed", result, Some found when found = does_ -> ok (Argument_shape.read shape kind result)
  | ending, result, (Some _ | None) -> Alcotest.failf "%s: %s %s" kind ending (Yojson.Safe.to_string result)

let reads run shape = confirms Call.Reads_only run shape
let changes run shape kind more = confirms Call.May_change run shape kind (show more)
let story ?(more = []) run = reads run Board.story "design" (show more)

(* The operator leaves these words on the first draft. *)
let at_a_place = [ "draft", `Int 1; "frame", string "390"; "x", `Int 195; "y", `Int 40 ]
let leaves run say = changes run Board.pin "pin" (("say", string say) :: at_a_place)
let left run = List.map snd (story run).pins

(* -- The tests. -- *)

let questions_and_what_became_of_them ~sw folder =
  let run = two_drafts ~sw folder in
  let shows arguments = ignore (does run "design_show" arguments : told) in
  shows (ask [ 1; 2 ]);
  let asked = List.hd (ok (Store.read run.kit.store (fun db -> Rounds.newest db ~most:1))) in
  let answer = { Rounds.said = This 2; because = [ Colour ]; words = "제목은 작게요"; who = None; at = 7. } in
  ok (Rounds.finish run.kit.store asked (Answered answer) ~now:7.);
  shows (ask [ 2 ]);
  shows (show [ "withdraw", `Int 2; "because", string "전화로 들었습니다" ]);
  shows (ask [ 1; 2 ]);
  let waiting, cards, designs, next = reads run Board.front "board" [] in
  let card = "slow-bread: 2 drafts, the last one is 2" in
  texts "one waits for a person" [ "3 open" ] waiting;
  texts "with its design" [ card ] (List.map snd cards);
  texts "and all designs are there" [ card ] designs;
  is "on one page" true (next = None);
  texts "what became of each"
    [ "3 open"; "2 withdrawn: 전화로 들었습니다"; "1 이름 없는 사람 this 제목은 작게요" ] (story run).rounds

let a_draft_and_its_drawing ~sw folder =
  let run = start ~sw folder in
  holding "draw" run;
  let newest () = List.hd (story run).drafts in
  let draws page =
    later ~sw (fun () -> call run "design_draw" (("page", string page) :: List.remove_assoc "page" first)) in
  let told = draws page in
  check "while it is drawn" "drawing" (newest ()).state;
  let bounds = [
    at_most "sizes <= 4" (4, 1) [ reading (5, 1) "5 sizes at 390" ];
    at_most "faces <= 2" (2, 1) [ reading (2, 0) "2 of nothing" ];
    at_most ~sort:"house" "nothing is cut" (0, 1) [ reading (1, 1) "h1 is cut at 390" ] ] in
  answers run.played (last run.played).id
    (drawing (Bytes.create (Filename.concat folder "drawn")) ~bounds page [ "390"; "1440" ]);
  is "the Keeper hears of it" true (Option.is_some (told ()));
  let drawn = newest () in
  texts "its pictures" [ "390"; "1440" ] drawn.frames;
  texts "what this design promises"
    [ "broken, sizes <= 4, 5 sizes at 390"; "not_comparable, faces <= 2, 2 of nothing" ] drawn.promises;
  Alcotest.(check int) "and what every design promises" 1 drawn.faults;
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  check "when somebody has removed its pictures" "never_drawn" (newest ()).state;
  let told = draws "<p>새 장</p>" in
  refuses run.played (last run.played).id "too_heavy";
  is "the Keeper hears of that, too" true (Option.is_some (told ()));
  let heavy = newest () in
  check "a page that is too heavy" "not_drawn" heavy.state;
  is "and why" true (Option.is_some heavy.why)

let a_long_story_comes_in_pages ~sw folder =
  let run = start ~sw folder and all = 23 in
  ignore (does run "design_draw" first : told);
  for n = 1 to all - 1 do
    let ink = [ "foundation", string (Printf.sprintf "ink = #%06d" n) ] in
    ignore (does run "design_edit" (edit ~draft:(Printf.sprintf "slow-bread/%d" n) ink) : told)
  done;
  let one = story run in
  let other = story run ~more:[ "offset", `Int (Option.get one.next) ] in
  Alcotest.(check (list int)) "every draft once, the newest first" (List.init all (fun after -> all - after))
    (List.map (fun (draft : Board.draft) -> draft.n) (one.drafts @ other.drafts));
  is "and that is all" true (other.next = None)

let a_picture_comes_in_pieces ~sw folder =
  let run = start ~sw ~max_reply_bytes:(4 * 1024 * 1024) folder in
  let picture = "RIFF\x00\x00\x00\x00WEBPVP8 " ^ String.init 1_700_000 (fun at -> Char.chr (at * at mod 251)) in
  let sha = ok (Bytes.put run.kit.kept picture) in
  let rec from at =
    let { Board.media; bytes; from = begins; base64; next } =
      reads run Board.piece "picture" [ "sha", string sha; "from", `Int at ] in
    check "each says what it is of" (Printf.sprintf "image/webp, %d bytes, from %d" (String.length picture) at)
      (Printf.sprintf "%s, %d bytes, from %d" media bytes begins);
    is "one answer has room for it" true (String.length base64 <= 1024 * 1024);
    Base64.decode_exn base64 ^ Option.fold next ~none:"" ~some:from in
  is "together they are the picture" true (String.equal picture (from 0))

let words_stay_at_their_place ~sw folder =
  let run = two_drafts ~sw folder in
  let id, words = leaves run "더 크게" in
  check "with what lies there" "1 at 390 (195, 40) [e1 h1]: 더 크게" words;
  is "sent twice, they are there once" true (leaves run "더 크게" = (id, words));
  let restarted = start ~sw folder in
  texts "after a restart, too" [ words ] (left restarted);
  List.iter (fun address ->
      let { text; _ } = does restarted "design_read" [ "of", string address ] in
      has text "slow-bread/1#e1"; has text "더 크게") [ "slow-bread"; "slow-bread/1" ];
  let taken_away () = changes restarted Argument_shape.(closed nothing) "unpin" [ "id", `Int id ] in
  taken_away (); taken_away ();
  texts "until they are taken away" [] (left restarted)

let words_wait_for_nothing ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let without = start ~sw ~begins:(fun _ () -> Error "there is no Node.js") folder in
  ignore (leaves without "더 크게" : int * string);
  let slow = start ~sw folder in
  holding "place" slow;
  let answer = later ~sw (fun () -> leaves slow "더 작게") in
  pass slow.clock 1.;
  is "a person sees that they are kept" true (Option.is_some (answer ()));
  answers slow.played (last slow.played).id (`Assoc [ "mark", string "e1"; "say", string "h1" ]);
  settle ();
  texts "and later what lies there" [ "1 at 390 (195, 40) [e1 h1]: 더 작게"; "1 at 390 (195, 40) []: 더 크게" ] (left slow)

let a_keeper_is_let_in ~sw folder =
  let run = two_drafts ~sw folder in
  let comes_in () = not (call ~keeper:"sign-painter" run "design_read" [ "of", string "slow-bread/1" ]).refused in
  let turns enabled =
    changes run Argument_shape.(closed Board.readers) "reader" [ "keeper", string "sign-painter"; "enabled", `Bool enabled ] in
  is "nobody else reads a draft" false (comes_in ());
  texts "one of them is let in" [ "sign-painter" ] (turns true);
  is "and reads it" true (comes_in ());
  texts "and is not let in any more" [] (turns false);
  is "and reads it no more" false (comes_in ())

let a_refusal_is_an_answer ~sw folder =
  let run = two_drafts ~sw folder in
  let narrow = start ~sw ~max_reply_bytes:1_000 folder and text = ok (Bytes.put run.kit.kept page) in
  let slow_bread = action "design" (show []) in
  let pin key value = action "pin" (show ((key, value) :: List.remove_assoc key (("say", string "더 크게") :: at_a_place))) in
  let reader keeper = action "reader" (show [ "keeper", string keeper; "enabled", `Bool true ]) in
  List.iter (fun (what, run, arguments) ->
      let ending, result, _ = operates run arguments in
      check what "failed_before_effect" ending;
      is "and says why" true (text_of (get "message" result) <> "")) [
    "nothing", run, `Assoc [];
    "something else", run, action "dance" [];
    "a design that is not there", run, action "design" [ "design", string "ferry-ticket" ];
    "a picture that is not there", run, action "picture" [ "sha", string (String.make 64 'a') ];
    "a text", run, action "picture" [ "sha", string text ];
    "a long answer", narrow, slow_bread;
    "no words", run, pin "say" (string " ");
    "a draft that is not there", run, pin "draft" (`Int 9);
    "a frame that is not there", run, pin "frame" (string "700");
    "a place beside the page", run, pin "x" (`Int 390);
    "words that are not there", run, action "unpin" (show [ "id", `Int 7 ]);
    "a name with a blank", run, reader "sign-painter ";
    "whoever made it", run, reader "bakery" ];
  let { Board.pins; let_in; _ } = story run in
  is "nothing was kept" true (pins = [] && let_in = [])

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_board" [
    "the board reads", [
      test "questions and what became of them" questions_and_what_became_of_them;
      test "a draft and its drawing" a_draft_and_its_drawing;
      test "a long story in pages" a_long_story_comes_in_pages;
      test "a picture in pieces" a_picture_comes_in_pieces;
      test "a refusal" a_refusal_is_an_answer ];
    "the operator", [
      test "leaves words at a place" words_stay_at_their_place;
      test "waits for nothing" words_wait_for_nothing;
      test "lets a Keeper in" a_keeper_is_let_in ] ]
