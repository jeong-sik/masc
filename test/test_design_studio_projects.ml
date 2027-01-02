(* masc.design_studio_worker, designs that belong together: which project a
   design comes into and who moves it, and what a Keeper and a person find in
   one. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Board = Design_studio_board_shapes
module Call = Lane_addon_call_context

let texts = Alcotest.(check (list string))
let names_or_none = Alcotest.(check (list (option string)))
let places = names_or_none
let is what expected found = Alcotest.(check bool) what expected found

let bakery = "동네 빵집"
let inside project = "project", string project
let wears foundation = "foundation", string foundation
let a_page = "page", string page
let with_parts parts = "parts", `Assoc (List.map (fun (name, markup) -> name, string markup) parts)
let names designs = `List (List.map string designs)

let asked_for design = design ^ "에 쓸 화면"

(* Its first draft. Every design is younger than the one before it. *)
let begins ?keeper (run : run) design more =
  pass run.clock 1.;
  does ?keeper run "design_draw" (("design", string design) :: ("brief", string (asked_for design)) :: more)

(* What a person finds under this key on the cards of these designs. *)
let on_cards key run designs =
  let _, front, _ = operates run (action "board" []) in
  let on_its_card design =
    let card = List.find (fun card -> get "design" card = string design) (list_of (get "designs" front)) in
    match get key card with
    | `String name -> Some name
    | _ -> None in
  List.map on_its_card designs
let where = on_cards "project"

(* -- Where a design belongs. -- *)

let a_new_design_comes_to_those_it_looks_like ~sw folder =
  let run = start ~sw folder in
  List.iter (fun (design, more) -> ignore (begins run design (a_page :: more) : told)) [
    "tide-table", [ wears foundation ];
    "slow-bread", [ wears foundation; inside bakery ];
    "order-desk", [ wears "slow-bread/1" ];
    "night-stall", [ wears "slow-bread/1"; inside "야시장" ];
    "ferry-ticket", [ wears "tide-table/1" ] ];
  ignore (does run "design_import" [
      "design", string "old-leaflet"; "brief", string "전단"; "from", string "css";
      "text", string ":root { --paper: #fff }"; inside bakery ] : told);
  let all = [ "tide-table"; "slow-bread"; "order-desk"; "night-stall"; "ferry-ticket"; "old-leaflet" ] in
  places "by its foundation, unless its Keeper names a project"
    [ None; Some bakery; Some bakery; Some "야시장"; None; Some bakery ] (where run all);
  let again page more =
    ignore (does run "design_draw" (("design", string "tide-table") :: ("page", string page) :: more) : told) in
  again "<p>물때</p>" [ wears "slow-bread/1" ];
  places "one that is there stays where it is" [ None ] (where run [ "tide-table" ]);
  again "<p>물때표</p>" [ inside bakery ];
  places "until its Keeper names a project, and that is kept"
    [ Some bakery; Some bakery; Some bakery; Some "야시장"; None; Some bakery ] (where (start ~sw folder) all)

let all_of_them_move_or_none ~sw folder =
  let run = start ~sw folder in
  let all = [ "slow-bread", "bakery"; "order-desk", "bakery"; "shop-sign", "sign-painter" ] in
  List.iter (fun (design, keeper) -> ignore (begins ~keeper run design [ a_page ] : told)) all;
  let are_in what projects = places what projects (where run (List.map fst all)) in
  let puts designs project = not (call run "design_project" (("designs", names designs) :: project)).refused in
  List.iter (fun (what, designs, project) -> is what false (puts designs [ inside project ])) [
    "with a design that is not there", [ "slow-bread"; "old-leaflet" ], bakery;
    "with one that this Keeper may not enter", [ "slow-bread"; "shop-sign" ], bakery;
    "with a draft", [ "slow-bread"; "order-desk/1" ], bakery;
    "without a design", [], bakery;
    "under a name on two lines", [ "slow-bread" ], "동네\n빵집";
    "under a name with a blank at its end", [ "slow-bread" ], bakery ^ " " ];
  are_in "nothing has moved" [ None; None; None ];
  is "its own" true (puts [ "slow-bread"; "order-desk" ] [ inside bakery ]);
  are_in "come in together" [ Some bakery; Some bakery; None ];
  let lets_in = [ "design", string "shop-sign"; "keeper", string "bakery" ] in
  ignore (does ~keeper:"sign-painter" run "design_invite" lets_in : told);
  is "one that it was let in to" true (puts [ "order-desk"; "shop-sign" ] [ inside "간판" ]);
  are_in "goes where it says, too" [ Some bakery; Some "간판"; Some "간판" ];
  is "without a name" true (puts [ "order-desk" ] []);
  are_in "it is in none" [ Some bakery; None; Some "간판" ]

let its_card_says_whose_foundation_it_has ~sw folder =
  let run = start ~sw folder in
  List.iter (fun (design, its_own) -> ignore (begins run design [ a_page; wears its_own ] : told))
    [ "slow-bread", foundation; "order-desk", "slow-bread/1"; "paint-card", foundation ];
  let whose () = on_cards "wears" run [ "slow-bread"; "order-desk"; "paint-card" ] in
  names_or_none "one that wrote its own has nobody's" [ None; Some "slow-bread"; None ] (whose ());
  List.iteri (fun n its_own ->
      let call = [ "design", string "order-desk"; "from", `Int (n + 1); wears its_own ] in
      ignore (does run "design_draw" call : told)) [ "paper = #123"; "order-desk/1" ];
  names_or_none "one that changed it still has it from there" [ None; Some "slow-bread"; None ] (whose ())

(* -- What a Keeper reads. -- *)

let says words line = List.for_all (String_util.contains_substring line) words

(* One line of the text says all of this. *)
let tells text words = is (String.concat ", " words) true (List.exists (says words) (lines text))

(* Whatever it says how to read is there. *)
let leads_on run text =
  let calls = List.filter_map call_in (lines text) in
  is "it says what to read next" true (calls <> []);
  List.iter (fun arguments -> ignore (does run "design_read" arguments : told)) calls

(* A person is shown these drafts, and answers. *)
let answers (run : run) drafts said =
  ignore (does run "design_show" (ask drafts) : told);
  let asked = List.hd (ok (Store.read run.kit.store (fun db -> Rounds.newest db ~most:1))) in
  let answer = { Rounds.said; because = []; words = "제목이 잘 보여요"; who = None; at = run.clock.time } in
  ok (Rounds.finish run.kit.store asked (Answered answer) ~now:run.clock.time)
let takes run n = answers run [ 1; 2 ] (Rounds.This n)

let a_keeper_begins_with_what_is_there ~sw folder =
  let run = start ~sw folder in
  let goes_on_from n page =
    pass run.clock 1.;
    ignore (does run "design_draw" (show [ "from", `Int n; "page", string page ]) : told) in
  let row = "bread-day", "<li>월</li>" and tag = "day-tag", "<b>오늘</b>" in
  ignore (begins run "slow-bread" [ a_page; wears foundation; inside bakery; with_parts [ row ] ] : told);
  let reads () = (does run "design_read" [ inside bakery ]).text in
  (* The draft whose foundation a new design is to wear. *)
  let is_worn address = tells (reads ()) [ Printf.sprintf "\"foundation\":%S" address ] in
  is_worn "slow-bread/1";
  goes_on_from 1 "<h1>바쁜빵</h1>";
  is_worn "slow-bread/2";
  (* From here on the second one is passed over, and what goes on from it. *)
  takes run 1;
  is_worn "slow-bread/1";
  goes_on_from 1 "<h1>느린빵, 오늘은</h1>";
  goes_on_from 2 "<h1>바쁜빵, 오늘은</h1>";
  is_worn "slow-bread/3";
  tells (reads ()) [ "slow-bread/3"; "slow-bread/1"; "slow-bread/4"; asked_for "slow-bread" ];
  ignore (begins ~keeper:"sign-painter" run "shop-sign" [
      a_page; wears "paper = #123"; inside bakery; with_parts [ tag ] ] : told);
  ignore (begins run "order-desk" [ a_page; wears "slow-bread/3"; with_parts [ row; tag ] ] : told);
  let text = reads () in
  tells text [ "order-desk/1"; "day-tag"; asked_for "order-desk" ];
  tells text [ "bread-day"; "slow-bread/3"; "order-desk/1" ];
  tells text [ "shop-sign"; "sign-painter" ];
  let is_closed text = is "what was asked there is not told" false
      (String_util.contains_substring text (asked_for "shop-sign")) in
  is_closed text;
  leads_on run text;
  ignore (does ~keeper:"sign-painter" run "design_release" [ "draft", string "shop-sign/1" ] : told);
  let text = reads () in
  tells text [ "day-tag"; "order-desk/1"; "shop-sign@1.0.0" ];
  is_closed text;
  leads_on run text;
  (* Shown what was drawn since, the person wants none of it. *)
  answers run [ 3; 4 ] Rounds.None_of_them;
  is_worn "slow-bread/1";
  goes_on_from 3 "<h1>느린빵은 세 번 구워요</h1>";
  is_worn "slow-bread/5";
  let other = call run "design_read" [ inside "동네 책방" ] in
  is "a project that is not there" true other.refused;
  has other.text bakery

let one_that_is_outside_hears_whom_to_ask ~sw folder =
  let run = start ~sw folder in
  ignore (begins run "slow-bread" [ a_page; wears foundation; inside bakery ] : told);
  ignore (begins ~keeper:"sign-painter" run "shop-sign" [ a_page; inside bakery ] : told);
  let reads ?keeper project = (does ?keeper run "design_read" [ inside project ]).text in
  tells (reads ~keeper:"miller" bakery) [ "design_invite"; "bakery"; "sign-painter" ];
  tells (reads ~keeper:"sign-painter" bakery) [ "design_invite"; "bakery" ];
  ignore (does run "design_invite" [ "design", string "slow-bread"; "keeper", string "miller" ] : told);
  tells (reads ~keeper:"miller" bakery) [ "\"foundation\":\"slow-bread/1\"" ];
  ignore (begins run "old-leaflet" [ a_page; inside "전단" ] : told);
  is "nobody has to let it in to its own" false (String_util.contains_substring (reads "전단") "design_invite");
  ignore (does run "design_release" [ "draft", string "old-leaflet/1" ] : told);
  ignore (does run "design_draw" [ "design", string "old-leaflet"; "page", string "<p>전단</p>"; wears foundation ] : told);
  tells (reads ~keeper:"miller" "전단") [ "design_invite"; "bakery" ]

(* All answers to a reading. Each says how its list goes on. *)
let rec to_its_end ?(most = 40) run text =
  if most = 0 then Alcotest.fail "it has no end";
  is "every client takes an answer of this length" true (String.length text <= Reply.most);
  let goes_on arguments = List.mem_assoc "from" arguments && not (List.mem_assoc "what" arguments) in
  match List.find_opt goes_on (List.filter_map call_in (lines text)) with
  | None -> [ text ]
  | Some further -> text :: to_its_end ~most:(most - 1) run (does run "design_read" further).text

(* As many foundations as designs, and many parts that all of them have. *)
let a_long_project_loses_no_design ~sw folder =
  let run = start ~sw folder in
  let designs = List.init 23 (Printf.sprintf "bread-%02d-of-the-long-shelf") in
  let parts = with_parts (List.init 20 (fun n -> Printf.sprintf "bread-days-%02d" n, "<li>월</li>")) in
  List.iteri (fun n design ->
      let its_own = wears (Printf.sprintf "ink = #%06d" n) in
      ignore (begins run design [ a_page; its_own; inside bakery; parts ] : told)) designs;
  let reads more = (does run "design_read" (inside bakery :: more)).text in
  let names_each_once text =
    let told = List.concat_map lines (to_its_end run text) in
    List.iter (fun design ->
        Alcotest.(check int) design 1 (List.length (List.filter (says [ design ^ "/1"; asked_for design ]) told))) designs in
  let first = reads [] and goes_on = reads [ "from", `Int 0 ] in
  leads_on run first;
  names_each_once first;
  is "whoever goes on does not begin again" false (String.equal goes_on first);
  names_each_once goes_on

(* As the worker carries it. *)
let guide = In_channel.with_open_bin "../addons/design-studio/guide.md" In_channel.input_all

let with_a_guide guide (run : run) =
  { run with worker = State.create (fun () -> run.kit) ~guide ~max_reply_bytes:1_000_000 }

let the_first_reading_begins_with_what_is_there ~sw folder =
  let run = start ~sw folder in
  let projects = List.init 23 (Printf.sprintf "%02d번지, 골목 안쪽 작은 가게의 화면들") in
  let shop = Printf.sprintf "shop-%02d" and alone = List.init 5 (Printf.sprintf "leaflet-%d") in
  List.iteri (fun n project -> ignore (begins run (shop n) [ a_page; inside project ] : told)) projects;
  List.iter (fun design -> ignore (begins run design [ a_page ] : told)) ("slow-bread" :: alone);
  ignore (does run "design_edit" (edit [ swap "느린" "바쁜" ]) : told);
  takes run 2;
  ignore (does run "design_release" [ "draft", string "slow-bread/2" ] : told);
  let has_all run first =
    let all = String.concat "\n" (to_its_end run first) in
    List.iteri (fun n project -> tells all [ project; shop n ]) projects;
    List.iter (fun design -> tells all [ design ^ "/1"; asked_for design ]) alone in
  let carried = with_a_guide guide run in
  let { text; _ } = does carried "design_read" [] in
  is "the whole guide is in it" true (String.ends_with ~suffix:guide text);
  let there = String.sub text 0 (String.length text - String.length guide) in
  tells there [ List.nth projects 22; shop 22 ];
  leads_on carried there;
  has_all carried there;
  (* This one takes all the room, and the list begins in the second answer. *)
  let crowded = with_a_guide (String.make 11_500 'g') run in
  has_all crowded (does crowded "design_read" []).text

(* -- What a person sees and does. -- *)

let sees run shape kind more = match operates run (action kind more) with
  | "confirmed", result, Some Call.Reads_only -> ok (Argument_shape.read shape kind result)
  | ending, result, (Some _ | None) -> Alcotest.failf "%s: %s %s" kind ending (Yojson.Safe.to_string result)
let the_project run = sees run Board.project "project" [ inside bakery ]

let a_person_sees_what_its_designs_share ~sw folder =
  let run = start ~sw folder in
  let row text = "bread-day", text in
  List.iter (fun (design, more) -> ignore (begins run design (a_page :: more) : told)) [
    "slow-bread", [ wears foundation; inside bakery; with_parts [ row "<li>월</li>" ] ];
    "order-desk", [ wears "slow-bread/1"; with_parts [ row "<li>화</li>"; "day-tag", "<b>오늘</b>" ] ];
    "oven-note", [ wears "paper = #123"; inside bakery ] ];
  let { Board.designs; foundations; parts; _ } = the_project run in
  texts "the draft that stands for each, the last one first"
    [ "oven-note/1 drawn 390 1440"; "order-desk/1 drawn 390 1440"; "slow-bread/1 drawn 390 1440" ] designs;
  texts "the parts of all" [ "bread-day in slow-bread, order-desk, not alike"; "day-tag in order-desk" ] parts;
  let they_are state = [ "bread in slow-bread, order-desk: " ^ state; "bread in oven-note: " ^ state ] in
  texts "the foundation that most of them wear, and the other one" (they_are "drawing") foundations;
  settle (); settle ();
  texts "which are drawn when nobody waits" (they_are "drawn 390") (the_project run).foundations;
  let of_a_phone { ask; question; _ } = String.equal ask "draw" && get "frames" question = names [ "390" ] in
  let specimens = List.filter of_a_phone run.played.heard in
  Alcotest.(check int) "each of them once" 2 (List.length specimens);
  List.iter (fun { question; _ } ->
      let draft = get "draft" question in
      is "without a page and its parts" true
        (get "sheet" draft = string (Bytes.name "") && get "parts" draft = `List [])) specimens;
  let { Board.project; _ } = sees run Board.story "design" (show []) in
  places "a design says where it belongs" [ Some bakery ] [ project ]

(* The specimen says the same words as a draft that is a foundation alone, and a person sees both. *)
let a_foundation_alone_is_drawn_beside_its_specimen ~sw folder =
  let before = start ~sw folder in
  ignore (begins before "paint-card" [ wears foundation; inside bakery ] : told);
  ok (Store.write before.kit.store (fun db -> Store.add db "UPDATE drawings SET drawn = '{}'" []));
  let run = start ~sw folder in
  ignore (the_project run : Board.project);
  settle (); settle ();
  let { Board.designs; foundations; _ } = the_project run in
  texts "the draft" [ "paint-card/1 drawn 390 1440" ] designs;
  texts "and its specimen" [ "bread in paint-card: drawn 390" ] foundations

let a_person_puts_designs_together ~sw folder =
  let run = start ~sw folder in
  let all = [ "slow-bread", "bakery"; "order-desk", "bakery"; "shop-sign", "sign-painter" ] in
  List.iter (fun (design, keeper) -> ignore (begins ~keeper run design [ a_page ] : told)) all;
  let are_in what projects = places what projects (where run (List.map fst all)) in
  let arranges ?was project ~into ~out =
    let was = Option.to_list (Option.map (fun was -> "was", string was) was) in
    match operates run (action "arrange" (inside project :: ("into", names into) :: ("out", names out) :: was)) with
    | "confirmed", _, Some Call.May_change -> true
    | "failed_before_effect", _, (Some _ | None) -> false
    | ending, result, (Some _ | None) -> Alcotest.failf "%s %s" ending (Yojson.Safe.to_string result) in
  is "designs of several Keepers" true (arranges bakery ~into:[ "slow-bread"; "shop-sign" ] ~out:[]);
  are_in "are in one project" [ Some bakery; None; Some bakery ];
  (* A Keeper puts another one in while the person writes a new name. *)
  ignore (does run "design_project" [ "designs", names [ "order-desk" ]; inside bakery ] : told);
  is "another name" true (arranges ~was:bakery "느린 빵집" ~into:[] ~out:[ "shop-sign" ]);
  let renamed = [ Some "느린 빵집"; Some "느린 빵집"; None ] in
  are_in "is one for all that are in it by now" renamed;
  is "a design that is not there" false (arranges bakery ~into:[ "shop-sign"; "old-leaflet" ] ~out:[ "slow-bread" ]);
  are_in "moves no other one" renamed;
  is "one that comes and leaves at once" false (arranges "느린 빵집" ~into:[ "shop-sign" ] ~out:[ "shop-sign"; "slow-bread" ]);
  are_in "moves nowhere" renamed;
  ignore (does run "design_project" [ "designs", names [ "order-desk" ]; inside "야시장" ] : told);
  is "one that a Keeper moved meanwhile" true (arranges "느린 빵집" ~into:[] ~out:[ "order-desk" ]);
  let moved = [ Some "느린 빵집"; Some "야시장"; None ] in
  are_in "stays where it went" moved;
  is "a name that no design has any more" false (arranges ~was:bakery "동네 책방" ~into:[ "shop-sign" ] ~out:[]);
  are_in "is no project to rename" moved

let a_person_lets_a_keeper_in_to_a_project ~sw folder =
  let run = start ~sw folder in
  let draws keeper design more = ignore (begins ~keeper run design (a_page :: more) : told) in
  draws "bakery" "slow-bread" [ inside bakery ];
  draws "sign-painter" "shop-sign" [ inside bakery ];
  draws "bakery" "old-leaflet" [];
  let reads keeper designs =
    List.map (fun design -> not (call ~keeper run "design_read" [ "of", string (design ^ "/1") ]).refused) designs in
  let lets_in keeper = match operates run (action "let_in" [ inside bakery; "keeper", string keeper ]) with
    | "confirmed", result, Some Call.May_change -> ok (Argument_shape.(read (closed Board.keepers)) "let_in" result)
    | ending, result, (Some _ | None) -> Alcotest.failf "%s %s" ending (Yojson.Safe.to_string result) in
  let come_into_all what keepers = texts what keepers (the_project run).keepers in
  come_into_all "each comes into its own only" [];
  texts "one of them is let in" [ "miller" ] (lets_in "miller");
  is "and reads what is in the project, and nothing else" true
    (reads "miller" [ "slow-bread"; "shop-sign"; "old-leaflet" ] = [ true; true; false ]);
  texts "so is one that made a design there" [ "bakery"; "miller" ] (lets_in "bakery");
  is "and reads the other one" true (reads "bakery" [ "shop-sign" ] = [ true ]);
  come_into_all "as the board says" [ "bakery"; "miller" ];
  draws "sign-painter" "order-desk" [ inside bakery ];
  come_into_all "a design that comes later is closed" [];
  texts "until somebody is let in again" [ "miller" ] (lets_in "miller");
  is "and reads it, too" true (reads "miller" [ "order-desk" ] = [ true ])

let () =
  let test name run = Alcotest.test_case name `Quick (with_folder run) in
  Alcotest.run "design_studio_projects" [
    "a design", [
      test "comes to those that it looks like" a_new_design_comes_to_those_it_looks_like;
      test "moves with the others of a call, or none does" all_of_them_move_or_none;
      test "says whose foundation it has" its_card_says_whose_foundation_it_has ];
    "a Keeper", [
      test "begins with what is there" a_keeper_begins_with_what_is_there;
      test "hears whom to ask from outside" one_that_is_outside_hears_whom_to_ask;
      test "finds every design of a long project" a_long_project_loses_no_design;
      test "hears of all projects at first" the_first_reading_begins_with_what_is_there ];
    "a person", [
      test "sees what the designs share" a_person_sees_what_its_designs_share;
      test "sees a foundation alone and its specimen" a_foundation_alone_is_drawn_beside_its_specimen;
      test "puts designs together" a_person_puts_designs_together;
      test "lets a Keeper in to a project" a_person_lets_a_keeper_in_to_a_project ] ]
