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

let confirms does_ run shape kind more = match operates run (action kind more) with
  | "confirmed", result, Some found when found = does_ -> ok (Argument_shape.read shape kind result)
  | ending, result, (Some _ | None) -> Alcotest.failf "%s: %s %s" kind ending (Yojson.Safe.to_string result)

let reads run shape = confirms Call.Reads_only run shape
let changes run shape kind more = confirms Call.May_change run shape kind (show more)
let story ?(more = []) run = reads run Board.story "design" (show more)

(* The operator leaves these words on the first draft. *)
let at_a_place = [ "draft", `Int 1; "frame", string "390"; "x", `Int 195; "y", `Int 40 ]
let file_at_390 what = Bytes.name (Printf.sprintf "%s of %s at 390" what page)
let leaves run say =
  changes run Board.pin "pin" (("picture", string (file_at_390 "picture")) :: ("say", string say) :: at_a_place)
let left run = List.map snd (story run).pins

(* -- The tests. -- *)

let the_example_fits () =
  let fits shape kind = match Argument_shape.read shape kind (get kind Board.example) with
    | Ok _ -> ()
    | Error why -> Alcotest.fail why in
  fits Board.front "board"; fits Board.project "project"; fits Board.story "design"; fits Board.pictures "pictures"; fits Board.pin "pin";
  fits Argument_shape.(closed Board.readers) "reader"; fits Argument_shape.(closed Board.keepers) "let_in";
  fits Board.release_files "release_files";
  fits Board.code "code";
  fits Protocol.measurements "elements"; fits Protocol.trial "hand_preview"; fits Board.kept "hand_apply"

let questions_and_what_became_of_them ~sw folder =
  let run = two_drafts ~sw folder in
  let shows arguments = ignore (does run "design_show" arguments : told) in
  let hears said words =
    shows (ask [ 1; 2 ]);
    let asked = List.hd (ok (Store.read run.kit.store (fun db -> Rounds.newest db ~most:1))) in
    let answer = { Rounds.said; because = [ Colour ]; words; who = Some "acct-mina"; at = 7. } in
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
      "6 open"; "5 acct-mina words 간판을 보고 오세요"; "4 acct-mina none 둘 다 어두워요";
      "3 acct-mina alike 글자만 달라요"; "2 withdrawn: 전화로 들었습니다";
      "1 acct-mina this 제목은 작게요" ] (story run).rounds

(* The question that waits, as the board has it from the disk, and what the host puts beside it in the Inbox. *)
let waiting ~sw folder =
  let run = start ~sw folder in
  let _, board, _ = operates run (action "board" []) in
  let round = List.hd (list_of (get "waiting" board)) in
  let listing = Option.get (structured (State.answer run.worker Ports.host_requests (Some (`Assoc [])))) in
  let asked = List.find (fun asked -> get "request_id" asked = get "ask" round) (list_of (get "requests" listing)) in
  round, text_of (get "context" asked)

let a_line_above_the_question ~sw folder =
  let run = two_drafts ~sw folder in
  let line decides drafts =
    let word = Decides.text decides in
    ignore (does run "design_show" (ask ~decides:word drafts) : told);
    let round, beside = waiting ~sw folder in
    let what, line = ok (Argument_shape.read Board.above word (get "decides" round)) in
    check "the round keeps its word" word what;
    has beside line;
    line in
  let lines = List.concat_map (fun decides -> List.map (line decides) [ [ 1 ]; [ 1; 2 ] ]) Decides.all in
  is "every word has a line of its own, for one draft and for several" true
    (List.compare_lengths (List.sort_uniq String.compare lines) lines = 0)

let why_it_is_asked ~sw folder =
  let run = two_drafts ~sw folder and why = "고르신 배치로 나머지 화면도 그립니다" in
  let asks_again = ("because", string why) :: ask [ 1; 2 ] in
  ignore (does run "design_show" asks_again : told); ignore (does run "design_show" asks_again : told);
  let round, beside = waiting ~sw folder in
  is "one question has it" true (get "round" round = `Int 1 && get "because" round = string why);
  has beside why;
  let answers = [ "of", string "slow-bread"; "what", string "answers" ] in
  has (does ~keeper:"sign-painter" run "design_read" answers).text why;
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  let round, _ = waiting ~sw folder in
  is "and the next one, which gives none, has not" true (get "round" round = `Int 2 && get "because" round = `Null)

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
    at_most ~sort:"house" "nothing is cut" (0, 1) [ reading (1, 1) "h1 is cut at 390" ] ] in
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
  check "when somebody has removed its pictures" "drawing" (newest ()).state;
  settle ();
  goes_on folder run;
  check "it gets new ones" "drawn" (newest ()).state;
  let told = draws "<p>새 장</p>" in
  refuses run.played (last run.played).id "too_heavy";
  is "the Keeper hears of that, too" true (Option.is_some (told ()));
  let heavy = newest () in
  check "a page that is too heavy" "not_drawn" heavy.state;
  is "and why" true (Option.is_some heavy.why)

(* No Keeper has to look at a draft again, so that a person sees it. *)
let what_has_no_picture_is_drawn_by_itself ~sw folder =
  let before = two_drafts ~sw folder in
  ignore (does before "design_edit" (edit ~draft:"slow-bread/2" [ swap "바쁜" "쉬는" ]) : told);
  pass before.clock 1.;
  ignore (does before "design_draw" [ "design", string "ferry-ticket"; "brief", string "배표"; "page", string "<h1>배표</h1>" ]
          : told);
  (* Another version of the worker may have other fields. *)
  ok (Store.write before.kit.store (fun db -> Store.add db "UPDATE drawings SET drawn = '{}'" []));
  let run = start ~sw folder in
  holding "draw" run;
  let asked ask = List.filter (fun asked -> String.equal asked.ask ask) run.played.heard in
  let drawn () = List.rev_map (fun { question; _ } ->
      ok (Bytes.get run.kit.kept (text_of (get "sheet" (get "draft" question))))) (asked "draw") in
  let states () = List.map (fun (draft : Board.draft) -> draft.state) (story run).drafts in
  let the_front () = ignore (reads run Board.front "board" [] : _ * _ * _ * _); settle () in
  the_front ();
  texts "one at a time" [ "<h1>배표</h1>" ] (drawn ());
  goes_on ~ask:"draw" folder run;
  let of_the_front = [ "<h1>배표</h1>"; "<h1>쉬는빵</h1>" ] in
  texts "the newest first" of_the_front (drawn ());
  refuses run.played (last run.played).id "bytes_differ"; settle ();
  the_front ();
  texts "of each design the last one, and once" of_the_front (drawn ());
  texts "whoever opens a design does not wait" [ "not_drawn"; "drawing"; "drawing" ] (states ());
  settle ();
  let told = later ~sw (fun () ->
      call run "design_draw" (show [ "from", `Int 3; "page", string "<h1>새 빵</h1>" ])) in
  (* The one that is being made, the new one, and the one that it is held against. *)
  for _ = 1 to 3 do goes_on ~ask:"draw" folder run done;
  is "a Keeper waits for one of them at most" true (Option.is_some (told ()));
  goes_on ~ask:"draw" folder run;
  texts "in this order" (of_the_front @ [ "<h1>바쁜빵</h1>"; "<h1>새 빵</h1>"; "<h1>쉬는빵</h1>"; "<h1>느린빵</h1>" ])
    (drawn ());
  texts "and that is all of them" [ "drawn"; "drawn"; "drawn"; "drawn" ] (states ());
  Alcotest.(check int) "only the Keeper's brings fonts" 1 (List.length (asked "fonts"))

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

(* The bytes of a file, whose name is told with each of its pieces. *)
let in_pieces piece_at sha ~says =
  let rec from at =
    let { Board.sha = named; media; bytes; from = begins; base64; next } = piece_at at in
    check "each says what it is of" (Printf.sprintf "%s of %s, from %d" says sha at)
      (Printf.sprintf "%s, %d bytes of %s, from %d" media bytes named begins);
    is "one answer has room for it" true (String.length base64 <= 1024 * 1024);
    Base64.decode_exn base64 ^ Option.fold next ~none:"" ~some:from in
  from 0

let wanted ?most sha from : Yojson.Safe.t =
  `Assoc ([ "sha", string sha; "from", `Int from ]
          @ Option.fold most ~none:[] ~some:(fun most -> [ "most", `Int most ]))
let pictures run asked = reads run Board.pictures "pictures" [ "of", `List asked ]
let picture_at run ?most sha from = match pictures run [ wanted ?most sha from ] with
  | [ Either.Left piece ] -> piece
  | _ -> Alcotest.failf "nothing came of %s" sha

let room_for_a_piece = 4 * 1024 * 1024

let a_picture_comes_in_pieces ~sw folder =
  let run = start ~sw ~max_reply_bytes:room_for_a_piece folder in
  let picture = "RIFF\x00\x00\x00\x00WEBPVP8 " ^ String.init 1_700_000 (fun at -> Char.chr (at * at mod 251)) in
  let sha = ok (Bytes.put run.kit.kept picture) and says = Printf.sprintf "image/webp, %d bytes" (String.length picture) in
  is "together they are the picture" true
    (String.equal picture (in_pieces (picture_at run sha) sha ~says))

(* The board asks for what a screen shows in one go. *)
let pictures_come_together ~sw folder =
  let run = start ~sw ~max_reply_bytes:room_for_a_piece folder in
  let head = "RIFF\x00\x00\x00\x00WEBPVP8 " in
  let keep size = ok (Bytes.put run.kit.kept (head ^ String.make (size - String.length head) 'a')) in
  let small = keep 40_000 and middle = keep 400_000 and long = keep 1_000_000 in
  let words = ok (Bytes.put run.kit.kept page) and lost = String.make 64 'a' in
  let says = function
    | Either.Left { Board.sha; media = _; bytes; from; base64; next } ->
      let here = String.length (Base64.decode_exn base64) in
      is "it names the next piece" true (next = if from + here < bytes then Some (from + here) else None);
      sha, Printf.sprintf "%d to %d of %d" from (from + here) bytes
    | Either.Right (sha, _) -> sha, "unread" in
  let comes what asked expected =
    let found = pictures run (List.map (fun (sha, from) -> wanted sha from) asked) in
    Alcotest.(check (list (pair string string))) what expected (List.map says found) in
  comes "those that have room together, in the order asked" [ middle, 0; small, 0; long, 0; small, 0 ]
    [ middle, "0 to 400000 of 400000"; small, "0 to 40000 of 40000" ];
  comes "the first is given room, if only for a piece" [ long, 0; small, 0 ] [ long, "0 to 786432 of 1000000" ];
  comes "and goes on from there, with others beside it" [ long, 786_432; small, 0 ]
    [ long, "786432 to 1000000 of 1000000"; small, "0 to 40000 of 40000" ];
  comes "one that cannot be read leaves the others alone" [ lost, 0; words, 0; small, 40_000; small, 0 ]
    [ lost, "unread"; words, "unread"; small, "unread"; small, "0 to 40000 of 40000" ]

(* The board lays it over the pictures that it belongs to. *)
let a_page_comes_by_its_draft ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let run = start ~sw ~max_reply_bytes:room_for_a_piece folder in
  let told n = (List.find (fun (draft : Board.draft) -> draft.n = n) (story run).drafts).page in
  let comes n text =
    let sha = Bytes.name text and says = Printf.sprintf "text/html, %d bytes" (String.length text) in
    Alcotest.(check (option string)) "the draft names it" (Some sha) (told n);
    let piece_at from = reads run Board.piece "page" (show [ "draft", `Int n; "from", `Int from ]) in
    is "and this is the page" true (String.equal text (in_pieces piece_at sha ~says)) in
  comes 1 page;
  comes 2 "<h1>바쁜빵</h1>";
  let long = String.concat "" (page :: List.init 100_000 (Printf.sprintf "<p>%d</p>")) in
  let drawn = Filename.concat folder "drawn" in
  let anew = drawing (Bytes.create drawn) long [ "390" ] in
  ok (Store.write run.kit.store (fun db -> Store.add db "UPDATE drawings SET drawn = ?" [ Store.json anew ]));
  comes 1 long;
  Fs_compat.remove_tree drawn;
  is "a draft without a drawing has none" true (told 1 = None);
  let ending, _, _ = operates run (action "page" (show [ "draft", `Int 1 ])) in
  check "and says so" "failed_before_effect" ending

(* All of a tar, and one file out of it, as the list beside it tells. *)
let comes_with_its_list run { Board.tar; bytes; files; begins = found } =
  let all = in_pieces (picture_at run tar) tar ~says:(Printf.sprintf "application/x-tar, %d bytes" bytes) in
  is "with how to begin" true (found = Some begins);
  let start, size, sha, text = List.assoc "release.json" files in
  let its_own = String.sub all start size in
  check "each file is where the list says" sha (Bytes.name its_own);
  is "what is in it can be read" true text;
  let selected = picture_at run ~most:size tar start in
  check "no header, padding or next file" its_own (Base64.decode_exn selected.base64);
  is "offsets stay relative to the tar" true (selected.from = start && selected.next = Some (start + size));
  all

let what_went_out_comes_with_its_files ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let run = start ~sw ~max_reply_bytes:room_for_a_piece folder in
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  let longer_than_a_piece = string (ok (Bytes.put drawn (String.init 1_000_000 (fun at -> Char.chr (at mod 251))))) in
  run.played.reply <- (fun asked -> match asked.ask, asked.question with
      | "carry", `Assoc said ->
        knows { asked with question = `Assoc (("page", longer_than_a_piece) :: List.remove_assoc "page" said) }
      | _ -> knows asked);
  let goes_out () = ignore (does run "design_release" [ "draft", string "slow-bread/1" ] : told) in
  goes_out ();
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  let asked = Option.get (ok (Store.read run.kit.store (fun db -> Rounds.open_of db "slow-bread"))) in
  let answer = { Rounds.said = This 1; because = []; words = ""; who = None; at = 7. } in
  ok (Rounds.finish run.kit.store asked (Answered answer) ~now:7.);
  goes_out ();
  let releases = (story run).releases in
  texts "each says who had chosen it" [
    "1.0.1 patch, draft 1 by bakery, chosen by no account in round 1";
    "1.0.0 first, draft 1 by bakery, chosen by nobody" ] (List.map fst releases);
  let _, _, designs, _ = reads run Board.front "board" [] in
  texts "the design has the newest" [ "slow-bread: 2 drafts, the last one is 2. Out: 1.0.1" ] designs;
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  let rejects kind fields =
    let status, _, does_ = operates run (action kind fields) in
    check "no bytes returned" "failed_before_effect" status;
    is "nothing changed" true (does_ = Some Call.Reads_only) in
  let private_page = ok (Bytes.put run.kit.kept page) in
  rejects "release_files" (show [ "tar", string private_page ]);
  is "no bytes of what never went out" true (match pictures run [ wanted ~most:1 private_page 0 ] with
      | [ Either.Right _ ] -> true
      | _ -> false);
  List.iter (fun (_, (tar, bytes)) ->
      rejects "release_files" [ "design", string "ferry-ticket"; "tar", string tar ];
      let listed = reads run Board.release_files "release_files" (show [ "tar", string tar ]) in
      check "this release" tar listed.tar;
      Alcotest.(check int) "all of it" bytes listed.bytes;
      let files = comes_with_its_list run listed in
      is "these are its files" true (String.equal files (ok (Bytes.get run.kit.kept tar)));
      let offset, length, sha, plain = List.assoc "page.html" listed.files in
      is "the page contains binary data" false plain;
      check "the original file" (text_of longer_than_a_piece) sha;
      check "the whole file at this offset" sha (Bytes.name (String.sub files offset length));
      rejects "pictures" [ "of", `List [ wanted ~most:0 tar offset ] ]) releases

let takes run n = reads run Board.code "code" (show [ "draft", `Int n ])
let times_packed run = List.length (List.filter (fun asked -> String.equal asked.ask "carry") run.played.heard)

(* A person who builds with a draft wakes no Keeper, and takes nobody back to it. *)
let a_person_takes_the_code_of_a_draft ~sw folder =
  let run = two_drafts ~sw folder in
  let before = observed run in
  let tells () =
    let code = Option.get (takes run 1) in
    let all = comes_with_its_list run code in
    let _, _, sha, _ = List.assoc "page.html" code.files in
    check "it has the page of this draft" (Bytes.name page) sha;
    (ok (Carried.read ~design:"slow-bread" all)).story in
  let made = "Made of slow-bread/1, by bakery." in
  texts "it tells where it is from" [ made; "Nobody has chosen it." ] (tells ());
  is "whoever asks again has the same" true (takes run 1 = takes run 1);
  Alcotest.(check int) "it is packed once" 1 (times_packed run);
  is "no draft goes out" true ((story run).releases = []);
  is "and the lanes show what they showed" true (before = observed run);
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  let asked = Option.get (ok (Store.read run.kit.store (fun db -> Rounds.open_of db "slow-bread"))) in
  let answer = { Rounds.said = This 1; because = []; words = ""; who = None; at = 7. } in
  ok (Rounds.finish run.kit.store asked (Answered answer) ~now:7.);
  texts "and it tells when somebody chose it" [ made; "Somebody chose it in round 1, at 1970-01-01T00:00:07Z." ] (tells ());
  texts "what a Keeper gives out is still the first release" [ "file:///slow-bread-1.0.0.tar" ]
    (List.map fst (does run "design_release" [ "draft", string "slow-bread/1" ]).files)

let a_person_hears_what_becomes_of_the_code ~sw folder =
  let run = two_drafts ~sw folder in
  let knows = run.played.reply in
  let refused n code =
    let status, why, does_ = operates run (action "code" (show [ "draft", `Int n ])) in
    check "there is none" "failed_before_effect" status;
    is "nothing changed" true (does_ = Some Call.Reads_only);
    check "for this reason" code (text_of (get "code" why)) in
  refused 9 "missing";
  run.played.reply <- (fun asked -> if String.equal asked.ask "carry" then Refuses "fault" else knows asked);
  refused 1 "unavailable";
  run.played.reply <- knows;
  holding "carry" run;
  let packs = later ~sw (fun () -> takes run 1) in
  pass run.clock 9.;
  is "it may be there in a moment" true (packs () = None);
  pass run.clock 1.;
  is "after that they are still packed" true (packs () = Some None);
  goes_on ~ask:"carry" folder run;
  is "whoever asks again has them" true (Option.is_some (takes run 1));
  Alcotest.(check int) "they were refused once and packed once" 2 (times_packed run);
  run.played.reply <- knows;
  Fs_compat.remove_tree (Filename.concat folder "drawn");
  refused 1 "unavailable";
  is "and files that are gone are packed again" true (Option.is_some (takes run 1))

let looks_without_leaving_words ~sw folder =
  let run = two_drafts ~sw folder in
  let elements ~frame picture = show [ "draft", `Int 1; "frame", string frame; "picture", string picture ] in
  let picture = file_at_390 "picture" and sample = get "elements" Board.example in
  let knows = run.played.reply in
  run.played.reply <- (fun asked ->
      if not (String.equal asked.ask "measured") then knows asked
      else (
        check "the facts belong to this drawing" (file_at_390 "facts") (text_of (get "facts" asked.question));
        Answers sample));
  List.iter (fun fields ->
      let ending, _, does_ = operates run (action "elements" fields) in
      check "no measurement for this picture" "failed_before_effect" ending;
      is "no write" true (does_ = Some Call.Reads_only))
    [ elements ~frame:"390" (Bytes.name "another picture"); elements ~frame:"no such frame" picture ];
  is "not even asked" false (asks run "measured");
  let _, answer = reads run Protocol.measurements "elements" (elements ~frame:"390" picture) in
  is "all that was measured" true (answer = sample);
  texts "no pin" [] (left run);
  is "no new draft" true (List.length (kept run) = 2)

let an_open_design_wakes_the_engine ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let begun = ref 0 and never () = Promise.await (fst (Promise.create ())) in
  let run = start ~sw folder ~begins:(fun _ () -> incr begun; never ()) in
  let opened = later ~sw (fun () -> story run) in
  is "it is shown at once" true (Option.is_some (opened ()));
  Alcotest.(check int) "and the engine starts besides" 1 !begun

let compares_the_chosen_render_results ~sw folder =
  let run = two_drafts ~sw folder in
  let _, design, _ = operates run (action "design" (show [])) in
  let render n =
    let draft = List.find (fun draft -> get "n" draft = `Int n) (list_of (get "drafts" design)) in
    let shot = List.find (fun shot -> get "frame" shot = string "390") (list_of (get "shots" draft)) in
    get "render" shot in
  let side draft render = `Assoc [ "draft", `Int draft; "render", render ] in
  let compare before after = action "compare" (show [ "frame", string "390"; "before", before; "after", after ]) in
  let calls = ref 0 and knows = run.played.reply in
  run.played.reply <- (fun asked ->
      if not (String.equal asked.ask "differ") then knows asked
      else (
        incr calls;
        let single name = is "a single frame" true (List.length (list_of (get name asked.question)) = 1) in
        single "before"; single "after";
        Answers (`Assoc [
          "changes", `List [ `Assoc [ "key", string "paper"; "because", `List []; "say", string "paper changed" ] ];
          "same", `List [] ])));
  let before = side 1 (render 1) and after = side 2 (render 2) in
  List.iter (fun arguments ->
      let status, _, does_ = operates run arguments in
      check "a stale render is refused" "failed_before_effect" status;
      is "read only" true (does_ = Some Call.Reads_only))
    [ compare (side 1 (string (Bytes.name "older measurement"))) after;
      compare before (side 2 (string (Bytes.name "older measurement"))) ];
  is "stale requests never reach the engine" true (!calls = 0);
  let status, result, does_ = operates run (compare before after) in
  check "compared" "confirmed" status;
  is "read only" true (does_ = Some Call.Reads_only);
  is "the edit explains the difference" true (get "asked" result = `List [ string "paper changed" ]);
  is "only one comparison" true (!calls = 1)

let checks_cases_for_one_render ~sw folder =
  let run = two_drafts ~sw folder in
  let _, design, _ = operates run (action "design" (show [])) in
  let draft = List.find (fun draft -> get "n" draft = `Int 1) (list_of (get "drafts" design)) in
  let shot = List.find (fun shot -> get "frame" shot = string "390") (list_of (get "shots" draft)) in
  let render = get "render" shot in
  let check_case render state = action "check_case" (show [
      "frame", string "390"; "side", `Assoc [ "draft", `Int 1; "render", render ];
      "case", `Assoc [ "state", string state ] ]) in
  let calls = ref 0 and knows = run.played.reply in
  run.played.reply <- (fun asked ->
      if not (String.equal asked.ask "look") then knows asked
      else (
        incr calls;
        check "frame" "390" (text_of (get "frame" asked.question));
        match text_of (get "state" asked.question) with
        | "hover" -> Answers (`Assoc [ "picture", get "picture" shot; "width", `Int 390;
                                       "height", `Int 800; "say", `List [ string "hovered" ] ])
        | "focus" -> Refuses "no_place"
        | "pressed" -> Refuses "too_heavy"
        | state -> Alcotest.failf "unexpected state: %s" state));
  let stale, _, _ = operates run (check_case (string (Bytes.name "older render")) "hover") in
  check "stale render refused" "failed_before_effect" stale;
  is "did not call the engine for the wrong render" true (!calls = 0);
  List.iter (fun (state, expected) ->
      let status, result, does_ = operates run (check_case render state) in
      check "answered" "confirmed" status;
      is "read only" true (does_ = Some Call.Reads_only);
      check state expected (text_of (get "kind" result)))
    [ "hover", "measured"; "focus", "missing"; "pressed", "failed" ]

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

let words_are_about_what_was_picked ~sw folder =
  let run = two_drafts ~sw folder and say = "더 크게" in
  let picks run mark =
    changes run Board.pin "pin"
      (("picked", string mark) :: ("picture", string (file_at_390 "picture")) :: ("say", string say) :: at_a_place) in
  let id, words = picks run "e7" in
  check "what lies around the heading" "1 at 390 (195, 40) [e7 section]: 더 크게" words;
  is "sent twice, they are there once" true (picks run "e7" = (id, words));
  let heading, _ = leaves run say in
  is "at the same place the heading is another matter" true (heading <> id);
  let without = start ~sw ~begins:(fun _ () -> Error "there is no Node.js") folder in
  ignore (picks without "e9" : int * string);
  let { text; _ } = does without "design_read" [ "of", string "slow-bread"; "what", string "pins" ] in
  has text "slow-bread/1#e7";
  has text "slow-bread/1#e9"

let let_in run enabled =
  changes run Argument_shape.(closed Board.readers) "reader" [ "keeper", string "miller"; "enabled", `Bool enabled ]
let remarks run of_ say =
  not (call ~keeper:"miller" run "design_pin" [ "of", string of_; "say", string say ]).refused

let another_keeper_says_what_it_sees ~sw folder =
  let run = two_drafts ~sw folder and small = "제목이 작습니다" in
  let invites ?keeper guest = not (call ?keeper run "design_invite" (show [ "keeper", string guest ])).refused in
  is "nobody says anything there who is not let in" false (remarks run "slow-bread/1#e7" small);
  is "the Keeper that made the design lets one in" true (invites "miller");
  is "who lets no others in" false (invites ~keeper:"miller" "sign-painter");
  is "and says what it sees" true (remarks run "slow-bread/1#e7" small);
  is "once, however often the call comes" true (remarks run "slow-bread/1#e7" small);
  is "of an element that is on the page" false (remarks run "slow-bread/1#e404" small);
  is "even of one that lies beside it" true (remarks run "slow-bread/1#e9" "여기는 안 보입니다");
  ignore (leaves run small : int * string);
  texts "each word has its place, and a person's stays apart from the same one of a Keeper"
    [ "1 at 390 (195, 40) [e1 h1]: 제목이 작습니다";
      "1 at 390 (0, 864) [e9 section] by miller: 여기는 안 보입니다";
      "1 at 390 (195, 70) [e7 section] by miller: 제목이 작습니다" ] (left run);
  let read = (does run "design_read" [ "of", string "slow-bread"; "what", string "pins" ]).text in
  List.iter (has read) [ "slow-bread/1#e7"; "slow-bread/1#e9"; "miller" ];
  texts "the operator takes the Keeper out" [] (let_in run false);
  is "who says nothing more" false (remarks run "slow-bread/1#e7" "더 있습니다");
  is "and is let in by nobody else" false (invites "miller");
  texts "until the operator does" [ "miller" ] (let_in run true);
  is "as it was" true (remarks run "slow-bread/1#e7" "더 있습니다")

let whoever_ends_a_question_hears_what_was_left_on_it ~sw folder =
  let run = two_drafts ~sw folder in
  ignore (let_in run true : string list);
  (* Each of them a minute after the one before. *)
  let person say = pass run.clock 60.; ignore (leaves run say : int * string)
  and keeper arguments = pass run.clock 60.; (does run "design_show" arguments).text in
  let tells text what said = is what said (String_util.contains_substring text what) in
  person "답답합니다";
  ignore (keeper (ask [ 1; 2 ]) : string);
  person "더 크게";
  is "a Keeper looks at it, too" true (remarks run "slow-bread/1#e7" "제목이 작습니다");
  let replaced = keeper (ask [ 1 ]) in
  tells replaced "slow-bread/1#e1" true; tells replaced "더 크게" true; tells replaced "답답합니다" false;
  tells replaced "제목이 작습니다" false;
  person "더 작게";
  let withdrawn = keeper (show [ "withdraw", `Int 2; "because", string "전화로 들었습니다" ]) in
  tells withdrawn "더 작게" true; tells withdrawn "더 크게" false

let only_the_original_picture_identifies_an_element ~sw folder =
  let run = two_drafts ~sw folder in
  let say = "더 작게" in
  let position, words = changes run Board.pin "pin" (("say", string say) :: at_a_place) in
  check "no element from an unverified position" "1 at 390 (195, 40) []: 더 작게" words;
  is "does not guess from the newest picture" false (asks run "place");
  let identified, _ = leaves run say in
  is "the same words can refer to a different picture" true (position <> identified);
  let again = start ~sw folder in
  let _, design, _ = operates again (action "design" (show [])) in
  let all = list_of (get "pins" design) in
  let note id = List.find (fun pin -> get "id" pin = `Int id) all in
  check "the original picture survives a restart" (file_at_390 "picture") (text_of (get "picture" (note identified)));
  is "the unverified position stays unverified" true (get "picture" (note position) = `Null);
  ignore (does again "design_read" [ "of", string "slow-bread" ] : told);
  is "reading a note does not rebind it" false (asks again "place")

let a_vote_keeps_its_own_picture ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" first : told);
  ignore (does run "design_show" (ask [ 1 ]) : told);
  let newer = drawing (Bytes.create (Filename.concat folder "drawn")) "new layout" [ "390" ] in
  ok (Store.write run.kit.store (fun db -> Store.add db "UPDATE drawings SET drawn = ?" [ Store.json newer ]));
  let say = "더 크게" in
  let original, words = leaves run say in
  check "a note on the vote still reaches the studio" "1 at 390 (195, 40) []: 더 크게" words;
  is "the other picture cannot explain the note" false (asks run "place");
  let picture = get "picture" (List.hd (list_of (get "frames" newer))) in
  let redrawn, _ = changes run Board.pin "pin" (("picture", picture) :: ("say", string say) :: at_a_place) in
  is "these are different notes" true (original <> redrawn);
  let again = start ~sw folder in
  ignore (does again "design_read" [ "of", string "slow-bread" ] : told);
  texts "only the newer note belongs to the measured element"
    [ "1 at 390 (195, 40) [e1 h1]: 더 크게"; words ] (left again)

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

let implementation_belongs_to_one_draft ~sw folder =
  let run = two_drafts ~sw folder in
  let a = "https://example.org/schedule?view=day#today" and b = "https://example.org/schedule/week" in
  let link url = "url", string url and was url = "previous", string url in
  let put run kind fields = changes run Argument_shape.(closed nothing) kind (("draft", `Int 1) :: fields) in
  let refused kind number fields =
    let status, _, does_ = operates run (action kind (show (("draft", `Int number) :: fields))) in
    check "refused" "failed_before_effect" status;
    is "no side effects" true (does_ = Some Call.Reads_only) in
  let locations run = List.map (fun (draft : Board.draft) -> draft.n, draft.implementation) (story run).drafts in
  List.iter (fun bad -> refused "implementation" 1 [ link bad ])
    [ "file:///screen"; "javascript:void(0)"; "https://a@example.org/path"; "https://";
      "https://example.org/a\nb"; "https://example.org:99999/" ];
  refused "implementation" 9 [ link a ];
  is "not linked" true (locations run = [ 2, None; 1, None ]);
  put run "implementation" [ link a ];
  put run "implementation" [ link a ];
  let restarted = start ~sw folder in
  is "the other version is untouched" true (locations restarted = [ 2, None; 1, Some a ]);
  let read = [ "of", string "slow-bread/1" ] in
  has (does restarted "design_read" read).text a;
  is "another Keeper still needs access" true (call ~keeper:"stranger" restarted "design_read" read).refused;
  put restarted "implementation" [ was a; link b ];
  refused "implementation" 1 [ link a ];
  refused "unlink_implementation" 1 [ was a ];
  is "a stale tab cannot replace or clear a newer address" true (locations run = [ 2, None; 1, Some b ]);
  put run "unlink_implementation" [ was b ];
  is "clearing cannot revive a previous link" true (locations (start ~sw folder) = [ 2, None; 1, None ])

let private_element_sources ~sw folder =
  let run = two_drafts ~sw folder in
  let knows = run.played.reply in
  run.played.reply <- (fun asked ->
      if String.equal asked.ask "measured" then Answers (get "elements" Board.example) else knows asked);
  let here = file_at_390 "picture" in
  let view = "https://example.org/repo/page.ml#L28" and behavior = "https://example.org/repo/action.js#L59" in
  let empty = `Assoc [] and one = `Assoc [ "view", string view ] in
  let both = `Assoc [ "view", string view; "behavior", string behavior ] in
  let snapshot = Argument_shape.(closed (
      let+ revision = need "revision" count and+ view = may "view" text and+ behavior = may "behavior" text in
      revision, (view, behavior))) in
  let fields picture mark revision next =
    [ "draft", `Int 1; "frame", string "390"; "mark", string mark; "picture", string picture;
      "revision", `Int revision; "next", next ] in
  let save mark revision next =
    changes run snapshot "set_element_sources" (fields here mark revision next) in
  let refused picture mark revision next =
    let status, _, does_ = operates run (action "set_element_sources" (show (fields picture mark revision next))) in
    check "rejected" "failed_before_effect" status;
    is "did not write" true (does_ = Some Call.Reads_only) in
  let links run n mark =
    reads run snapshot "element_sources"
      (show [ "draft", `Int n; "mark", string mark ]) in
  let blank = 0, (None, None) in
  refused (Bytes.name "old drawing") "e2" 0 one;
  refused here "e3" 0 one;
  refused here "e2" 0 (`Assoc [ "behavior", string "https://name:pass@example.org/action" ]);
  is "unchanged" true (links run 1 "e2" = blank);
  let first = save "e2" 0 one in
  is "lost reply and retry do not append" true (fst first > 0 && save "e2" 0 one = first);
  let wide = Bytes.name (Printf.sprintf "picture of %s at 1440" page) in
  let edit = fields wide "e2" (fst first) both in
  let second = changes run snapshot "set_element_sources" (("frame", string "1440") :: List.remove_assoc "frame" edit) in
  is "the other frame edits the same links" true (fst second > fst first && snd second = (Some view, Some behavior));
  refused here "e2" (fst first) empty;
  let restarted = start ~sw folder in
  is "both roles survive a restart" true (links restarted 1 "e2" = second);
  is "another draft" true (links restarted 2 "e2" = blank);
  is "parent not linked by association" true (links run 1 "e1" = blank);
  let parent = save "e1" 0 one in
  is "can link an ancestor" true (snd parent = (Some view, None) && links run 1 "e1" = parent);
  is "not the whole draft" true (List.for_all (fun (d : Board.draft) -> d.implementation = None) (story run).drafts);
  let at address = [ "of", string address ] in
  let private_button = at "slow-bread/1#e2" in
  has (does run "design_read" (at "slow-bread/1")).text "slow-bread/1#e2";
  let authorized = (does run "design_read" private_button).text in
  has authorized view;
  has authorized behavior;
  is "not shared" true (call ~keeper:"stranger" run "design_read" private_button).refused;
  let public = does run "design_release" [ "draft", string "slow-bread/1" ] in
  let clean text =
    List.iter (fun url -> is "private URL did not leave" false (String_util.contains_substring text url))
      [ view; behavior ] in
  clean public.text;
  is "received the tar" true (public.files <> []);
  List.iter (fun (_, bytes) -> clean bytes) public.files;
  clean (does ~keeper:"stranger" run "design_read" (at "slow-bread@1.0.0#e2")).text;
  let cleared = save "e2" (fst second) empty in
  is "unlink is a new revision" true (fst cleared > fst second && snd cleared = (None, None));
  refused here "e2" 0 one;
  is "retry from the original tab cannot undo an unlink" true (links restarted 1 "e2" = cleared);
  clean (does run "design_read" private_button).text;
  is "parent retained" true (links restarted 1 "e1" = parent)

let drawing_before_flow ~fail ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" first : told);
  let from_one = get "flow" (get "flow" Board.example) in
  let opening = List.hd (list_of (get "steps" from_one)) in
  let replace key value obj =
    `Assoc ((key, value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc obj)) in
  let from_two = from_one |> replace "draft" (`Int 2) |> replace "steps" (`List [ opening ]) in
  let change previous flow = [ "previous", `Int previous; "flow", flow ] in
  let rejected fields =
    let status, _, does_ = operates run (action "save_flow" fields) in
    check "the board refuses before writing" "failed_before_effect" status;
    is "the board reports no change" true (does_ = Some Call.Reads_only);
    is "the same draft is unavailable to its owner" true (call run "design_flow" fields).refused in
  let entries draft =
    reads run Argument_shape.anything "flows" (show [ "draft", `Int draft ]) |> get "entries" |> list_of in
  let absent () =
    rejected (change 0 from_one);
    rejected (change 0 from_two);
    is "neither starting point gained a revision" true (entries 1 = [] && entries 2 = []) in
  (* Stop at the drawing request, after the draft with its frame names was
     committed. Only the engine's reply may make that draft playable. *)
  let waiting, signal = Eio.Promise.create () in
  let answer = run.played.reply in
  run.played.reply <- (fun asked ->
    if String.equal asked.ask "draw" then begin
      run.played.reply <- answer;
      Eio.Promise.resolve signal asked;
      Waits
    end else answer asked);
  let response = Eio.Fiber.fork_promise ~sw (fun () ->
    call run "design_draw" (("page", string "<p>새 장</p>") :: List.remove_assoc "page" first)) in
  let asked = Eio.Promise.await waiting in
  let state () = (List.hd (story run).drafts).state in
  check "the second draft is still being drawn" "drawing" (state ());
  absent ();
  if fail then refuses run.played asked.id "too_heavy"
  else (match answer asked with
    | Answers drawn -> answers run.played asked.id drawn
    | Refuses _ | Waits -> Alcotest.fail "the second page needs a drawing");
  ignore (Eio.Promise.await_exn response : told);
  if fail then begin
    check "the second draft failed" "not_drawn" (state ());
    absent ()
  end else begin
    check "the second draft is available" "drawn" (state ());
    let save () = confirms Call.May_change run Argument_shape.anything "save_flow" (change 0 from_one) in
    is "the first accepted save starts at one" true (get "revision" (save ()) = `Int 1);
    ignore (does run "design_flow" (change 0 from_two) : told);
    let changed = change 1 (replace "steps" (`List [ opening ]) from_one) in
    let wide = drawing (Bytes.create (Filename.concat folder "drawn")) page [ "1440" ] in
    ok (Store.write run.kit.store (fun db -> Store.add db "UPDATE drawings SET drawn = ?" [ Store.json wide ]));
    texts "the board has a page but no phone shot" [ "1440" ] (List.hd (story run).drafts).frames;
    rejected changed;
    Fs_compat.remove_tree (Filename.concat folder "drawn");
    is "a lost receipt survives eviction" true (get "revision" (save ()) = `Int 1);
    rejected changed;
    is "no new revision without the page" true (List.length (entries 1) = 1)
  end

let private_flows ~sw folder =
  let run = two_drafts ~sw folder in
  let example = get "flow" Board.example in
  let first = get "flow" example in
  let name = text_of (get "name" first) and words = "이 화면에 가격도 적어 주세요" in
  let target id = `Assoc [ "kind", string "id"; "id", string id ] in
  let body destination comment =
    `Assoc [ "format", string "masc.design-flow/v1"; "design", string "slow-bread";
             "draft", `Int 1; "frame", string "390"; "name", string name;
             "steps", `List [
               `Assoc [ "kind", string "open"; "target", target "menu"; "label", string "펼치기" ];
               `Assoc [ "kind", string "go"; "target", target "loaf"; "label", string "고르기";
                        "to", `Int destination; "motion", string "slide"; "comment", string comment ] ] ] in
  let change previous flow = [ "previous", `Int previous; "flow", flow ] in
  let save previous flow =
    let result = confirms Call.May_change run Argument_shape.anything "save_flow" (change previous flow) in
    get "revision" result in
  let refused ?(at = run) fields =
    let status, _, does_ = operates at (action "save_flow" fields) in
    check "rejected" "failed_before_effect" status;
    is "no effect" true (does_ = Some Call.Reads_only) in
  let second = body 2 "가격은 이미 나옵니다" in
  let narrow = start ~sw ~max_reply_bytes:1_000 folder in
  let oversized = change 0 (body 2 (String.make 1_000 'a')) in
  refused ~at:narrow oversized;
  is "a Keeper cannot store an unreadable flow either" true (call narrow "design_flow" oversized).refused;
  refused (change 0 (body 3 words));
  refused (change 0 (`Assoc [ "format", string "other" ]));
  is "new" true (save 0 first = `Int 1);
  is "same change after a lost answer" true (save 0 first = `Int 1);
  refused (change 0 second);
  let reader enabled =
    ignore (changes run Argument_shape.(closed Board.readers) "reader"
              [ "keeper", string "sign-painter"; "enabled", `Bool enabled ] : string list) in
  let read address = [ "of", string address; "what", string "flows" ] in
  let as_guest () = call ~keeper:"sign-painter" run "design_read" (read "slow-bread/1") in
  let as_writer () = call ~keeper:"sign-painter" run "design_flow" (change 1 second) in
  is "closed" true (as_guest ()).refused;
  is "cannot change" true (as_writer ()).refused;
  reader true;
  has (as_guest ()).text words;
  is "shared Keeper can save" false (as_writer ()).refused;
  reader false;
  is "revoked" true (as_guest ()).refused;
  is "even a retry needs access" true (as_writer ()).refused;
  refused (change 0 first);
  let again = start ~sw folder in
  let index draft =
    reads again Argument_shape.anything "flows" (show [ "draft", `Int draft ]) |> get "entries" |> list_of in
  is "another draft" true (index 2 = []);
  is "no writes from refusals or retries" true (List.map (get "revision") (index 1) = [ `Int 2; `Int 1 ]);
  let one revision =
    reads again Argument_shape.anything "flow"
      (show [ "draft", `Int 1; "name", string name; "revision", `Int revision ]) in
  is "the file the dashboard imports survives a restart" true (Yojson.Safe.equal (one 1) example);
  is "the Keeper revision is a separate file" true (Yojson.Safe.equal (get "flow" (one 2)) second);
  (* Read an old page as a collaborator saves another revision. *)
  let write previous =
    is "new revision" true (save previous (body 2 (string_of_int previous)) = `Int (previous + 1)) in
  let history = 25 in
  for previous = 2 to history - 1 do write previous done;
  let read_page at extra = reads at Argument_shape.anything "flows" (show (("draft", `Int 1) :: extra)) in
  let latest = read_page again [] in
  write history;
  let older = read_page again [ "before", get "next_before" latest ] in
  let listed result = list_of (get "entries" result) |> List.map (get "revision") in
  is "concurrent save does not shift older rows" true
    (listed latest @ listed older = List.init history (fun i -> `Int (history - i)));
  let small = start ~sw ~max_reply_bytes:800 folder in
  let first_page = read_page small [] in
  is "a smaller reply fits fewer of the same names" true
    (List.length (listed first_page) < List.length (listed latest));
  let rec history_from result =
    let visible = listed result in
    match get "next_before" result with
    | `Null -> visible
    | `Int before when before > 0 ->
      let older = read_page small [ "before", `Int before ] in
      (match get "next_before" older with
       | `Int n when n >= before -> Alcotest.fail "history did not advance"
       | _ -> visible @ history_from older)
    | _ -> Alcotest.fail "invalid history cursor" in
  is "no revision lost to the byte budget" true
    (history_from first_page = List.init (history + 1) (fun i -> `Int (history + 1 - i)));
  let public = does again "design_release" [ "draft", string "slow-bread/1" ] in
  List.iter (fun (_, bytes) -> is "no comments in release" false
      (String_util.contains_substring bytes words)) public.files;
  List.iter (fun fields ->
      is "release does not reveal flows" true (call ~keeper:"stranger" again "design_read" fields).refused)
    [ read "slow-bread@1.0.0"; ("find", string words) :: read "slow-bread@1.0.0" ]

let a_refusal_is_an_answer ~sw folder =
  let run = two_drafts ~sw folder in
  let narrow = start ~sw ~max_reply_bytes:1_000 folder in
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
    "no pictures at all", run, action "pictures" [ "of", `List [] ];
    "the page of a draft that is not there", run, action "page" (show [ "draft", `Int 9 ]);
    "what comes after the end of a page", run, action "page" (show [ "draft", `Int 1; "from", `Int 1_000 ]);
    "a long answer", narrow, slow_bread;
    "no words", run, pin "say" (string " ");
    "words without an end", run, pin "say" (string (String.make 10_001 'a'));
    "a draft that is not there", run, pin "draft" (`Int 9);
    "a frame that is not there", run, pin "frame" (string "700");
    "a place beside the page", run, pin "x" (`Int 390);
    "a different picture at the same place", run, pin "picture" (string (Bytes.name "another picture"));
    "an element without a mark", run, pin "picked" (string "header.hero");
    "words that are not there", run, action "unpin" (show [ "id", `Int 7 ]);
    "a name with a blank", run, reader "sign-painter ";
    "a project that is not there", run, action "let_in" [ "project", string "동네 빵집"; "keeper", string "sign-painter" ];
    "whoever made it", run, reader "bakery" ];
  let { Board.pins; let_in; _ } = story run in
  is "nothing was kept" true (pins = [] && let_in = [])

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_board" [
    "the board reads", [
      Alcotest.test_case "the example" `Quick the_example_fits;
      test "questions and what became of them" questions_and_what_became_of_them;
      test "a line above the question" a_line_above_the_question;
      test "why it is asked" why_it_is_asked;
      test "a draft and its drawing" a_draft_and_its_drawing;
      test "a draft that has no picture" what_has_no_picture_is_drawn_by_itself;
      test "a long story in pages" a_long_story_comes_in_pages;
      test "a picture in pieces" a_picture_comes_in_pieces;
      test "several pictures at once" pictures_come_together;
      test "a page by its draft" a_page_comes_by_its_draft;
      test "what went out, with its files" what_went_out_comes_with_its_files;
      test "a refusal" a_refusal_is_an_answer ];
    "the operator", [
      test "takes the code of a draft, and nothing goes out" a_person_takes_the_code_of_a_draft;
      test "hears what becomes of the code" a_person_hears_what_becomes_of_the_code;
      test "looks without leaving words" looks_without_leaving_words;
      test "finds the engine awake" an_open_design_wakes_the_engine;
      test "compares the chosen render results" compares_the_chosen_render_results;
      test "checks cases for one render" checks_cases_for_one_render;
      test "leaves words at a place" words_stay_at_their_place;
      test "leaves words about the element that was picked there" words_are_about_what_was_picked;
      test "leaves words on a question that a Keeper ends" whoever_ends_a_question_hears_what_was_left_on_it;
      test "sees what other Keepers say, and whom a Keeper let in" another_keeper_says_what_it_sees;
      test "pins keep the picture a person saw" only_the_original_picture_identifies_an_element;
      test "a new drawing cannot explain a note on an old vote" a_vote_keeps_its_own_picture;
      test "waits for nothing" words_wait_for_nothing;
      test "can write a lot" the_longest_words_have_room;
      test "shares an implementation on one draft" implementation_belongs_to_one_draft;
      test "keeps product code links with their private element" private_element_sources;
      test "a flow waits for a drawing at its start and destination" (drawing_before_flow ~fail:false);
      test "a failed drawing cannot enter a saved flow" (drawing_before_flow ~fail:true);
      test "records private flow versions between the board and Keepers" private_flows;
      test "lets a Keeper in" a_keeper_is_let_in ] ]
