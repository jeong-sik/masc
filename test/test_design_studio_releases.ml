(* masc.design_studio_worker, what goes out: a version is given once, it tells
   those who use the last one what the new one asks of them, a release says who
   had chosen its draft by then, and it is open to every Keeper. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Laws = Design_records_laws

let check = Alcotest.(check string)
let texts = Alcotest.(check (list string))
let is what expected found = Alcotest.(check bool) what expected found

(* -- The records. -- *)

let read run act = ok (Store.read run.kit.store act)

let draft run n = match read run (fun db -> Drafts.find db ~design:"slow-bread" n) with
  | Some draft -> draft
  | None -> Alcotest.failf "there is no draft %d" n

let next run n = match Pack.next run.kit (draft run n) with
  | Ok next -> next
  | Error (Reply.Wrong why | Down why) -> Alcotest.fail why

let keeps run n plan =
  ok (Releases.keep run.kit.store run.kit.names (draft run n) plan ~tar:(Bytes.name "its files") ~bytes:9 ~note:""
        ~who:"bakery" ~now:1.)

let told ({ version; kind; draft; chosen; _ } : Releases.t) =
  let chosen = match chosen with
    | Some { round; who; at = _ } -> Printf.sprintf "%s in round %d" (Option.value who ~default:"somebody") round
    | None -> "nobody" in
  Printf.sprintf "%s %s, draft %d, chosen by %s" (Address.version version) (Releases.kind_text kind) draft chosen

let plan run n = match next run n with
  | Releases.Goes_out plan -> plan
  | There_already release -> Alcotest.failf "it is there already: %s" (told release)

let goes_out run n = match keeps run n (plan run n) with
  | Some release -> told release
  | None -> Alcotest.fail "nobody came in between"

let all run = List.map told (read run (fun db -> Releases.of_design db "slow-bread"))

let gives_out run ~draft version = ok (Names.give_out run.kit.names "slow-bread" { Names.draft; version = Some version })

let somebody_takes run n =
  let asked = Option.get (read run (fun db -> Rounds.open_of db "slow-bread")) in
  let answer = { Rounds.said = This n; because = []; words = ""; who = Some "mina"; at = 7. } in
  ok (Rounds.finish run.kit.store asked (Answered answer) ~now:7.)

(* -- The tests. -- *)

let a_version_is_given_once ~sw folder =
  let run = two_drafts ~sw folder in
  let decides n line =
    let draft = Printf.sprintf "slow-bread/%d" n in
    ignore (does run "design_edit" (edit ~draft [ "foundation", string line ]) : told) in
  check "the first one" "1.0.0 first, draft 1, chosen by nobody" (goes_out run 1);
  check "another page" "1.0.1 patch, draft 2, chosen by nobody" (goes_out run 2);
  decides 2 "crust = #853";
  check "a name more" "1.1.0 minor, draft 3, chosen by nobody" (goes_out run 3);
  (* It stopped after the number and before the release. *)
  gives_out run ~draft:3 { Laws.major = 1; minor = 2; patch = 0 };
  decides 3 "rule = #777";
  let later = start ~sw folder in
  check "the number is passed over" "1.3.0 minor, draft 4, chosen by nobody" (goes_out later 4);
  let stays n expected = match next later n with
    | There_already release -> check "the same again" expected (told release)
    | Goes_out _ -> Alcotest.fail "nothing is new in it" in
  stays 4 "1.3.0 minor, draft 4, chosen by nobody";
  stays 1 "1.0.0 first, draft 1, chosen by nobody";
  let without_ink = [ "design", string "slow-bread"; "page", string page; "foundation", string "paper = #fff" ] in
  ignore (does later "design_draw" without_ink : told);
  check "names that are gone" "2.0.0 major, draft 5, chosen by nobody" (goes_out later 5)

(* Somebody can have put the file of a page into a site. *)
let whoever_took_a_page_misses_it ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" first : told);
  check "one page" "1.0.0 first, draft 1, chosen by nobody" (goes_out run 1);
  let goes_on n pages =
    let page = "page", string (sheet_with pages) in
    ignore (does run "design_draw" [ "design", string "slow-bread"; "from", `Int n; page ] : told);
    goes_out run (n + 1) in
  let home = "home", "빵" and menu = "menu", "차림" in
  check "it became two" "2.0.0 major, draft 2, chosen by nobody" (goes_on 1 [ home; menu ]);
  check "there is one more" "2.1.0 minor, draft 3, chosen by nobody" (goes_on 2 [ home; menu; "cart", "담은 빵" ]);
  check "it says something else" "2.1.1 patch, draft 4, chosen by nobody" (goes_on 3 [ home; menu; "cart", "빈 봉투" ]);
  check "it has another name" "3.0.0 major, draft 5, chosen by nobody" (goes_on 4 [ home; menu; "bag", "빈 봉투" ])

(* What it holds was no name of a page then, and is none now. *)
let what_went_out_as_one_page_stays_one ~sw folder =
  let run = two_drafts ~sw folder in
  check "the first one" "1.0.0 first, draft 1, chosen by nobody" (goes_out run 1);
  let knows = run.played.reply in
  run.played.reply <- (fun asked ->
      if String.equal asked.ask "pages" && get "sheet" asked.question = string (Bytes.name page) then Refuses "unreadable"
      else knows asked);
  check "and one goes out after it" "1.0.1 patch, draft 2, chosen by nobody" (goes_out run 2)

(* The version of the second draft was given out, and then the release could not
   be kept. *)
let the_same_call_after_that_goes_out ~sw folder =
  let run = two_drafts ~sw folder in
  check "the first one" "1.0.0 first, draft 1, chosen by nobody" (goes_out run 1);
  gives_out run ~draft:2 { Laws.major = 1; minor = 0; patch = 1 };
  let told = does run "design_release" [ "draft", string "slow-bread/2" ] in
  texts "it gives the files" [ "file:///slow-bread-1.0.2.tar" ] (List.map fst told.files);
  texts "which were packed as this version" [ "1.0.2" ]
    (List.filter_map (fun { ask; question; _ } ->
         if String.equal ask "carry" then Some (text_of (get "version" question)) else None) run.played.heard);
  texts "and the one between stays empty"
    [ "1.0.2 patch, draft 2, chosen by nobody"; "1.0.0 first, draft 1, chosen by nobody" ] (all run)

let nobody_knows_the_last_one ~sw folder =
  let run = two_drafts ~sw folder in
  gives_out run ~draft:2 { Laws.major = 1; minor = 1; patch = 0 };
  check "what it had cannot be said" "2.0.0 first, draft 1, chosen by nobody" (goes_out run 1)

let somebody_chooses_it_later ~sw folder =
  let run = two_drafts ~sw folder in
  check "before anybody was asked" "1.0.0 first, draft 2, chosen by nobody" (goes_out run 2);
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  somebody_takes run 2;
  check "and after that" "1.0.1 patch, draft 2, chosen by mina in round 1" (goes_out run 2);
  texts "the first one stays as it was"
    [ "1.0.1 patch, draft 2, chosen by mina in round 1"; "1.0.0 first, draft 2, chosen by nobody" ] (all run)

let a_plan_can_be_too_late ~sw folder =
  let run = two_drafts ~sw folder in
  let first = plan run 1 in
  check "another draft goes out" "1.0.0 first, draft 2, chosen by nobody" (goes_out run 2);
  is "its number is taken" true (keeps run 1 first = None);
  let second = plan run 1 in
  ignore (does run "design_show" (ask [ 1; 2 ]) : told);
  somebody_takes run 1;
  is "it says that nobody chose it" true (keeps run 1 second = None);
  texts "nothing was kept" [ "1.0.0 first, draft 2, chosen by nobody" ] (all run)

let it_is_open_to_every_keeper ~sw folder =
  let run = two_drafts ~sw folder in
  check "it is out" "1.0.0 first, draft 1, chosen by nobody" (goes_out run 1);
  let keeper = "sign-painter" and release = string "slow-bread@1.0.0" in
  texts "it is seen" [ "glance of " ^ page ^ " at 390" ]
    (does run ~keeper "design_look" [ "of", `List [ release ] ]).pictures;
  has (does run ~keeper "design_read" [ "of", release; "what", string "page" ]).text page;
  let sign = [ "design", string "shop-sign"; "brief", string "빵집 간판"; "page", string "<p>빵</p>" ] in
  ignore (does run ~keeper "design_draw" (("foundation", release) :: sign) : told);
  texts "and worn" [ "shop-sign/1" ]
    (List.map Kit.address (read run (fun db -> Drafts.wearing db "slow-bread@1.0.0")));
  let goes_on = edit ~draft:"slow-bread@1.0.0" [ swap "느린" "빠른" ] in
  List.iter (fun (what, tool, arguments) -> is what true (call run ~keeper tool arguments).refused) [
    "its draft stays closed", "design_read", [ "of", string "slow-bread/1"; "what", string "page" ];
    "to the eye, too", "design_look", [ "of", `List [ string "slow-bread/1" ] ];
    "and nobody goes on from it", "design_edit", goes_on ];
  is "but whoever comes in" false (call run "design_edit" goes_on).refused

(* What counts as the same never goes out. *)
let the_same_is_all_of_it ~sw:_ (_ : string) =
  let picture bytes = { Words.called = "loaf.webp"; media = "image/webp"; bytes } in
  let font bytes = { Words.family = "Pretendard"; media = "font/woff2"; bytes; weight = Some "400"; italic = false } in
  let words = {
    Words.lang = "ko"; foundation = None; sheet = Bytes.name page; parts = []; pictures = [ picture "one" ];
    fonts = [ font "one" ] } in
  let pieces ?(frames = [ "390" ]) ?round words = Pieces.of_a_draft words ~pages:[ "page.html" ] ~frames ~round in
  List.iter (fun (what, expected, now) ->
      check what expected (Releases.kind_text (Laws.kind String.equal String.equal (Some (pieces words)) now))) [
    "the same", "same", pieces words;
    "another picture", "patch", pieces { words with pictures = [ picture "another" ] };
    "another font", "patch", pieces { words with fonts = [ font "another" ] };
    "another language", "patch", pieces { words with lang = "en" };
    "another frame", "patch", pieces words ~frames:[ "390"; "1440" ];
    "somebody chose it", "patch", pieces words ~round:1 ]

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_releases" [
    "a version", [
      test "is given once" a_version_is_given_once;
      test "tells whose page is gone" whoever_took_a_page_misses_it;
      test "goes on from a page that has no name now" what_went_out_as_one_page_stays_one;
      test "stays empty when its release was not kept" the_same_call_after_that_goes_out;
      test "goes up when nobody knows the last one" nobody_knows_the_last_one;
      test "is another one when somebody chooses later" somebody_chooses_it_later;
      test "is not kept when it is no longer right" a_plan_can_be_too_late;
      test "is open to every Keeper" it_is_open_to_every_keeper;
      test "is the same for the same alone" the_same_is_all_of_it ] ]
