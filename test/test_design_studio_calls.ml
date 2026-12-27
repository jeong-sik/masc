(* masc.design_studio_worker as the host calls it, with an engine that is
   played: what a Keeper said is kept before anything is drawn and makes one
   draft, a refusal keeps nothing, looking changes nothing, and a long answer
   can be read to its end. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let numbers = Alcotest.(check (list int))

(* -- What was said is kept. -- *)

let a_draft_is_kept_before_it_is_drawn ~sw folder =
  let run = start ~sw folder in
  holding "draw" run;
  let told = after_ten_seconds ~sw run "design_draw" first in
  Alcotest.(check bool) "it is kept, and is being drawn" false told.refused;
  has told.text "slow-bread/1";
  let restarted = start ~sw folder in
  numbers "it is there" [ 1 ] (kept restarted);
  let again = call restarted "design_draw" first in
  texts "the same call to the next run draws it" [ "glance of " ^ page ^ " at 390" ] again.pictures;
  numbers "and makes no other one" [ 1 ] (kept restarted);
  answers run.played (last run.played).id (`Assoc []); settle ()

let the_same_call_makes_one_draft ~sw folder =
  let run = start ~sw folder in
  let told = call run "design_draw" first in
  Alcotest.(check bool) "it is kept" false told.refused;
  let other_words = call run "design_draw" (("see", `List [ string "1440" ]) :: List.rev first) in
  texts "what it wants to see is no part of it" [ "glance of " ^ page ^ " at 1440" ] other_words.pictures;
  numbers "one draft" [ 1 ] (kept run);
  let change = edit [ swap "느린" "바쁜" ] in
  ignore (call run "design_edit" change : told);
  ignore (call (start ~sw folder) "design_edit" change : told);
  numbers "an edit is one, too" [ 2; 1 ] (kept run);
  ignore (call run "design_edit" (edit [ swap "느린" "빠른" ]) : told);
  numbers "another edit is another one" [ 3; 2; 1 ] (kept run)

let a_refusal_keeps_nothing ~sw folder =
  let run = start ~sw folder in
  let without key = List.remove_assoc key first and with_ key value = (key, value) :: List.remove_assoc key first in
  let refused ?keeper tool arguments = (call ?keeper run tool arguments).refused in
  let all_are_refused calls = List.iteri (fun n (tool, arguments) ->
      Alcotest.(check bool) (Printf.sprintf "%s %d" tool n) true (refused tool arguments)) calls in
  all_are_refused [
    "design_draw", without "brief"; "design_draw", List.remove_assoc "foundation" (without "page");
    "design_draw", with_ "foundation" (string "paper is white");
    "design_draw", with_ "see" (`List [ string "700" ]);
    "design_draw", with_ "pictures" (`List [ `Assoc [ "name", string "loaf.webp"; "file", string "loaf.webp" ] ]);
    "design_draw", with_ "from" (`Int 1);
    "design_draw", with_ "colour" (string "red");
    "design_edit", edit [ swap "느린" "바쁜" ];
    "design_undo", [] ];
  numbers "no draft" [] (kept run);
  Alcotest.(check bool) "the name is free, and no pictures need no folder" false
    (refused "design_draw" (with_ "pictures" (`List [])));
  all_are_refused [
    "design_edit", edit []; "design_edit", edit [ swap "빠른" "바쁜" ]; "design_edit", edit [ swap "느린" "느린" ];
    "design_edit", edit [ "foundation", string "paper white" ];
    "design_edit", edit [ "foundation", string "title.size = 1\ntitle-size = 2" ];
    "design_edit", edit [ "take", `Assoc [ "colour", string "slow-bread/7" ] ];
    "design_edit", edit ~draft:"slow-bread/7" [ swap "느린" "바쁜" ] ];
  Alcotest.(check bool) "somebody who was not let in" true
    (refused ~keeper:"sign-painter" "design_edit" (edit [ swap "느린" "바쁜" ]));
  Alcotest.(check bool) "nor under the same name" true (refused ~keeper:"sign-painter" "design_draw" first);
  numbers "one draft" [ 1 ] (kept run)

let a_design_comes_with_its_first_draft ~sw folder =
  let run = start ~sw folder in
  let sql text = ok (Store.write run.kit.store (fun db -> Store.add db text [])) in
  sql "CREATE TRIGGER no_room BEFORE INSERT ON drafts BEGIN SELECT RAISE(ABORT, 'the disk is full'); END";
  Alcotest.(check bool) "its draft cannot be kept" true (call run "design_draw" first).refused;
  sql "DROP TRIGGER no_room";
  Alcotest.(check bool) "so there is no design" true
    (ok (Store.read run.kit.store (fun db -> Designs.open_to db ~keeper:"bakery")) = []);
  Alcotest.(check bool) "and anybody can have the name" false (call run ~keeper:"sign-painter" "design_draw" first).refused;
  numbers "from its first number on" [ 1 ] (kept run)

let pictures_come_out_of_the_shared_folder ~sw folder =
  let shared = Filename.concat folder "shared" and gif = "GIF89a and what is on it" in
  Sys.mkdir shared 0o700;
  List.iter (fun (name, bytes) ->
      Out_channel.with_open_bin (Filename.concat shared name) (fun out -> output_string out bytes))
    [ "loaf.gif", gif; "notes.txt", "no picture" ];
  let run = start ~sw folder ~shared in
  let with_files files =
    let one (name, file) = `Assoc [ "name", string name; "file", string file ] in
    call run "design_draw" (("pictures", `List (List.map one files)) :: first) in
  List.iter (fun (what, files) -> Alcotest.(check bool) what true (with_files files).refused) [
    "two with one name", [ "loaf.gif", "loaf.gif"; "loaf.gif", "loaf.gif" ];
    "a file that is not there", [ "loaf.gif", "bread.gif" ];
    "a file that is no picture", [ "loaf.gif", "notes.txt" ];
    "a file of somewhere else", [ "loaf.gif", "../kept" ] ];
  numbers "nothing is kept" [] (kept run);
  Alcotest.(check bool) "one that is there" false (with_files [ "loaf.gif", "loaf.gif" ]).refused;
  List.iter (fun (draft : Drafts.t) ->
      texts "its bytes are kept with the draft" [ gif ]
        (List.map (fun (picture : Words.picture) -> ok (Bytes.get run.kit.kept picture.bytes))
           (ok (Words.get run.kit.kept draft.words)).pictures)) (drafts run);
  numbers "one draft" [ 1 ] (kept run)

let woff2 = "wOF2\x00\x01\x00\x00\x00\x00\x00\x30\x00\x01\x00\x00" ^ String.make 32 '\000'

let fonts_come_out_of_the_shared_folder ~sw folder =
  let shared = Filename.concat folder "shared" in
  let bad_woff2 = "wOF2\x00\x01\x00\x00\x00\x00\x00\x40\x00\x01\x00\x00" ^ String.make 32 '\000' in
  let ttf = "\x00\x01\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00" ^ String.make 16 '\000' in
  let otf = "OTTO\x00\x01\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00" ^ String.make 16 '\000' in
  Sys.mkdir shared 0o700;
  List.iter (fun (name, bytes) ->
      Out_channel.with_open_bin (Filename.concat shared name) (fun out -> output_string out bytes))
    [ "pretendard.woff2", woff2; "bad.woff2", bad_woff2; "pretendard-bold.ttf", ttf; "suit.otf", otf;
      "notes.txt", "no font" ];
  let run = start ~sw folder ~shared in
  let entry ?weight ?italic family file =
    `Assoc (
      [ "family", string family; "file", string file ]
      @ Option.to_list (Option.map (fun w -> "weight", string w) weight)
      @ Option.to_list (Option.map (fun it -> "italic", `Bool it) italic)) in
  let with_fonts entries = call run "design_draw" (("fonts", `List entries) :: first) in
  List.iter (fun (what, entries) -> Alcotest.(check bool) what true (with_fonts entries).refused) [
    "two with one face", [ entry "Pretendard" "pretendard.woff2"; entry "pretendard" "pretendard.woff2" ];
    "a file that is not there", [ entry "Pretendard" "missing.woff2" ];
    "a file that is no font", [ entry "Pretendard" "notes.txt" ];
    "a corrupt woff2 header", [ entry "Pretendard" "bad.woff2" ];
    "a file of somewhere else", [ entry "Pretendard" "../kept" ];
    "a reserved generic family", [ entry "serif" "pretendard.woff2" ];
    "an unsafe family name", [ entry "Bad\"; }" "pretendard.woff2" ];
    "a descending weight range", [ entry ~weight:"700 400" "Pretendard" "pretendard.woff2" ] ];
  numbers "nothing is kept" [] (kept run);
  let valid = [
    entry ~weight:"45 920" "Pretendard" "pretendard.woff2";
    entry ~weight:"700" "Pretendard" "pretendard-bold.ttf";
    entry ~weight:"400" ~italic:true "SUIT" "suit.otf" ] in
  Alcotest.(check bool) "valid woff2, ttf and otf" false (with_fonts valid).refused;
  let stored_fonts n =
    let draft = List.find (fun (d : Drafts.t) -> d.n = n) (drafts run) in
    (ok (Words.get run.kit.kept draft.words)).fonts in
  texts "their bytes are kept with the draft" [ woff2; ttf; otf ]
    (List.map (fun (font : Words.font) -> ok (Bytes.get run.kit.kept font.bytes)) (stored_fonts 1));
  texts "their media types are detected from magic bytes" [ "font/woff2"; "font/ttf"; "font/otf" ]
    (List.map (fun (font : Words.font) -> font.media) (stored_fonts 1));
  Alcotest.(check bool) "from inherits fonts" false
    (call run "design_draw" [ "design", string "slow-bread"; "page", string "<p>빵</p>"; "from", `Int 1 ]).refused;
  texts "inherited fonts stay the same" [ "Pretendard"; "Pretendard"; "SUIT" ]
    (List.map (fun (font : Words.font) -> font.family) (stored_fonts 2));
  numbers "two drafts" [ 2; 1 ] (kept run)

(* Without a shared folder. *)
let files_that_masc_keeps_come_with_the_call ~sw folder =
  let run = start ~sw folder and gif = "GIF89a and what is on it" in
  let stored bytes = [ "artifact", string (Bytes.name bytes) ] in
  let draw ~along picture font =
    let files = List.map (fun bytes -> Bytes.name bytes, bytes) along in
    call ~files run "design_draw" (
      ("pictures", `List [ `Assoc (("name", string "loaf.gif") :: picture) ])
      :: ("fonts", `List [ `Assoc (("family", string "Rye Brand") :: font) ]) :: first) in
  let along = [ gif; woff2 ] in
  List.iter (fun (what, told) -> Alcotest.(check bool) what true told.refused) [
    "a picture that is no file at all", draw ~along [] (stored woff2);
    "a font that is two files", draw ~along (stored gif) (("file", string "rye.woff2") :: stored woff2);
    "a font that masc did not send along", draw ~along:[ gif ] (stored gif) (stored woff2);
    "a font in the place of a picture", draw ~along (stored woff2) (stored woff2) ];
  numbers "nothing is kept" [] (kept run);
  Alcotest.(check bool) "one of each" false (draw ~along (stored gif) (stored woff2)).refused;
  let its_files (draft : Drafts.t) =
    let words = ok (Words.get run.kit.kept draft.words) in
    List.map (fun (picture : Words.picture) -> picture.bytes) words.pictures
    @ List.map (fun (font : Words.font) -> font.bytes) words.fonts in
  texts "their bytes are kept with the draft" [ gif; woff2 ]
    (List.map (fun bytes -> ok (Bytes.get run.kit.kept bytes)) (List.concat_map its_files (drafts run)))

let a_page_is_kept_without_the_engine ~sw folder =
  let broken = start ~sw folder ~begins:(fun _ () -> Error "node is not on PATH") in
  let told = call broken "design_draw" (List.remove_assoc "foundation" first) in
  Alcotest.(check bool) "it is kept" false told.refused;
  has told.text "Only the operator can mend that";
  numbers "it is there" [ 1 ] (kept broken);
  let mended = start ~sw folder in
  texts "and is drawn when there is one" [ "glance of " ^ page ^ " at 390" ]
    (call mended "design_look" [ "of", `List [ string "slow-bread/1" ] ]).pictures

let an_engine_that_is_slow_to_start_loses_nothing ~sw folder =
  let there, comes = Eio.Promise.create () in
  let run = start ~sw folder ~begins:(fun played () -> Eio.Promise.await there; Design_studio_played.start played ()) in
  let told = after_ten_seconds ~sw run "design_draw" first in
  Alcotest.(check bool) "nobody has read its foundation" true told.refused;
  has told.text "still starting";
  numbers "so nothing is kept" [] (kept run);
  let told = after_ten_seconds ~sw run "design_draw" (List.remove_assoc "foundation" first) in
  Alcotest.(check bool) "a page without one is kept" false told.refused;
  numbers "and drawn later" [ 1 ] (kept run);
  Eio.Promise.resolve comes ();
  texts "when the engine is there" [ "glance of " ^ page ^ " at 390" ]
    (call run "design_look" [ "of", `List [ string "slow-bread/1" ] ]).pictures;
  Alcotest.(check bool) "and the same call is taken" false (call run "design_draw" first).refused;
  numbers "for the next draft" [ 2; 1 ] (kept run)

(* -- Together. The host lets in one call at a time. -- *)

let a_call_waits_for_ten_seconds_in_all ~sw folder =
  let run = start ~sw folder in
  let knows = run.played.reply in
  run.played.reply <- (fun _ -> Waits);
  let answer = later ~sw (fun () -> call run "design_draw" first) in
  pass run.clock 6.;
  let asked = last run.played in
  (match knows asked with
   | Answers what_it_read -> answers run.played asked.id what_it_read; settle ()
   | Refuses _ | Waits -> Alcotest.fail "it is not about the foundation");
  numbers "six seconds for its foundation" [ 1 ] (kept run);
  Alcotest.(check bool) "it waits for its drawing" true (Option.is_none (answer ()));
  pass run.clock 4.;
  Alcotest.(check bool) "but not for ten more" true (Option.is_some (answer ()))

let two_keepers_go_on_from_one_draft ~sw folder =
  let run = start ~sw folder in
  ignore (call run "design_draw" first : told);
  ok (Store.write run.kit.store (fun db ->
      Designs.let_in db ~design:"slow-bread" ~keeper:"sign-painter" ~now:1. true));
  holding "draw" run;
  let edited keeper new_ = (after_ten_seconds ~sw run ~keeper "design_edit" (edit [ swap "느린" new_ ])).text in
  let one = edited "bakery" "바쁜" in
  let other = edited "sign-painter" "빠른" in
  texts "both are kept while the first is still being drawn, each with its number"
    [ "3 of 1 by sign-painter"; "2 of 1 by bakery"; "1 of 0 by bakery" ]
    (List.map (fun (draft : Drafts.t) ->
         Printf.sprintf "%d of %d by %s" draft.n (Option.value draft.parent ~default:0) draft.who) (drafts run));
  has one "slow-bread/2"; has other "slow-bread/3"; has other "slow-bread/2"

let what_is_left_out_is_as_before ~sw folder =
  let run = start ~sw folder in
  let words n = match ok (Store.read run.kit.store (fun db -> Drafts.find db ~design:"slow-bread" n)) with
    | Some draft -> ok (Words.get run.kit.kept draft.words)
    | None -> Alcotest.failf "no draft %d" n in
  let written n = Option.fold (words n).foundation ~none:"nothing" ~some:Foundation.text in
  ignore (call run "design_draw" (("frames", `List [ string "700" ]) :: first) : told);
  ignore (call run "design_draw" [ "design", string "slow-bread"; "page", string "<p>빵</p>"; "from", `Int 1 ] : told);
  check "the foundation of the draft that it goes on from" (written 1) (written 2);
  check "and its frames" "700" (String.concat " " (List.hd (drafts run)).frames);
  ignore (call run "design_draw" [ "design", string "slow-bread"; "page", string "<p>빵</p>" ] : told);
  check "none without that" "nothing" (written 3);
  ignore (call run "design_edit" (edit [ "foundation", string "paper = #eee" ]) : told);
  ignore (call run "design_edit" (edit ~draft:"slow-bread/2" [ "take", `Assoc [ "colour", string "slow-bread/4" ] ]) : told);
  check "a line that is changed, and a facet that is taken" (written 4) (written 5);
  has (written 5) "paper = #eee"; has (written 5) "ink = #000"; has (written 5) "keep sizes <= 4"

(* A Keeper can write a value where the page has the name of it. By the
   foundation of the draft that is changed the engine finds that text. *)
let an_edit_takes_the_foundation_along ~sw folder =
  let run = start ~sw folder in
  let along design foundation =
    let others = List.filter (fun (key, _) -> not (List.mem key [ "design"; "foundation" ])) first in
    ignore (call run "design_draw" (("design", string design) :: ("foundation", string foundation) :: others) : told);
    let change = [ "foundation", string "paper = #eee"; swap "느린" "바쁜" ] in
    ignore (call run "design_edit" (edit ~draft:(design ^ "/1") change) : told);
    get "decided" (List.find (fun asked -> String.equal asked.ask "edit") run.played.heard).question in
  let decided = along "slow-bread" "paper = #fff\nink = #000" in
  texts "as it was before the change" [ "paper = #fff"; "ink = #000" ]
    (List.map (fun line -> text_of (get "text" line)) (list_of (get "lines" (get "foundation" decided))));
  texts "with its names in order" [ "ink"; "paper" ]
    (List.sort String.compare (List.map text_of (list_of (get "order" decided))));
  Alcotest.(check bool) "nothing of one with a flaw" true
    (along "loose-bread" "title.size = 1\ntitle-size = 2" = `Null)

(* -- Answers. -- *)

(* The engine tells what became of a page that was typed anew under the name <page>. *)
let a_page_typed_anew_was_asked_for ~sw folder =
  let run = start ~sw folder in
  let knows = run.played.reply in
  let change key because say =
    `Assoc [ "key", string key; "because", `List (List.map string because); "say", string say ] in
  run.played.reply <- (fun asked -> match asked.ask with
    | "differ" ->
      let changes = [ change "<page>" [] "the page was typed anew";
                      change "e1 place" [ "<page>" ] "e1 moved down by 26px" ] in
      Answers (`Assoc [ "changes", `List changes; "same", `List [] ])
    | _ -> knows asked);
  ignore (does run "design_draw" first : told);
  let anew = does run "design_draw" [ "design", string "slow-bread"; "page", string "<p>빵</p>"; "from", `Int 1 ] in
  has anew.text "also, not asked for: nothing";
  has anew.text "so\n  e1 moved down by 26px\nyou changed\n  the page was typed anew"

(* What an engine writes down about a drawing is for itself. The next one can
   write it in another way, and cannot read what it did not write. *)
let another_engine_draws_what_it_compares ~sw folder =
  let old = start ~sw folder in
  ignore (does old "design_draw" first : told);
  ignore (does old "design_edit" (edit [ swap "느린" "바쁜" ]) : told);
  let run = start ~sw folder in
  run.played.engine <- "engine-2";
  let knows = run.played.reply and wrote = ref [] in
  let facts shown = text_of (get "facts" shown) in
  run.played.reply <- (fun asked -> match asked.ask, knows asked with
    | "draw", Answers drawn ->
      wrote := List.map facts (list_of (get "frames" drawn)) @ !wrote;
      Answers drawn
    | "differ", answer ->
      let of_both = List.concat_map (fun side -> list_of (get side asked.question)) [ "before"; "after" ] in
      if List.for_all (fun name -> List.mem (text_of name) !wrote) of_both then answer else Refuses "fault"
    | _, answer -> answer);
  let report () = (does run "design_read" [ "of", string "slow-bread/2"; "what", string "report" ]).text in
  let asks () = List.rev_map (fun asked -> asked.ask) run.played.heard in
  Alcotest.(check bool) "it is held against the draft before it" false
    (String_util.contains_substring (report ()) "cannot be held against");
  texts "both are drawn by the engine that compares them" [ "draw"; "draw"; "differ" ] (asks ());
  ignore (report () : string);
  texts "and once is enough" [ "draw"; "draw"; "differ"; "differ" ] (asks ())

let an_upgrade_during_a_comparison ~sw folder =
  ignore (two_drafts ~sw folder : run);
  let run = start ~sw folder in
  let report () = does run "design_read" [ "of", string "slow-bread/2"; "what", string "report" ] in
  let knows = run.played.reply in
  holding "differ" run;
  let pending = later ~sw report in
  let requests () = List.rev_map (fun (request : asked) -> request.run, request.ask) run.played.heard in
  let check_requests = Alcotest.(check (list (pair int string))) in
  check_requests "the old engine has both measurements" [ 1, "differ" ] (requests ());
  run.played.engine <- "engine-2";
  run.played.reply <- knows;
  ends run.played;
  Alcotest.(check bool) "the report can be requested again" true (Option.is_some (pending ()));
  check_requests "the replacement did not read the old measurements" [ 1, "differ" ] (requests ());
  ignore (report () : told);
  check_requests "the next report measures both drafts before comparing"
    [ 1, "differ"; 2, "draw"; 2, "draw"; 2, "differ" ] (requests ());
  numbers "the drafts were not edited" [ 2; 1 ] (kept run)

let lines = String.split_on_char '\n'

(* The call that an answer ends with, when there is more to read. *)
let further text =
  let last = List.hd (List.rev (lines text)) in
  match String_util.find_substring last "design_read {" with
  | None -> None
  | Some at ->
    match Yojson.Safe.from_string (String.sub last (at + 12) (String.length last - at - 12)) with
    | `Assoc arguments -> Some (last, arguments)
    | _ -> Alcotest.fail "a call without arguments"

(* What the engine writes down of each frame as it is read out. *)
let reads_out folder run texts =
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  let with_heard shown : Yojson.Safe.t = match shown, List.assoc_opt (text_of (get "frame" shown)) texts with
    | `Assoc members, Some text ->
      `Assoc (("heard", string (ok (Bytes.put drawn text))) :: List.remove_assoc "heard" members)
    | _ -> Alcotest.fail "a frame that nobody asked for" in
  run.played.reply <- (fun asked -> match asked.ask, knows asked with
    | "draw", Answers (`Assoc members as answer) ->
      let frames = List.map with_heard (list_of (get "frames" answer)) in
      Answers (`Assoc (("frames", `List frames) :: List.remove_assoc "frames" members))
    | _, answer -> answer)

(* Many pages are read out alike at every width. *)
let what_is_heard_alike_is_told_once ~sw folder =
  let run = start ~sw folder in
  let narrow = "e1 heading 1 \"느린빵\"" and wide = "e1 heading 1 \"느린빵, 연남동\"" in
  let row = "e2 row e3 link \"예약하기\" | \"금요일\"" in
  reads_out folder run [ "390", narrow; "700", narrow; "1440", wide ^ "\n  " ^ row ];
  ignore (does run "design_draw" (("frames", `List (List.map string [ "390"; "700"; "1440" ])) :: first) : told);
  let read arguments = lines (does run "design_read" arguments).text in
  let heard more = read (("of", string "slow-bread/1") :: ("what", string "heard") :: more) in
  let element mark = read [ "of", string ("slow-bread/1#" ^ mark) ] in
  let that_say text = List.filter (fun line -> String_util.contains_substring line text) in
  let times lines = List.map (fun text -> List.length (that_say text lines)) [ narrow; wide; row ] in
  numbers "each text once" [ 1; 1; 1 ] (times (heard []));
  let heading = element "e1" in
  numbers "and each line of an element" [ 1; 1; 0 ] (times heading);
  let with_their_frames lines =
    List.iter (fun (text, frames) -> List.iter (has (String.concat " " (that_say text lines))) frames)
      [ narrow, [ "390"; "700" ]; wide, [ "1440" ] ] in
  List.iter with_their_frames [ heading; heard [ "find", string "느린빵" ] ];
  numbers "a link in a row is told with its row" [ 0; 0; 0 ] (times (element "e3"))

(* The text of a draft, put together from as many answers as it takes. *)
let rec read_on run arguments ~from =
  let { text; refused; _ } = call run "design_read" arguments in
  Alcotest.(check bool) "it is an answer" false refused;
  Alcotest.(check bool) "of a length that every client takes" true (String.length text <= Reply.most);
  Alcotest.(check bool) "with whole letters" true (String.is_valid_utf_8 text);
  let body = String.sub text (String.index text '\n' + 1) (String.length text - String.index text '\n' - 1) in
  match further text with
  | None -> body
  | Some (last, next) ->
    let further = match get "from" (`Assoc next) with `Int further -> further | _ -> Alcotest.fail "from nowhere" in
    let shown = String.sub body 0 (String.length body - String.length last - 1) in
    (* The line break that it was cut at goes without saying. *)
    let shown = if further - from > String.length shown then shown ^ "\n" else shown in
    Alcotest.(check int) "it goes on where it stopped" (further - from) (String.length shown);
    shown ^ read_on run next ~from:further

let a_long_text_is_read_to_its_end ~sw folder =
  let run = start ~sw folder in
  let lines = String.concat "\n" (List.init 700 (fun n -> Printf.sprintf "<p>%d번째 줄, 천천히 구운 빵</p>" n)) in
  let one_line = String.concat " " (List.init 3000 (fun _ -> "느린빵")) in
  let note = String.concat " " (List.init 70 (fun _ -> "천천히 구운")) in
  List.iteri (fun n text ->
      let anew = ("note", string note) :: ("page", string text) :: List.remove_assoc "page" first in
      ignore (call run "design_draw" anew : told);
      let address = Printf.sprintf "slow-bread/%d" (n + 1) in
      check "all of it" text (read_on run [ "of", string address; "what", string "page" ] ~from:0);
      let whole = (call run "design_read" [ "of", string address ]).text in
      Alcotest.(check bool) "beside other things, too" true (String.length whole <= Reply.most);
      has whole note;
      has whole (Printf.sprintf "design_read {\"of\":\"%s\",\"what\":\"page\",\"from\":" address);
      has whole "ink = #000") [ lines; one_line ]

let the_places_of_some_words_are_found ~sw folder =
  let run = start ~sw folder in
  let row n = Printf.sprintf "<p>%d번째 줄, 천천히 구운 빵</p>" n in
  let rows = List.init 700 row in
  let one_line = String.concat " " (List.init 3000 (fun n -> if n = 1500 then "호밀빵" else "느린빵")) in
  let text = String.concat "\n" (rows @ [ one_line ]) in
  ignore (does run "design_draw" (("page", string text) :: List.remove_assoc "page" first) : told);
  let page more = ("of", string "slow-bread/1") :: ("what", string "page") :: more in
  let read arguments =
    let { text; _ } = does run "design_read" arguments in
    Alcotest.(check bool) "of a length that every client takes" true (String.length text <= Reply.most);
    text in
  let find words = page [ "find", string words ] in
  (match lines (read (find "699번째")) with
   | [ _; line ] ->
     has line (row 699);
     (match Scanf.sscanf_opt line "from %d:" Fun.id with
      | Some from -> has (read (page [ "from", `Int from ])) (":\n" ^ row 699)
      | None -> Alcotest.fail "from nowhere")
   | _ -> Alcotest.fail "more than its line");
  let around = read (find "호밀빵") in
  has around "느린빵 호밀빵 느린빵";
  Alcotest.(check bool) "of a long line only what is near" true (String.length around < 1_000);
  Alcotest.(check int) "words that are not there have no line" 1 (List.length (lines (read (find "식빵"))));
  (* What stands behind the place, on every line that was found. *)
  let said line = match String_util.find_substring line ": " with
    | Some at -> String.sub line (at + 2) (String.length line - at - 2)
    | None -> line in
  let rec all arguments =
    let text = read arguments in
    let found = List.map said (List.tl (lines text)) in
    match further text with
    | None -> found
    | Some (_, next) -> List.take (List.length found - 1) found @ all next in
  texts "each line once, in as many answers as it takes" rows (all (find "천천히"));
  Alcotest.(check bool) "only a text of a draft is searched" true
    (call run "design_read" [ "of", string "slow-bread"; "what", string "brief"; "find", string "빵집" ]).refused;
  List.iter (fun nothing ->
      Alcotest.(check bool) "a search for nothing is refused" true (call run "design_read" (find nothing)).refused)
    [ ""; "  " ]

let a_picture_without_room_is_named ~sw folder =
  let run = start ~sw folder ~max_reply_bytes:4_000 in
  let { text; pictures; _ } =
    does run "design_draw" (("page", string (String.make 6_000 'x')) :: List.remove_assoc "page" first) in
  texts "no picture" [] pictures;
  has text "design_look {\"of\":[\"slow-bread/1\"],\"frame\":\"390\"}"

let declares_observation_effects ~sw folder =
  let open Lane_addon_call_context in
  let port = List.find_opt (fun (tool : Mcp_protocol.Mcp_types.tool) ->
      String.equal tool.name effects_tool) Ports.all in
  (match port with
   | Some tool when supports_effects_tool tool.input_schema -> ()
   | _ -> Alcotest.fail "worker did not opt in to the effects port");
  let run = start ~sw folder in
  let response = State.answer run.worker effects_tool (Some (`Assoc [])) in
  let listed = List.map (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name) Ports.all in
  let effects = match response.structured_content with
    | Some json -> ok (effects_of_json ~listed json)
    | None -> Alcotest.fail "missing effects declaration" in
  List.iter (fun (name, expected) ->
      Alcotest.(check bool) name true (List.assoc_opt name effects = Some expected))
    [ "design_draw", May_change; "design_edit", May_change; "design_show", May_change;
      "design_release", May_change; "design_import", May_change; "design_read", Reads_only; "design_look", Reads_only ]

let a_closed_design_is_not_told_of ~sw folder =
  let run = start ~sw folder in
  let lets_in keeper design =
    ok (Store.write run.kit.store (fun db -> Designs.let_in db ~design ~keeper ~now:0. true)) in
  let hears () = String_util.contains_substring (call run "design_read" [ "of", string "slow-bread/1" ]).text "ferry-ticket" in
  ignore (call run "design_draw" first : told);
  lets_in "sign-painter" "slow-bread";
  let worn = [ "design", string "ferry-ticket"; "brief", string "배표"; "page", string page; "foundation", string "slow-bread/1" ] in
  ignore (call ~keeper:"sign-painter" run "design_draw" worn : told);
  Alcotest.(check bool) "in a design that is closed" false (hears ());
  lets_in "bakery" "ferry-ticket";
  Alcotest.(check bool) "and then open" true (hears ())

let looking_changes_nothing ~sw folder =
  let run = start ~sw folder in
  ignore (call run "design_draw" first : told);
  Alcotest.(check bool) "whoever draws brings fonts" true (asks run "fonts");
  let before = observed run in
  let drawn = Filename.concat folder "drawn" and restarted = start ~sw folder in
  List.iter (fun (tool, arguments) ->
      Fs_compat.remove_tree drawn;
      let told = call restarted tool arguments in
      if told.refused then Alcotest.fail told.text) [
    "design_read", []; "design_read", [ "of", string "slow-bread" ]; "design_read", [ "of", string "slow-bread/1" ];
    "design_read", [ "of", string "slow-bread/1#e1" ];
    "design_read", [ "of", string "slow-bread/1"; "what", string "report" ];
    "design_look", [ "of", `List [ string "slow-bread/1" ]; "frame", string "1440" ];
    "design_look", [ "of", `List [ string "slow-bread/1"; string "slow-bread/1#e1" ] ] ];
  Alcotest.(check bool) "whoever looks draws what is gone" true (asks restarted "draw");
  Alcotest.(check bool) "and brings no font" false (asks restarted "fonts");
  numbers "no other draft" [ 1 ] (kept run);
  Alcotest.(check bool) "and the lanes show what they showed" true (before = observed run);
  ignore (call run "design_edit" (edit [ swap "느린" "바쁜" ]) : told);
  Alcotest.(check bool) "until there is another draft" false (before = observed run)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_calls" [
    "what was said", [
      test "is kept before it is drawn" a_draft_is_kept_before_it_is_drawn;
      test "makes one draft" the_same_call_makes_one_draft;
      test "is not kept when it is refused" a_refusal_keeps_nothing;
      test "is kept as a design with its first draft" a_design_comes_with_its_first_draft;
      test "has its pictures" pictures_come_out_of_the_shared_folder;
      test "has its fonts" fonts_come_out_of_the_shared_folder;
      test "has files that masc keeps" files_that_masc_keeps_come_with_the_call;
      test "is kept without the engine" a_page_is_kept_without_the_engine;
      test "is not lost while the engine starts" an_engine_that_is_slow_to_start_loses_nothing ];
    "together", [
      test "a call waits for ten seconds in all" a_call_waits_for_ten_seconds_in_all;
      test "two Keepers go on from one draft" two_keepers_go_on_from_one_draft;
      test "what is left out is as before" what_is_left_out_is_as_before;
      test "an edit takes the foundation along" an_edit_takes_the_foundation_along ];
    "answers", [
      test "a page that was typed anew was asked for" a_page_typed_anew_was_asked_for;
      test "another engine draws what it compares" another_engine_draws_what_it_compares;
      test "an upgrade during comparison leaves both drafts available" an_upgrade_during_a_comparison;
      test "what is heard alike is told once" what_is_heard_alike_is_told_once;
      test "a long text is read to its end" a_long_text_is_read_to_its_end;
      test "the places of some words are found" the_places_of_some_words_are_found;
      test "a picture without room is named" a_picture_without_room_is_named;
      test "declares observation effects" declares_observation_effects;
      test "a closed design is not told of" a_closed_design_is_not_told_of;
      test "looking changes nothing" looking_changes_nothing ] ]
