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
  answers "a link" (start ~sw folder ~shared:(at "shared")) (picture "link.gif") ~refused:true;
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

let () =
  Alcotest.run "design_studio_trouble" [
    "an answer", [ Alcotest.test_case "names no folder" `Quick (with_folder no_answer_names_a_folder) ] ]
