(* masc.design_studio_worker, what the board of the dashboard reads. The board
   shows nothing of an answer when a part of it does not fit, and the host ends a
   worker whose tool for the operator fails. So each answer is read here as the
   board reads it, and a refusal is an answer, too. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Board = Design_studio_board_shapes
module Call = Lane_addon_call_context

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let is what expected found = Alcotest.(check bool) what expected found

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

let the_example_fits () =
  let fits shape kind = match Argument_shape.read shape kind (get kind Board.example) with
    | Ok _ -> ()
    | Error why -> Alcotest.fail why in
  fits Board.front "board"; fits Board.story "design"; fits Board.since "since"; fits Board.piece "picture";
  fits Board.pin "pin"; fits Argument_shape.(closed Board.readers) "reader"

let questions_and_what_became_of_them ~sw folder =
  let run = two_drafts ~sw folder in
  let shows arguments = ignore (does run "design_show" arguments : told) in
  let hears said words =
    shows (ask [ 1; 2 ]);
    let asked = List.hd (ok (Store.read run.kit.store (fun db -> Rounds.newest db ~most:1))) in
    let answer = { Rounds.said; because = [ Colour ]; words; who = None; at = 7. } in
    ok (Rounds.finish run.kit.store asked (Answered answer) ~now:7.) in
  hears (This 2) "제목은 작게요";
  shows (ask [ 2 ]);
  shows (show [ "withdraw", `Int 2; "because", string "전화로 들었습니다" ]);
  hears Alike "글자만 달라요"; hears None_of_them "둘 다 어두워요"; hears In_words "간판을 보고 오세요";
  shows (ask [ 1; 2 ]);
  let waiting, cards, designs, next = reads run Board.front "board" [] in
  let card = "slow-bread: 2 drafts, the last one is 2. Out: " in
  texts "one waits for a person" [ "6 open" ] waiting;
  texts "with its design" [ card ] (List.map snd cards);
  texts "and all designs are there" [ card ] designs;
  is "on one page" true (next = None);
  texts "what became of each" [
      "6 open"; "5 이름 없는 사람 words 간판을 보고 오세요"; "4 이름 없는 사람 none 둘 다 어두워요";
      "3 이름 없는 사람 alike 글자만 달라요"; "2 withdrawn: 전화로 들었습니다";
      "1 이름 없는 사람 this 제목은 작게요" ] (story run).rounds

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
    at_most "hues <= 3" (3, 1) [ reading (2, 1) "2 hues at 390" ];
    at_most "area(accent) <= 20%" (20, 100) [];
    at_most "faces <= 2" (2, 1) [ reading (2, 0) "2 of nothing" ];
    at_most ~check:"cut" "nothing is cut" (0, 1) [ reading (1, 1) "h1 is cut at 390" ] ] in
  answers run.played (last run.played).id
    (drawing (Bytes.create (Filename.concat folder "drawn")) ~bounds page [ "390"; "1440" ]);
  is "the Keeper hears of it" true (Option.is_some (told ()));
  let drawn = newest () in
  texts "its pictures" [ "390"; "1440" ] drawn.frames;
  texts "what this design promises" [
      "broken, sizes <= 4, 5 sizes at 390"; "kept, hues <= 3, 2 hues at 390"; "not_measured, area(accent) <= 20%, ";
      "not_comparable, faces <= 2, 2 of nothing" ] drawn.promises;
  Alcotest.(check int) "and what every design promises" 1 drawn.faults;
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  check "when somebody has removed its pictures" "never_drawn" (newest ()).state;
  let told = draws "<p>새 장</p>" in
  refuses run.played (last run.played).id "too_heavy";
  is "the Keeper hears of that, too" true (Option.is_some (told ()));
  let heavy = newest () in
  check "a page that is too heavy" "not_drawn" heavy.state;
  is "and why" true (Option.is_some heavy.why)

(* 768 was measured on the way from one frame to the other, and has no picture. *)
let what_is_wrong_has_its_place ~sw folder =
  let run = start ~sw folder in
  let at frame place = frame, place, (49.6, 19.5) in
  let covered spots = reading (40, 100) "40% of h1 is covered" ~spots in
  let words = [ at "390" (39.4, 140.); at "768" (39.4, 140.) ] in
  let bounds = [
    at_most ~check:"blank" "something is to be seen" (0, 1) [ reading (1, 1) "there is nothing" ];
    at_most ~check:"covered" "nothing lies over words" (15, 100)
      [ covered words; covered [ "390", (-4.4, 0.2), (200., 0.3) ]; covered words; reading (1, 100) "1% of p" ];
    at_most ~check:"overlap" "words do not lie on other words" (1, 100)
      [ reading ~meant:"a stamp" ~spots:[ at "390" (0., 0.) ] (40, 100) "p on h1" ] ] in
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  run.played.reply <- (fun asked ->
      if String.equal asked.ask "draw" then Answers (drawing drawn ~bounds page [ "390"; "1440" ]) else knows asked);
  ignore (does run "design_draw" first : told);
  texts "on the pictures that are there, from the top down"
    [ "blank"; "covered; 390: 200x1 at (-4, 0), 50x20 at (39, 140)" ] (List.hd (story run).drafts).flaws

(* The second drawing lacks something, so it is there only as long as this worker. *)
let what_an_edit_did_has_its_places ~sw folder =
  let run = start ~sw folder in
  let changed key because was is : Yojson.Safe.t =
    `Assoc [ "key", string key; "because", `List (List.map string because); "line", string (key ^ " is otherwise");
             "was", `List (List.map spot was); "is", `List (List.map spot is) ] in
  let changes = [
    changed "e4" [] [ "1440", (20., 140.), (200., 18.) ] [];
    changed "e1" [ "paper" ] [ "390", (39., 0.), (50., 20.) ] [ "390", (39., 0.), (50., 23.6) ];
    changed "paper" [] [] [ "390", (0., 300.), (390., 40.) ] ] in
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  run.played.reply <- (fun asked -> match asked.ask with
      | "draw" -> Answers (drawing drawn ~whole:(not (asks run "edit")) page [ "390"; "1440" ])
      | "differ" -> Answers (`Assoc [ "changes", `List changes; "same", `List [] ])
      | _ -> knows asked);
  ignore (does run "design_draw" first : told);
  ignore (does run "design_edit" (edit [ "foundation", string "paper = #eee" ]) : told);
  let changed, unasked = reads run Board.since "since" (show [ "draft", `Int 2 ]) in
  texts "what the edit changed, and what came of that"
    [ "390: [50x20 at (39, 0)] -> [50x24 at (39, 0), 390x40 at (0, 300)]" ] changed;
  texts "what nobody asked for" [ "1440: [200x18 at (20, 140)] -> []" ] unasked;
  let restarted = start ~sw folder in
  let ending, _, _ = operates restarted (action "since" (show [ "draft", `Int 2 ])) in
  check "without the drawings nobody can tell" "failed_before_effect" ending;
  is "and none is made for a person who waits" false (asks restarted "draw")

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

let in_pieces run sha ~says =
  let rec from at =
    let { Board.media; bytes; from = begins; base64; next } =
      reads run Board.piece "picture" [ "sha", string sha; "from", `Int at ] in
    check "each says what it is of" (Printf.sprintf "%s, from %d" says at)
      (Printf.sprintf "%s, %d bytes, from %d" media bytes begins);
    is "one answer has room for it" true (String.length base64 <= 1024 * 1024);
    Base64.decode_exn base64 ^ Option.fold next ~none:"" ~some:from in
  from 0

let a_picture_comes_in_pieces ~sw folder =
  let run = start ~sw ~max_reply_bytes:(4 * 1024 * 1024) folder in
  let picture = "RIFF\x00\x00\x00\x00WEBPVP8 " ^ String.init 1_700_000 (fun at -> Char.chr (at * at mod 251)) in
  let sha = ok (Bytes.put run.kit.kept picture) and says = Printf.sprintf "image/webp, %d bytes" (String.length picture) in
  is "together they are the picture" true (String.equal picture (in_pieces run sha ~says))

let what_went_out_comes_with_its_files ~sw folder =
  let run = two_drafts ~sw folder in
  let goes_out () = ignore (does run "design_release" [ "draft", string "slow-bread/1" ] : told) in
  goes_out ();
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  let asked = Option.get (ok (Store.read run.kit.store (fun db -> Rounds.open_of db "slow-bread"))) in
  let answer = { Rounds.said = This 1; because = []; words = ""; who = None; at = 7. } in
  ok (Rounds.finish run.kit.store asked (Answered answer) ~now:7.);
  goes_out ();
  let releases = (story run).releases in
  texts "each says who had chosen it" [
    "1.0.1 patch, draft 1 by bakery, chosen by 이름 없는 사람 in round 1";
    "1.0.0 first, draft 1 by bakery, chosen by nobody" ] (List.map fst releases);
  let _, _, designs, _ = reads run Board.front "board" [] in
  texts "the design has both" [ "slow-bread: 2 drafts, the last one is 2. Out: 1.0.1 1.0.0" ] designs;
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  List.iter (fun (_, (tar, bytes)) ->
      let files = in_pieces run tar ~says:(Printf.sprintf "application/x-tar, %d bytes" bytes) in
      is "these are its files" true (String.equal files (ok (Bytes.get run.kit.kept tar)))) releases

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
  texts "and later what lies there" [ "1 at 390 (195, 40) [e1 h1]: 더 작게"; "1 at 390 (195, 40) []: 더 크게" ] (left slow);
  let again = start ~sw folder in
  ignore (does again "design_read" [ "of", string "slow-bread" ] : told);
  texts "and what lay there without an engine, once a Keeper reads it"
    [ "1 at 390 (195, 40) [e1 h1]: 더 작게"; "1 at 390 (195, 40) [e1 h1]: 더 크게" ] (left again)

(* The board shows twenty at a time. *)
let the_longest_words_have_room ~sw folder =
  let run = two_drafts ~sw folder and long = String.concat "" (List.init 10_000 (Fun.const "빵")) in
  for y = 1 to 20 do
    ignore (changes run Board.pin "pin" (("say", string long) :: ("y", `Int y) :: List.remove_assoc "y" at_a_place)
            : int * string)
  done;
  Alcotest.(check int) "in one answer" 20 (List.length (story run).pins)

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
    "words without an end", run, pin "say" (string (String.make 10_001 'a'));
    "a draft that is not there", run, pin "draft" (`Int 9);
    "a frame that is not there", run, pin "frame" (string "700");
    "what became of a draft that is not there", run, action "since" (show [ "draft", `Int 9 ]);
    "what the first draft has otherwise", run, action "since" (show [ "draft", `Int 1 ]);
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
      Alcotest.test_case "the example" `Quick the_example_fits;
      test "questions and what became of them" questions_and_what_became_of_them;
      test "a draft and its drawing" a_draft_and_its_drawing;
      test "where something is wrong" what_is_wrong_has_its_place;
      test "what an edit did" what_an_edit_did_has_its_places;
      test "a long story in pages" a_long_story_comes_in_pages;
      test "a picture in pieces" a_picture_comes_in_pieces;
      test "what went out, with its files" what_went_out_comes_with_its_files;
      test "a refusal" a_refusal_is_an_answer ];
    "the operator", [
      test "leaves words at a place" words_stay_at_their_place;
      test "waits for nothing" words_wait_for_nothing;
      test "can write a lot" the_longest_words_have_room;
      test "lets a Keeper in" a_keeper_is_let_in ] ]
