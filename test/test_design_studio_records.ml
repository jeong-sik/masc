(* masc.design_studio_worker, what it writes down: a call makes one draft
   however often it comes, a number never means two drafts, only those who may
   come in do, and what was changed on the disk is not taken for what was
   said. *)

open Design_studio_worker
module Records = Design_records_laws

let check = Alcotest.(check string)
let numbers = Alcotest.(check (list int))
let texts = Alcotest.(check (list string))
let ok = function Ok value -> value | Error why -> Alcotest.fail why
let refused = function Ok _ -> Alcotest.fail "it was taken" | Error (_ : string) -> ()

let with_state run () =
  let folder = Filename.temp_dir "design-records" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> run folder)

(* One run of the worker on this folder. *)
type run = { store : Store.t; names : Names.t; kept : Bytes.t }

let start state =
  { store = Store.create ~state; names = Names.create (Filename.concat state "names");
    kept = Bytes.create (Filename.concat state "kept") }

let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)

let design ?(owner = "bakery") name =
  { Designs.name; brief = "하루 세 번 굽는 동네 빵집"; lang = "ko"; frames = [ "390"; "1440" ]; owner = Some owner; at = 1. }

let made = function Designs.Made -> "made" | Used_before _ -> "used before"
let make run design = made (ok (Store.write run.store (fun db -> Designs.make db run.names design)))

let words = { Words.lang = "ko"; foundation = None; sheet = Bytes.name "<p>빵</p>"; parts = []; pictures = []; fonts = [] }

let keep ?(who = "bakery") ?parent run hash =
  let change = { Drafts.marks = Some [ "e1", "e2" ]; edited = [ "제목"; "e1" ]; stayed = [] } in
  let fresh = {
    Drafts.came_from = Option.map (fun parent -> parent, change) parent;
    took = [ Foundation.Colour, "other/3" ]; wears = None; words = ok (Words.put run.kept words);
    frames = [ "390" ]; note = "제목을 더 크게"; read_off = None } in
  match ok (Store.write run.store (fun db ->
      Drafts.keep db run.names ~design:"slow-bread" ~now:2. { Drafts.who; hash } fresh)) with
  | Records.Next n -> n
  | Already n -> -n

let numbers_of run =
  List.map (fun (draft : Drafts.t) -> draft.n) (ok (Store.read run.store (fun db -> Drafts.of_design db "slow-bread")))

(* -- Numbers. -- *)

let a_call_makes_one_draft state =
  let run = start state in
  check "a new name" "made" (make run (design "slow-bread"));
  Alcotest.(check int) "the first" 1 (keep run "a");
  Alcotest.(check int) "another Keeper" 2 (keep run ~who:"sign-painter" "a");
  Alcotest.(check int) "from the first" 3 (keep run ~parent:1 "b");
  Alcotest.(check int) "from the first, too" 4 (keep run ~who:"sign-painter" ~parent:1 "b");
  let later = start state in
  Alcotest.(check int) "the same call to another run of the worker" (-3) (keep later ~parent:1 "b");
  numbers "all of them" [ 4; 3; 2; 1 ] (numbers_of later);
  let read act = ok (Store.read later.store act) in
  numbers "what else came from the first" [ 3 ]
    (read (fun db -> Drafts.also_from db ~design:"slow-bread" ~parent:1 4));
  match read (fun db -> Drafts.find db ~design:"slow-bread" 3), read (fun db -> Drafts.change db ~design:"slow-bread" 3) with
  | Some draft, Some change ->
    check "its note" "제목을 더 크게" draft.note;
    Alcotest.(check (option int)) "its parent" (Some 1) draft.parent;
    Alcotest.(check bool) "what it took" true (draft.took = [ Foundation.Colour, "other/3" ]);
    texts "what was edited" [ "제목"; "e1" ] change.edited
  | (Some _ | None), (Some _ | None) -> Alcotest.fail "it is not as it was kept"

let a_number_is_not_given_twice state =
  let run = start state in
  check "a new name" "made" (make run (design "slow-bread"));
  Alcotest.(check int) "the first" 1 (keep run "a");
  (* It stopped after the number and before the draft. *)
  ok (Names.give_out run.names "slow-bread" { Names.draft = 2; version = None });
  Alcotest.(check int) "the number is passed over" 3 (keep (start state) "b");
  write (Filename.concat (Filename.concat state "names") "slow-bread") "{\"draft\":";
  refused (Store.write run.store (fun db ->
      Drafts.keep db run.names ~design:"slow-bread" ~now:3. { Drafts.who = "bakery"; hash = "c" }
        { Drafts.came_from = None; took = []; wears = None; words = ""; frames = []; note = ""; read_off = None }));
  numbers "nothing without a number that is sure" [ 3; 1 ] (numbers_of run)

let a_name_outlives_the_tables state =
  let run = start state in
  ignore (ok (Names.claim run.names "slow-bread") : Names.claim);
  check "it stopped before the design was written down" "made" (make (start state) (design "slow-bread"));
  Alcotest.(check int) "the first" 1 (keep run "a");
  List.iter (fun name ->
      if String.starts_with ~prefix:"design-" name then Sys.remove (Filename.concat state name))
    (Array.to_list (Sys.readdir state));
  let later = start state in
  check "its drafts are somewhere else" "used before" (make later (design "slow-bread"));
  check "another name" "made" (make later (design "rye"))

(* -- Who comes in. -- *)

let only_those_who_may_come_in_do state =
  let run = start state in
  List.iter (fun one -> check "a new name" "made" (make run one))
    [ design "slow-bread"; design ~owner:"sign-painter" "ferry-ticket" ];
  let door keeper name = match ok (Store.read run.store (fun db -> Designs.door db ~keeper name)) with
    | Designs.Open _ -> "open"
    | Closed _ -> "closed"
    | Nothing_there -> "nothing there" in
  let let_in enabled = ok (Store.write run.store (fun db ->
      Designs.let_in db ~design:"slow-bread" ~keeper:"sign-painter" ~now:2. enabled)) in
  check "whoever made it" "open" (door "bakery" "slow-bread");
  check "somebody else" "closed" (door "sign-painter" "slow-bread");
  let_in true;
  check "let in" "open" (door "sign-painter" "slow-bread");
  texts "all that are open to them" [ "ferry-ticket"; "slow-bread" ]
    (List.map (fun (design : Designs.t) -> design.name)
       (ok (Store.read run.store (fun db -> Designs.open_to db ~keeper:"sign-painter"))));
  let_in false;
  check "no longer" "closed" (door "sign-painter" "slow-bread");
  check "no such design" "nothing there" (door "bakery" "rye");
  check "one that the operator began" "made" (make run { (design "house") with Designs.owner = None });
  check "a Keeper of that name" "closed" (door "operator" "house")

(* -- Bytes. -- *)

let changed_bytes_are_not_what_was_said state =
  let run = start state in
  let name = ok (Words.put run.kept words) in
  Alcotest.(check bool) "as they were" true (ok (Words.get run.kept name) = words);
  let folder = Filename.concat (Bytes.folder run.kept) (String.sub name 0 2) in
  write (Filename.concat folder name) "{}";
  refused (Words.get run.kept name);
  Alcotest.(check bool) "said again" true (String.equal name (ok (Words.put run.kept words)));
  Alcotest.(check bool) "as they were again" true (ok (Words.get run.kept name) = words)

(* -- The lines of a foundation. -- *)

let line ?(needs = []) key sort =
  { Foundation.Laws.key; sort; needs; text = { Foundation.written = key ^ " = 1"; wrong = None } }

let foundation lines = { Foundation.name = "slow-bread"; about = None; lines }
let keys { Foundation.lines; _ } = List.map (fun (line : Foundation.line) -> line.key) lines

let facets_of_two_designs_come_together (_ : string) =
  let open Foundation in
  let own = foundation [ line "paper" (Under Colour); line "rule" (Under Colour) ~needs:[ "paper" ];
                         line "title.face" (Under Type); line "text.track" (Under Type); line "gap" (Under Space) ] in
  let colours = foundation [ line "paper" (Under Colour) ~needs:[ "clay" ]; line "clay" (Under Colour) ] in
  let letters = foundation [ line "title.face" (Under Type); line "text.size" (Under Scale) ] in
  let crossed, stayed = cross [ Type, letters; Colour, colours ] own in
  texts "every name that it needs" [ "clay"; "gap"; "paper"; "rule"; "text.track"; "title.face" ]
    (List.sort String.compare (keys crossed));
  texts "a facet that the other one has no line for" [ "text.track" ] stayed;
  texts "what has another line" [ "clay"; "paper" ] (changed (Some own) (Some crossed))

let a_flaw_is_told (_ : string) =
  let open Foundation in
  let order lines = match order (Some (foundation lines)) with
    | Ok names -> String.concat " " names
    | Error (Cannot_be_read lines) -> Printf.sprintf "%d cannot be read" (List.length lines)
    | Error (Decided_twice name) -> name ^ " twice"
    | Error (One_in_css { first; later }) -> Printf.sprintf "%s and %s are %s" first later (in_css first)
    | Error (Lacks { who; what }) -> who ^ " lacks " ^ what
    | Error (Runs_in_a_circle names) -> "a circle of " ^ String.concat " " names in
  let ink = line "ink" (Under Colour) ~needs:[ "paper" ] and paper = line "paper" (Under Colour) in
  let promise = line "keep contrast(ink, paper)" (Promise (Some Colour)) ~needs:[ "ink"; "paper" ] in
  check "each after what it needs" "paper ink" (order [ promise; ink; paper ]);
  check "a name of a promise" "keep contrast(ink, paper) lacks paper" (order [ line "ink" (Under Colour); promise ]);
  check "a circle" "a circle of ink paper" (order [ ink; line "paper" (Under Colour) ~needs:[ "ink" ] ]);
  check "one name for the page" "title.size and title-size are --title-size"
    (order [ line "title.size" (Under Scale); paper; line "title-size" (Under Scale) ]);
  check "a line that cannot be read" "1 cannot be read"
    (order [ paper; { ink with text = { written = "ink = ?"; wrong = Some "?" } } ]);
  refused (amend [ Laws.Drop "rule" ] (foundation [ paper ]))

(* What a Keeper is handed over must not be refused when it comes. *)
let a_flaw_is_mended (_ : string) =
  let open Foundation in
  let wrong key sort = { (line key sort) with Laws.text = { written = key ^ " = ?"; wrong = Some "?" } } in
  let promise = { (wrong "keep sizes" (Promise None)) with Laws.key = "keep sizes = ?" } in
  let mends what expected lines =
    let flawed = foundation lines in
    let mending = match order (Some flawed) with
      | Ok (_ : string list) -> Alcotest.fail "it is in order"
      | Error flaw -> mending flawed flaw in
    texts what expected (List.map (function Write begun -> begun ^ "1" | Drop key -> "drop " ^ key) mending);
    (* The engine reads a line that is written to its end. *)
    let change = function
      | Drop key -> Laws.Drop key
      | Write "keep " -> Laws.Put (line "keep sizes" (Promise (Some Scale)))
      | Write begun -> Laws.Put (line (List.hd (String.split_on_char ' ' begun)) (Under Colour)) in
    match amend (List.map change mending) flawed with
    | Error name -> Alcotest.fail ("there is no " ^ name)
    | Ok mended -> Alcotest.(check bool) "it is in order then" true (Result.is_ok (order (Some mended))) in
  let ink = line "ink" (Under Colour) ~needs:[ "paper" ] in
  mends "names and promises" [ "paper = 1"; "drop keep sizes = ?"; "keep 1" ] [ wrong "paper" (Under Colour); ink; promise ];
  mends "one line written twice" [ "drop keep sizes = ?"; "keep 1" ] [ promise; promise ];
  mends "one name for the page" [ "drop title-size" ]
    [ line "title.size" (Under Scale); wrong "title-size" (Under Scale) ];
  mends "a name that nobody decides" [ "ink = 1" ] [ ink ]

let () =
  let test name run = Alcotest.test_case name `Quick (with_state run) in
  Alcotest.run "design_studio_records" [
    "numbers", [
      test "a call makes one draft" a_call_makes_one_draft;
      test "a number is not given twice" a_number_is_not_given_twice;
      test "a name outlives the tables" a_name_outlives_the_tables ];
    "who comes in", [ test "only those who may" only_those_who_may_come_in_do ];
    "bytes", [ test "changed ones are refused" changed_bytes_are_not_what_was_said ];
    "a foundation", [
      test "facets of two designs come together" facets_of_two_designs_come_together;
      test "a flaw is told" a_flaw_is_told;
      test "a flaw is mended" a_flaw_is_mended ] ]
