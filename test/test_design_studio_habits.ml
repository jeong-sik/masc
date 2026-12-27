(* masc.design_studio_worker, what a page has in common with others: it is told
   where a page or a foundation is new, and in the whole report. After every
   change it would be the same again, and a page that was made elsewhere is to
   stay as it is. A design that is closed to a Keeper is not counted for it,
   since a number tells of that design, too. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called

let is what expected found = Alcotest.(check bool) what expected found
let texts = Alcotest.(check (list string))

let usual = "what it shares with many pages that models drew, at 1440: a cream ground (23 of 64; with people 4 of 60)"
let habits = [ "cream", "a cream ground"; "serif", "the largest words in a serif"; "cards", "cards in a row" ]

(* An engine that says the first of every page, and of the others those that the
   page names. *)
let looks run =
  let knows = run.played.reply in
  let has page (key, say) =
    if String_util.contains_substring page key then Some (`Assoc [ "key", string key; "say", string say ]) else None in
  run.played.reply <- (fun asked -> match asked.ask, knows asked with
      | "draw", Answers (`Assoc drawn) ->
        let page = ok (Bytes.get run.kit.kept (text_of (get "sheet" (get "draft" asked.question)))) in
        let seen = [ "habits", `List (List.filter_map (has page) habits); "usual", string usual ] in
        Answers (`Assoc (seen @ List.filter (fun (key, _) -> not (List.mem_assoc key seen)) drawn))
      | _, answer -> answer)

let it_is_told_where_the_look_is_new ~sw folder =
  let run = start ~sw folder in
  looks run;
  List.iter (fun (what, expected, tool, arguments) ->
      is what expected (String_util.contains_substring (does run tool arguments).text usual)) [
    "of a page that is new", true, "design_draw", first;
    "when the same call comes again", true, "design_draw", first;
    "of a foundation before there is a page", true, "design_draw",
    [ "design", string "ferry-ticket"; "brief", string "배표 한 장"; "foundation", string foundation ];
    "not after a change", false, "design_edit", edit [ swap "느린" "바쁜" ];
    "nor of a page that was made elsewhere", false, "design_import",
    [ "design", string "house"; "brief", string "가게의 옛 화면에서"; "from", string "page"; "text", string page ];
    "nor of a draft that only gets another size", false, "design_draw",
    [ "design", string "house"; "from", `Int 1; "frames", `List [ string "390" ] ];
    "but in the whole report", true, "design_read", [ "of", string "slow-bread/2"; "what", string "report" ] ]

(* -- Among the designs here. -- *)

let draws ?keeper run design habits more =
  does ?keeper run "design_draw" ([
      "design", string design; "brief", string "한 장"; "page", string (Printf.sprintf "<p>%s</p>" habits) ] @ more)

let counts (told : told) =
  List.filter (fun line -> String_util.contains_substring line "other designs that you may enter")
    (String.split_on_char '\n' told.text)

let the_designs_here_are_counted ~sw folder =
  let run = start ~sw folder and on_bread = [ "foundation", string foundation ] in
  looks run;
  List.iter (fun (design, habits) -> ignore (draws run design habits [] : told))
    [ "ferry-ticket", "cream serif"; "shop-sign", "cream"; "day-menu", "serif" ];
  texts "three others say nothing" [] (counts (draws run "slow-bread" "cream serif cards" on_bread));
  let report () = counts (does run "design_read" [ "of", string "slow-bread/1"; "what", string "report" ]) in
  ignore (draws run "bread-bag" "cream" on_bread : told);
  texts "one with the same foundation is meant to look like it" [] (report ());
  ignore (draws ~keeper:"sign-painter" run "tide-table" "cards" [] : told);
  texts "a closed one is not told of" [] (report ());
  ok (Store.write run.kit.store (fun db -> Designs.let_in db ~design:"tide-table" ~keeper:"bakery" ~now:0. true));
  texts "with an open one there are four"
    [ "of 4 other designs that you may enter, 2 have a cream ground too, 2 the largest words in a serif" ] (report ());
  texts "and a change says nothing of them" [] (counts (does run "design_edit" (edit [ swap "cards" "빵" ])))

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_habits" [
    "what many pages have", [ test "is told where the look is new" it_is_told_where_the_look_is_new ];
    "what the designs here have", [ test "is counted" the_designs_here_are_counted ] ]
