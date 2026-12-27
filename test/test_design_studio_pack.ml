(* masc.design_studio_worker, a draft that goes out: the tar is kept before its
   version is given out, the same draft is the same release, and one that lacks
   something or cannot be read never becomes one. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called

let texts = Alcotest.(check (list string))
let is what expected found = Alcotest.(check bool) what expected found

let release ?(draft = "slow-bread/1") more = ("draft", string draft) :: more
let all run = ok (Store.read run.kit.store (fun db -> Releases.of_design db "slow-bread"))
let out run = List.map Releases.address (all run)

let carried run =
  List.filter_map (fun { ask; question; _ } ->
      if String.equal ask "carry" then Some (List.map text_of (list_of (get "story" question))) else None)
    run.played.heard

let the_files (told : told) = match told.files with
  | [ name, bytes ] -> name, bytes
  | [] | _ :: _ :: _ -> Alcotest.fail "it is not one file"

let somebody_takes run n =
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  let round = Option.get (ok (Store.read run.kit.store (fun db -> Rounds.open_of db "slow-bread"))) in
  let answer = { Rounds.said = This n; because = []; words = "비밀"; who = Some "mina"; at = 7. } in
  ok (Rounds.finish run.kit.store round (Answered answer) ~now:7.)

let the_same_draft_is_the_same_release ~sw folder =
  let run = two_drafts ~sw folder in
  let told = does run "design_release" (release [ "note", string "가게 앞" ]) in
  let name, bytes = the_files told in
  Alcotest.(check string) "it is called by its version" "file:///slow-bread-1.0.0.tar" name;
  texts "these bytes are kept" [ bytes ]
    (List.map (fun (release : Releases.t) -> ok (Bytes.get run.kit.kept release.tar)) (all run));
  let later = start ~sw folder in
  is "the same again" true (the_files (does later "design_release" (release [])) = (name, bytes));
  texts "is the one that is there" [ "slow-bread@1.0.0" ] (out later);
  is "and nothing is packed for it" true (carried later = []);
  let next = does later "design_release" (release ~draft:"slow-bread/2" []) in
  Alcotest.(check string) "another draft is another one" "file:///slow-bread-1.0.1.tar" (fst (the_files next));
  has next.text "otherwise: paper, the page"

let it_says_who_chose_it ~sw folder =
  let run = two_drafts ~sw folder in
  ignore (does run "design_release" (release []) : told);
  somebody_takes run 1;
  ignore (does run "design_release" (release []) : told);
  texts "it is another release" [ "slow-bread@1.0.1"; "slow-bread@1.0.0" ] (out run);
  Alcotest.(check (list (list string))) "and the first one stays"
    [ [ "Made of slow-bread/1, by bakery."; "mina chose it in round 1, at 1970-01-01T00:00:07Z." ];
      [ "Made of slow-bread/1, by bakery."; "Nobody has chosen it." ] ] (carried run)

(* A design is open to those that were let in, and what a person chose to all. *)
let every_keeper_gives_out_what_was_chosen ~sw folder =
  let run = two_drafts ~sw folder in
  somebody_takes run 2;
  let refused (what, tool, arguments) = is what true (call ~keeper:"sign-painter" run tool arguments).refused in
  refused ("one that nobody chose", "design_release", release []);
  let told = does ~keeper:"sign-painter" run "design_release" (release ~draft:"slow-bread/2" []) in
  Alcotest.(check string) "it comes with its files" "file:///slow-bread-1.0.0.tar" (fst (the_files told));
  let draft = string "slow-bread/2" in
  List.iter refused [
    "the draft is still closed", "design_read", [ "of", draft ];
    "to look at, too", "design_look", [ "of", `List [ draft ] ];
    "and to go on from", "design_edit", edit ~draft:"slow-bread/2" [ swap "바쁜" "느린" ] ];
  texts "and one went out" [ "slow-bread@1.0.0" ] (out run)

let for_paper size = "print", `Assoc [ "size", string size; "bleed", string "3mm" ]

(* What it is printed for is remembered with it. *)
let another_paper_is_another_release ~sw folder =
  let run = two_drafts ~sw folder in
  ignore (does run "design_release" (release []) : told);
  let told = does run "design_release" (release [ for_paper "A3" ]) in
  has told.text "otherwise: how it is printed";
  has told.text "made for {\"size\":\"A3\",\"bleed\":\"3mm\"}";
  let later = start ~sw folder in
  List.iter (fun (what, more, version) ->
      Alcotest.(check string) what (Printf.sprintf "file:///slow-bread-%s.tar" version)
        (fst (the_files (does later "design_release" (release more))))) [
    "the same paper", [ for_paper "A3" ], "1.0.1";
    "no word of paper", [], "1.0.1";
    "another paper", [ for_paper "A4" ], "1.0.2" ]

(* Whoever builds with its names needs no page for that. *)
let a_foundation_goes_out_before_its_page ~sw folder =
  let run = start ~sw folder in
  texts "it is drawn without one" [ "glance of  at 390" ]
    (does run "design_draw" (List.remove_assoc "page" first)).pictures;
  ignore (does run "design_release" (release []) : told);
  texts "and it is out" [ "slow-bread@1.0.0" ] (out run);
  let goes_on more = (does run "design_draw" (("design", string "slow-bread") :: more)).pictures in
  let with_a_page = [ "glance of " ^ page ^ " at 390" ] in
  texts "a page goes on from it" with_a_page (goes_on [ "from", `Int 1; "page", string page ]);
  texts "and stays when only its foundation is sent" with_a_page
    (goes_on [ "from", `Int 2; "foundation", string "ink = #333" ]);
  Alcotest.(check bool) "nothing new is no draft" true
    (call run "design_draw" [ "design", string "slow-bread"; "from", `Int 3 ]).refused

(* What is refused uses no version, so the next one is the first. *)
let refused_and_then_out ?(more = []) run what =
  let told = call run "design_release" (release more) in
  is what true told.refused;
  has told.text "Nothing went out";
  texts "nothing is written down" [] (out run)

let nothing_goes_out_without_its_font ~sw folder =
  let run = start ~sw folder in
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  run.played.reply <- (fun asked ->
      if String.equal asked.ask "draw" then Answers (drawing drawn ~whole:false page [ "390"; "1440" ]) else knows asked);
  ignore (does run "design_draw" first : told);
  refused_and_then_out run "it lacks something";
  run.played.reply <- knows;
  ignore (does run "design_release" (release []) : told);
  texts "it is there now" [ "slow-bread@1.0.0" ] (out run)

let what_cannot_be_read_does_not_go_out ~sw folder =
  let run = two_drafts ~sw folder in
  let knows = run.played.reply and drawn = Bytes.create (Filename.concat folder "drawn") in
  let answers tar : Yojson.Safe.t =
    `Assoc [ "tar", string tar; "bytes", `Int 1; "files", `List []; "lost", `List [] ] in
  let packs tar = run.played.reply <- (fun asked ->
      if String.equal asked.ask "carry" then Answers (answers tar) else knows asked) in
  packs (Bytes.name "bytes that are nowhere");
  refused_and_then_out run "the tar is not there";
  packs (ok (Bytes.put drawn "no tar"));
  refused_and_then_out run "it is no tar";
  run.played.reply <- knows;
  ignore (does run "design_release" (release []) : told);
  texts "the next one is the first" [ "slow-bread@1.0.0" ] (out run)

let a_lost_first_commit_never_reuses_its_number ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" first : told);
  let design = "slow-bread" in
  (* End the transaction after the name file is written. Store.write's
     final COMMIT fails, but opening the store again must find the number. *)
  let failed = Store.write run.kit.store (fun db ->
      let draft = match ok (Drafts.find db ~design 1) with
        | Some draft -> draft
        | None -> Alcotest.fail "the first draft is missing" in
      let version = match ok (Releases.next db run.kit.names run.kit.kept draft ~print:None) with
        | Releases.Goes_out plan -> plan.version
        | Releases.There_already _ -> Alcotest.fail "nothing has gone out" in
      let last = ok (Names.last run.kit.names design) in
      ok (Names.give_out run.kit.names design { last with version = Some version });
      ok (Store.add db "ROLLBACK" []);
      Ok ()) in
  is "commit failed" true (Result.is_error failed);
  let reopened = start ~sw folder in
  let last = ok (Names.last reopened.kit.names design) in
  Alcotest.(check (option string)) "reservation survived" (Some "1.0.0") (Option.map Address.version last.version);
  texts "nothing was published" [] (out reopened);
  let retry run = the_files (does run "design_release" (release [])) in
  let name, contents = retry reopened in
  Alcotest.(check string) "no earlier release to compare with" "file:///slow-bread-2.0.0.tar" name;
  let again = start ~sw folder in
  is "the same request returns the same tar" true (retry again = (name, contents));
  is "nothing is packed twice" true (carried again = []);
  texts "one release" [ "slow-bread@2.0.0" ] (out again)

let a_paper_that_nobody_knows ~sw folder =
  let run = two_drafts ~sw folder in
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask "carry" then Refuses "unreadable" else knows asked);
  refused_and_then_out run "the engine cannot read it" ~more:[ for_paper "A33" ];
  is "it says neither size nor bleed" true (call run "design_release" (release [ "print", `Assoc [] ])).refused

let a_slow_one_goes_out_once ~sw folder =
  let run = two_drafts ~sw folder in
  holding "carry" run;
  let told = after_ten_seconds ~sw run "design_release" (release []) in
  is "nobody waits for ever" true told.refused;
  has told.text "Send the same call again";
  goes_on folder run;
  ignore (does run "design_release" (release []) : told);
  Alcotest.(check int) "the files were packed once" 1 (List.length (carried run));
  texts "and went out once" [ "slow-bread@1.0.0" ] (out run)

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_pack" [
    "a draft", [
      test "is the same release again" the_same_draft_is_the_same_release;
      test "says who chose it" it_says_who_chose_it;
      test "goes out by every Keeper once somebody chose it" every_keeper_gives_out_what_was_chosen;
      test "goes out again for another paper" another_paper_is_another_release;
      test "does not go out for a paper that nobody knows" a_paper_that_nobody_knows;
      test "goes out before it has a page" a_foundation_goes_out_before_its_page;
      test "goes out with its font" nothing_goes_out_without_its_font;
      test "goes out when its files can be read" what_cannot_be_read_does_not_go_out;
      test "skips the first reservation after a lost commit" a_lost_first_commit_never_reuses_its_number;
      test "goes out once" a_slow_one_goes_out_once ] ]
