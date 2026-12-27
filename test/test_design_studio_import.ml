(* masc.design_studio_worker, what was made elsewhere: it becomes a draft with a
   foundation, what did not come along is kept with it, and nothing is kept of
   what cannot be read. A picture only tells its colours. A Keeper brings it to
   a design by name. A person brings it to the board, and it begins a design. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Board = Design_studio_board_shapes

let is what expected found = Alcotest.(check bool) what expected found
let numbers = Alcotest.(check (list int))

let house ?(from = "page") given =
  [ "design", string "house"; "brief", string "가게의 옛 화면에서"; "from", string from ] @ given
let a_page = "text", string page
let a_file = "file", string "house.css"

let drafts run = ok (Store.read run.kit.store (fun db -> Drafts.of_design db "house"))
let made run = List.map (fun (draft : Drafts.t) -> draft.n) (drafts run)
let lifts run = List.length (List.filter (fun asked -> String.equal asked.ask "lift") run.played.heard)
let imports run arguments = does run "design_import" arguments

let a_page_becomes_a_draft ~sw folder =
  let run = start ~sw folder in
  let told = imports run (house [ a_page ]) in
  has told.text "It has two colours.";
  Alcotest.(check int) "it is seen" 1 (List.length told.pictures);
  let holds more part = has (does run "design_read" (("of", string "house/1") :: more)).text part in
  holds [] "read off a page";
  List.iter (fun (what, part) -> holds [ "what", string what ] part)
    [ "page", page; "foundation", "paper = #fff"; "losses", "--gone" ];
  let later = start ~sw folder in
  has (imports later (house [ a_page ])).text "It has two colours.";
  Alcotest.(check int) "the same call reads nothing again" 0 (lifts later);
  numbers "and is the same draft" [ 1 ] (made later)

let a_foundation_comes_without_a_page ~sw folder =
  let run = start ~sw folder in
  Alcotest.(check (list string)) "it is drawn without one" [ "glance of  at 390" ]
    (imports run (house ~from:"css" [ "text", string ":root { --paper: #fff }" ])).pictures;
  let worn = [ "design", string "house"; "page", string page; "foundation", string "house/1" ] in
  ignore (does run "design_draw" worn : told);
  Alcotest.(check (list (option string))) "a page wears it" [ Some "house/1"; None ]
    (List.map (fun (draft : Drafts.t) -> draft.wears) (drafts run))

(* The worker, and what hands over a file that holds this. *)
let with_a_shared_folder ~sw folder =
  let shared = Filename.concat folder "shared" in
  Sys.mkdir shared 0o700;
  start ~sw folder ~shared,
  fun text -> Out_channel.with_open_bin (Filename.concat shared "house.css") (fun out -> output_string out text)

let a_file_is_what_is_in_it ~sw folder =
  let run, hands_over = with_a_shared_folder ~sw folder in
  let import text = hands_over text; ignore (imports run (house ~from:"css" [ a_file ]) : told) in
  import ":root { --paper: #fff }";
  import ":root { --paper: #fff }";
  numbers "one text is one draft" [ 1 ] (made run);
  import ":root { --paper: #eee }";
  numbers "another text is another one" [ 2; 1 ] (made run)

let a_picture_makes_no_draft ~sw folder =
  let run, hands_over = with_a_shared_folder ~sw folder in
  hands_over "points";
  has (imports run (house ~from:"picture" [ a_file ])).text "For paper: #f3ead9";
  is "a text is none" true (call run "design_import" (house ~from:"picture" [ a_page ])).refused;
  numbers "nothing is kept" [] (made run)

let a_slow_one_is_read_once ~sw folder =
  let run = start ~sw folder in
  holding "lift" run;
  let told = after_ten_seconds ~sw run "design_import" (house [ a_page ]) in
  is "nobody waits for ever" true told.refused;
  has told.text "Send the same call again";
  numbers "nothing is kept yet" [] (made run);
  goes_on folder run;
  ignore (imports run (house [ a_page ]) : told);
  Alcotest.(check int) "it was read once" 1 (lifts run);
  numbers "and is one draft" [ 1 ] (made run)

let a_refusal_keeps_nothing ~sw folder =
  let run = start ~sw folder in
  let refused what given =
    is what true (call run "design_import" (house given)).refused;
    numbers "nothing is kept" [] (made run) in
  refused "neither a text nor a file" [];
  refused "both of them" [ a_page; a_file ];
  refused "a file, and no folder is shared" [ a_file ];
  refused "more than the engine can hand back" [ "text", string (String.make (1024 * 1024 + 1) 'a') ];
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask "lift" then Refuses "unreadable" else knows asked);
  refused "what the engine cannot read" [ a_page ];
  run.played.reply <- knows;
  let drawn = [ "design", string "house"; "brief", string "새로"; "page", string page ] in
  ignore (does run "design_draw" drawn : told);
  numbers "and the name is free" [ 1 ] (made run)

(* -- What a person brings to the board. -- *)

let brought ?(from = "page") ?(called = "house") text =
  [ "from", string from; "text", string text; "called", string called; "brief", string (called ^ ".html") ]

(* The draft that it became. [None]: it is still being read. *)
let begins ?from ?called run text =
  confirms Lane_addon_call_context.May_change run Board.begun "import" (brought ?from ?called text)

let becomes = Alcotest.(check (option string))

(* How the board has its first draft. *)
let first_of run name =
  let design = [ "design", string name ] in
  List.hd (confirms Lane_addon_call_context.Reads_only run Board.story "design" design).drafts

let a_person_begins_a_design ~sw folder =
  let run = start ~sw folder in
  holding "draw" run;
  let answer = later ~sw (fun () -> begins run page) in
  becomes "without waiting for its picture" (Some "house/1") (Option.join (answer ()));
  Alcotest.(check string) "which is on its way" "drawing" (first_of run "house").state;
  goes_on folder run;
  Alcotest.(check string) "and comes" "drawn" (first_of run "house").state;
  let later = start ~sw folder in
  becomes "the same is the same draft" (Some "house/1") (begins later page);
  Alcotest.(check int) "and is not read again" 0 (lifts later);
  becomes "another page is another design" (Some "house-2/1") (begins later "<h1>새집</h1>");
  becomes "a name without letters" (Some "page/1") (begins later ~called:"일정" page);
  becomes "a foundation alone" (Some "styles/1") (begins later ~from:"css" ~called:"일정" ":root { --paper: #fff }")

let a_name_of_the_design_is_never_used_again ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" [ "design", string "house"; "brief", string "새로"; "page", string page ] : told);
  becomes "that of a Keeper is taken" (Some "house-2/1") (begins run page);
  numbers "and stays as it was" [ 1 ] (made run)

let only_who_is_let_in_comes_in ~sw folder =
  let run = start ~sw folder in
  becomes "begun" (Some "house/1") (begins run page);
  let reads keeper = not (call ~keeper run "design_read" [ "of", string "house/1" ]).refused in
  is "a Keeper that is called as the one at the board" false (reads Drafts.the_operator);
  let lets_in = [ "design", string "house"; "keeper", string "bakery"; "enabled", `Bool true ] in
  let readers = Argument_shape.closed Board.readers in
  ignore (confirms Lane_addon_call_context.May_change run readers "reader" lets_in : string list);
  is "one that was let in" true (reads "bakery");
  ignore (does run "design_edit" (edit ~draft:"house/1" [ swap "느린" "바쁜" ]) : told);
  numbers "goes on from it" [ 2; 1 ] (made run)

let a_person_asks_again_for_a_slow_one ~sw folder =
  let run = start ~sw folder in
  holding "lift" run;
  let answer = later ~sw (fun () -> begins run page) in
  pass run.clock 10.;
  Alcotest.(check (option (option string))) "it is still being read" (Some None) (answer ());
  numbers "nothing is kept yet" [] (made run);
  goes_on folder run;
  becomes "the same again hears what came of it" (Some "house/1") (begins run page);
  Alcotest.(check int) "it was read once" 1 (lifts run)

let what_cannot_be_read_begins_nothing ~sw folder =
  let run = start ~sw folder in
  let refused what text =
    let ending, result, _ = operates run (action "import" (brought text)) in
    Alcotest.(check string) what "failed_before_effect" ending;
    is "and says why" true (text_of (get "message" result) <> "");
    numbers "nothing is kept" [] (made run) in
  refused "more than the engine can hand back" (String.make (1024 * 1024 + 1) 'a');
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask "lift" then Refuses "unreadable" else knows asked);
  refused "what the engine cannot read" page;
  run.played.reply <- knows;
  becomes "and the name is free" (Some "house/1") (begins run page)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_import" [
    "what was made elsewhere", [
      test "becomes a draft" a_page_becomes_a_draft;
      test "can come without a page" a_foundation_comes_without_a_page;
      test "is known by what is in the file" a_file_is_what_is_in_it;
      test "gives colours alone when it is a picture" a_picture_makes_no_draft;
      test "is read once" a_slow_one_is_read_once;
      test "is not kept when it is refused" a_refusal_keeps_nothing ];
    "what a person brings", [
      test "begins a design" a_person_begins_a_design;
      test "leaves the designs of others alone" a_name_of_the_design_is_never_used_again;
      test "is for whoever is let in" only_who_is_let_in_comes_in;
      test "can be read for longer than one call" a_person_asks_again_for_a_slow_one;
      test "begins nothing when it cannot be read" what_cannot_be_read_begins_nothing ] ]
