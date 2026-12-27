(* masc.design_studio_worker, what a Keeper reads when something on this machine
   is at fault: the disk, a picture that is a link, the engine, its browser. *)

open Design_studio_played
open Design_studio_called

(* A Keeper may tell anybody what it reads. *)
let no_answer_names_a_folder ~sw folder =
  let at = Filename.concat folder in
  let names_none what ~refused told =
    Alcotest.(check bool) what refused told.refused;
    Alcotest.(check bool) (what ^ " names no folder") false (String_util.contains_substring told.text folder) in
  let answers what run arguments ~refused = names_none what ~refused (call run "design_draw" arguments) in
  List.iter (fun name ->
      Out_channel.with_open_bin (at name) ignore;
      answers ("a disk that has no room for " ^ name) (start ~sw folder) first ~refused:true;
      Sys.remove (at name)) [ "kept"; "names" ];
  let picture file = ("pictures", `List [ `Assoc [ "name", string "loaf.gif"; "file", string file ] ]) :: first in
  Sys.mkdir (at "shared") 0o700;
  Unix.symlink (at "shared") (at "shared/link.gif");
  let linked = call (start ~sw folder ~shared:(at "shared")) "design_draw" (picture "link.gif") in
  names_none "a link" ~refused:true linked;
  has linked.text "Send the file itself";
  answers "a shared folder that is gone" (start ~sw folder ~shared:(at "nowhere")) (picture "loaf.gif") ~refused:true;
  answers "an engine that is missing" (start ~sw folder ~begins:(fun _ () -> Error (at "engine.mjs is missing")))
    (List.remove_assoc "foundation" first) ~refused:false;
  let slow = start ~sw folder in
  holding "draw" slow;
  let told = later ~sw (fun () -> call slow "design_look" [ "of", `List [ string "slow-bread/1" ] ]) in
  for _ = 1 to 2 do
    refuses slow.played (last slow.played).id "browser_ended" ~say:(at "chromium said nothing for 100 s");
    settle ()
  done;
  names_none "a browser that is slow to start" ~refused:false (Option.get (told ()))

let the_guide_waits_for_nothing ~sw folder =
  let begun = ref 0 and never () = Eio.Promise.await (fst (Eio.Promise.create ())) in
  let run = start ~sw folder ~begins:(fun _ () -> incr begun; never ()) in
  let told = later ~sw (fun () -> call run "design_read" []) in
  has (Option.fold (told ()) ~none:"it waits for the engine" ~some:(fun { text; _ } -> text)) "how to write a page";
  Alcotest.(check int) "the engine starts besides" 1 !begun

(* Whoever reads it writes a page next, which can take some minutes. *)
let the_guide_keeps_the_engine_there ~sw folder =
  let run = start ~sw folder in
  let draws page = ignore (does run "design_draw" (("page", string page) :: List.remove_assoc "page" first) : told) in
  draws "<h1>느린빵</h1>";
  let minutes many = pass run.clock (60. *. many) in
  minutes 15.; minutes 14.;
  ignore (does run "design_read" [] : told);
  minutes 5.;
  draws "<h1>바쁜빵</h1>";
  Alcotest.(check int) "the same one draws" 1 run.played.runs;
  minutes 15.; minutes 15.;
  Alcotest.(check (list int)) "and it goes when nobody needs it" [ 1 ] run.played.stopped

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_trouble" [
    "an answer", [
      test "names no folder" no_answer_names_a_folder;
      test "that is the guide waits for nothing" the_guide_waits_for_nothing;
      test "that is the guide keeps the engine there" the_guide_keeps_the_engine_there ] ]
