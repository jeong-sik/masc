(* masc.design_studio_worker, what was made elsewhere: it becomes a draft with a
   foundation, what did not come along is kept with it, and nothing is kept of
   what cannot be read. A picture only tells its colours. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called

let is what expected found = Alcotest.(check bool) what expected found
let numbers = Alcotest.(check (list int))

let house ?(from = "page") given =
  [ "design", string "house"; "brief", string "가게의 옛 화면에서"; "from", string from ] @ given
let a_page = "text", string page
let a_file = "file", string "house.css"

(* What masc keeps of these bytes: as the call names it, and as it comes along. *)
let a_stored bytes = "artifact", string (Bytes.name bytes)
let along bytes = [ Bytes.name bytes, bytes ]

let more_than_a_page_may_have = String.make (1024 * 1024 + 1) 'a'

let drafts run = ok (Store.read run.kit.store (fun db -> Drafts.of_design db "house"))
let made run = List.map (fun (draft : Drafts.t) -> draft.n) (drafts run)
let lifts run = List.length (List.filter (fun asked -> String.equal asked.ask "lift") run.played.heard)
let imports ?files run arguments = does ?files run "design_import" arguments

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

(* Made narrower than the screen that it was on, its parts can lie over each other. *)
let a_page_is_seen_at_its_widest ~sw folder =
  let run = start ~sw folder in
  let is_seen what more frame =
    Alcotest.(check (list string)) what [ "glance of " ^ page ^ " at " ^ frame ]
      (imports run (house (a_page :: more))).pictures in
  is_seen "though a narrow frame comes first" [] "1440";
  is_seen "also when the same call comes again" [] "1440";
  is_seen "by its width, and not by how that is written" [ "frames", `List [ string "900"; string "1080x1350" ] ]
    "1080x1350";
  is_seen "unless the call says which one" [ "see", `List [ string "390" ] ] "390"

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

let a_stored_file_comes_with_the_call ~sw folder =
  let run = start ~sw folder in
  let import () = ignore (imports run ~files:(along page) (house [ a_stored page ]) : told) in
  import ();
  has (does run "design_read" [ "of", string "house/1"; "what", string "page" ]).text page;
  import ();
  numbers "the same call is the same draft" [ 1 ] (made run)

let a_picture_makes_no_draft ~sw folder =
  let run, hands_over = with_a_shared_folder ~sw folder in
  let tells ?files given = has (imports ?files run (house ~from:"picture" [ given ])).text "For paper: #f3ead9" in
  hands_over "points";
  tells a_file;
  tells ~files:(along more_than_a_page_may_have) (a_stored more_than_a_page_may_have);
  is "a text is none" true (call run "design_import" (house ~from:"picture" [ a_page ])).refused;
  numbers "nothing is kept" [] (made run)

let a_slow_one_is_read_once ~sw folder =
  let run = start ~sw folder in
  holding "lift" run;
  let told = as_long_as_it_waits ~sw run "design_import" (house [ a_page ]) in
  is "nobody waits for ever" true told.refused;
  has told.text "Send the same call again";
  numbers "nothing is kept yet" [] (made run);
  goes_on folder run;
  ignore (imports run (house [ a_page ]) : told);
  Alcotest.(check int) "it was read once" 1 (lifts run);
  numbers "and is one draft" [ 1 ] (made run)

let a_refusal_keeps_nothing ~sw folder =
  let run = start ~sw folder in
  let refused ?files what given =
    is what true (call ?files run "design_import" (house given)).refused;
    numbers "nothing is kept" [] (made run) in
  refused "neither a text nor a file" [];
  refused "both of them" [ a_page; a_file ];
  refused "a text and a stored file" [ a_page; a_stored page ];
  refused "a stored file that masc did not send along" [ a_stored page ];
  refused "a file, and no folder is shared" [ a_file ];
  refused "more than the engine can hand back" [ "text", string more_than_a_page_may_have ];
  refused "a stored one that has more" ~files:(along more_than_a_page_may_have) [ a_stored more_than_a_page_may_have ];
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask "lift" then Refuses "unreadable" else knows asked);
  refused "what the engine cannot read" [ a_page ];
  run.played.reply <- knows;
  let drawn = [ "design", string "house"; "brief", string "새로"; "page", string page ] in
  ignore (does run "design_draw" drawn : told);
  numbers "and the name is free" [ 1 ] (made run)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_import" [
    "what was made elsewhere", [
      test "becomes a draft" a_page_becomes_a_draft;
      test "is seen at its widest" a_page_is_seen_at_its_widest;
      test "can come without a page" a_foundation_comes_without_a_page;
      test "is known by what is in the file" a_file_is_what_is_in_it;
      test "comes out of a file that masc keeps" a_stored_file_comes_with_the_call;
      test "gives colours alone when it is a picture" a_picture_makes_no_draft;
      test "is read once" a_slow_one_is_read_once;
      test "is not kept when it is refused" a_refusal_keeps_nothing ] ]
