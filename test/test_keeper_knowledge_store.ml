module K = Keeper_knowledge
module Store = Keeper_knowledge_store
module Sql = Sqlite3

let ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Store.error_to_string error)
;;

let same what expected found = if expected <> found then Alcotest.failf "%s differs" what
let text words = Result.get_ok (K.text words)

let with_path f () =
  let directory = Filename.temp_dir "keeper-knowledge-" "" in
  Fun.protect
    ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
      Unix.rmdir directory)
    (fun () -> f (Filename.concat directory "keeper.knowledge.db"))
;;

let all_open (_ : K.source) = K.Open
let roomy (_ : K.scope) = 1_000
let public row = { K.row; private_to = None }

let commit ?(answers = 0) ?(capacity = roomy) store question operations =
  ok
    (Store.commit
       store
       ~at:1.5
       ~answers
       ~capacity
       ~source_state:all_open
       question
       operations)
;;

(* The expected store is written by hand, not taken from the functions that
   decide the change. *)
let answers_are_kept path =
  let store = ok (Store.open_ ~path) in
  same "a new store" K.empty (ok (Store.read store));
  Alcotest.(check int) "its owner's alone" 0o600 (Unix.stat path).st_perm;
  let create kind binding words row =
    K.Create { kind; scope = Keeper_wide; binding; text = text words; cites = [ row ] }
  in
  let first =
    [ create Constraint Standing "one" "7:0"; create Lesson (Until_ends (Task "t")) "two" "7:1" ]
  in
  let second =
    [ K.Revise { item = 0; text = text "하나"; cites = [ "9:0" ] }
    ; Merge
        { items = [ 0; 1 ]
        ; kind = Decision
        ; scope = Keeper_wide
        ; binding = Until_ends (Goal "g")
        ; text = text "both"
        ; cites = [ "9:0" ]
        }
    ]
  in
  let third = [ K.Retract { item = 2 } ] in
  ignore (commit store { shown = []; rows = [ public "7:0"; public "7:1" ]; upto = 8 } first);
  ignore (commit ~answers:1 store { shown = [ 0; 1 ]; rows = [ public "9:0" ]; upto = 10 } second);
  ignore (commit ~answers:2 store { shown = [ 2 ]; rows = []; upto = 11 } third);
  let item id kind binding words rows status =
    { K.id
    ; kind
    ; scope = Keeper_wide
    ; binding
    ; text = text words
    ; evidence = List.map public rows
    ; status
    }
  in
  let expected =
    { K.next_id = 3
    ; answers = 3
    ; read_to = 11
    ; items =
        [ item 0 Constraint Standing "하나" [ "7:0"; "9:0" ] (Superseded (2, 1))
        ; item 1 Lesson (Until_ends (Task "t")) "two" [ "7:1" ] (Superseded (2, 1))
        ; item 2 Decision (Until_ends (Goal "g")) "both" [ "7:0"; "9:0"; "7:1"; "9:0" ] (Retracted 2)
        ]
    }
  in
  let again = ok (Store.open_ ~path) in
  same "the store" expected (ok (Store.read again));
  same
    "the answers"
    [ { Store.number = 0; at = 1.5; read_to = 8; operations = first }
    ; { number = 1; at = 1.5; read_to = 10; operations = second }
    ; { number = 2; at = 1.5; read_to = 11; operations = third }
    ]
    (ok (Store.answers again))
;;

(* The question need not show an item for it to fill the core. *)
let an_item_not_shown_still_counts path =
  let store = ok (Store.open_ ~path) in
  let capacity (_ : K.scope) = 40 in
  let create letter =
    [ K.Create
        { kind = Constraint
        ; scope = Keeper_wide
        ; binding = Standing
        ; text = text (String.make 20 letter)
        ; cites = [ "7:0" ]
        }
    ]
  in
  let question = { K.shown = []; rows = [ public "7:0" ]; upto = 8 } in
  same "the first" Store.Committed (commit ~capacity store question (create 'a'));
  same
    "the second"
    (Store.Rejected [ 0, K.Core_full ])
    (commit ~answers:1 ~capacity store question (create 'b'))
;;

let pick rng values = List.nth values (Random.State.int rng (List.length values))
let one_in rng n = Random.State.int rng n = 0
let some rng most make = List.init (Random.State.int rng (most + 1)) (fun _ -> make ())
let people = [ "ann"; "bo" ]
let sources = [ K.Task "task-1"; Task "task-2"; Goal "goal-1"; Goal "goal-2" ]

(* An answer that is mostly one the laws accept. *)
let random_answer rng (store : K.store) =
  let private_to = if one_in rng 4 then Some (pick rng people) else None in
  let rows =
    List.init
      (1 + Random.State.int rng 4)
      (fun place ->
         { K.row = Printf.sprintf "%d:%d" store.read_to place
         ; private_to = (if one_in rng 3 then None else private_to)
         })
  in
  let row () = if one_in rng 25 then "elsewhere" else (pick rng rows).row in
  let cites () = if one_in rng 25 then [] else row () :: some rng 1 row in
  let ids = List.map (fun (item : K.item) -> item.id) store.items in
  let shown = List.filter (fun _ -> not (one_in rng 8)) ids in
  let item () = if ids = [] || one_in rng 30 then 999 else pick rng ids in
  let kind () = pick rng [ K.Constraint; Preference; Decision; Lesson; Commitment ] in
  let scope () =
    match private_to with
    | Some person when not (one_in rng 12) -> K.Actor person
    | Some _ | None -> if one_in rng 6 then Actor (pick rng people) else Keeper_wide
  in
  let binding () =
    if Random.State.bool rng then K.Standing else Until_ends (pick rng sources)
  in
  let words () =
    text
      (Printf.sprintf
         "규칙 %d%s"
         (Random.State.int rng 1000)
         (String.make (Random.State.int rng 30) 'x'))
  in
  let operation () =
    match Random.State.int rng 10 with
    | 0 | 1 | 2 | 3 ->
      K.Create
        { kind = kind (); scope = scope (); binding = binding (); text = words (); cites = cites () }
    | 4 | 5 -> Confirm { item = item (); cites = cites () }
    | 6 | 7 -> Revise { item = item (); text = words (); cites = cites () }
    | 8 ->
      Merge
        { items = item () :: some rng 1 item
        ; kind = kind ()
        ; scope = scope ()
        ; binding = binding ()
        ; text = words ()
        ; cites = cites ()
        }
    | _ -> Retract { item = item () }
  in
  { K.shown; rows; upto = store.read_to + 1 + Random.State.int rng 5 }, some rng 3 operation
;;

(* The file gives the laws only the items an answer can depend on. After each
   answer it must hold what they make of the whole store in memory, and its
   log the answers that were applied. *)
let the_file_follows_the_laws () =
  let changed = ref 0 and refused = ref 0 and full = ref 0 in
  let late = ref 0 and ended = ref 0 in
  for seed = 1 to 16 do
    with_path
      (fun path ->
         let rng = Random.State.make [| seed |] in
         let file = ok (Store.open_ ~path) in
         let states = Hashtbl.create 4 in
         let source_state source =
           Option.value (Hashtbl.find_opt states source) ~default:K.Open
         in
         let capacity = function
           | K.Keeper_wide -> 100
           | Actor _ -> 60
         in
         let expected = ref K.empty and log = ref [] in
         for step = 1 to 30 do
           List.iter
             (fun source ->
                if one_in rng 6
                then Hashtbl.replace states source (pick rng [ K.Open; Ended; Unreadable; Open ]))
             sources;
           let before = !expected in
           let question, operations = random_answer rng before in
           let is_late = before.answers > 0 && one_in rng 10 in
           let answers = if is_late then before.answers - 1 else before.answers in
           let at = float_of_int step in
           let found =
             ok (Store.commit file ~at ~answers ~capacity ~source_state question operations)
           in
           let what = Printf.sprintf "seed %d, answer %d" seed step in
           (if is_late
            then (
              same what Store.Moved found;
              incr late)
            else (
              match K.commit ~capacity ~source_state question before operations with
              | Error refusals ->
                same what (Store.Rejected refusals) found;
                incr refused;
                if List.exists (fun (_, why) -> why = K.Core_full) refusals then incr full
              | Ok after ->
                same what Store.Committed found;
                if operations <> [] then incr changed;
                log
                := { Store.number = before.answers; at; read_to = after.read_to; operations }
                   :: !log;
                expected := after));
           same (what ^ ": the file") !expected (ok (Store.read file))
         done;
         let again = ok (Store.open_ ~path) in
         same (Printf.sprintf "seed %d, opened again" seed) !expected (ok (Store.read again));
         same (Printf.sprintf "seed %d, the log" seed) (List.rev !log) (ok (Store.answers again));
         List.iter
           (fun (item : K.item) -> if item.status <> Active then incr ended)
           !expected.items)
      ()
  done;
  List.iter
    (fun (what, count) -> if !count = 0 then Alcotest.failf "no %s was tried" what)
    [ "change", changed
    ; "refusal", refused
    ; "full core", full
    ; "late answer", late
    ; "ending", ended
    ]
;;

let refused what path =
  match Store.open_ ~path with
  | Error (Store.Refused _) -> ()
  | Error (Unavailable detail) -> Alcotest.failf "%s: unavailable: %s" what detail
  | Ok (_ : Store.t) -> Alcotest.failf "%s was opened" what
;;

let bytes path = In_channel.with_open_bin path In_channel.input_all

let wrong_stores_are_refused () =
  let is_refused what spoil =
    with_path
      (fun path ->
         let store = ok (Store.open_ ~path) in
         ignore
           (commit
              store
              { shown = []; rows = [ public "7:0" ]; upto = 8 }
              [ K.Create
                  { kind = Constraint
                  ; scope = Keeper_wide
                  ; binding = Standing
                  ; text = text "one"
                  ; cites = [ "7:0" ]
                  }
              ]);
         spoil path;
         let before = bytes path in
         refused what path;
         Alcotest.(check bool) (what ^ ": left as it is") true (String.equal before (bytes path)))
      ()
  in
  let sql statement path =
    let db = Sql.db_open path in
    Fun.protect
      ~finally:(fun () -> ignore (Sql.db_close db : bool))
      (fun () -> Sql.Rc.check (Sql.exec db statement))
  in
  is_refused "a file that is no database" (fun path ->
    Out_channel.with_open_bin path (fun channel -> output_string channel (String.make 4096 'x')));
  List.iter
    (fun (what, statement) -> is_refused what (sql statement))
    [ "another version", "PRAGMA user_version = 2"
    ; "another journal", "PRAGMA journal_mode = DELETE"
    ; "a missing table", "DROP TABLE evidence"
    ; "an unknown kind", "UPDATE items SET kind = 'rumour'"
    ; "an item without words", "UPDATE items SET words = ' '"
    ; ( "a negative number"
      , "PRAGMA ignore_check_constraints = ON; UPDATE answers SET read_to = -1" )
    ; "a successor that is not there", "UPDATE items SET superseded_by = 9, ended_in = 0"
    ; "evidence of no item", "INSERT INTO evidence VALUES (9, 0, '7:0', NULL)"
    ; "an active item without evidence", "DELETE FROM evidence"
    ; "a private row under an item for every turn", "UPDATE evidence SET private_to = 'ann'"
    ]
;;

let a_missing_directory_is_unavailable path =
  match Store.open_ ~path:(Filename.concat path "in no directory") with
  | Error (Store.Unavailable _) -> ()
  | Error (Refused detail) -> Alcotest.failf "refused: %s" detail
  | Ok (_ : Store.t) -> Alcotest.fail "opened"
;;

(* The proofs cover who receives what. This checks that the names reach them:
   the same person and the same Goal on both sides. *)
let a_turn_receives_by_name () =
  let create kind scope binding words =
    K.Create { kind; scope; binding; text = text words; cites = [ "7:0" ] }
  in
  let store =
    K.commit
      ~capacity:roomy
      ~source_state:all_open
      { shown = []; rows = [ public "7:0" ]; upto = 8 }
      K.empty
      [ create Constraint Keeper_wide Standing "for every turn"
      ; create Preference (Actor "ann") Standing "for ann"
      ; create Decision Keeper_wide (Until_ends (Task "t")) "until the Task ends"
      ; create Commitment Keeper_wide (Until_ends (Goal "g")) "until the Goal ends"
      ; create Lesson Keeper_wide Standing "found by a search"
      ]
    |> function
    | Ok store -> store
    | Error (_ : (int * K.refusal) list) -> Alcotest.fail "the items were refused"
  in
  let goal_ended = function
    | K.Goal "g" -> K.Ended
    | Task _ | Goal _ -> Open
  in
  let received ?(source_state = all_open) heard_by =
    K.recall ~source_state { heard_by; works = [ Task "t" ] } store ~ranked:[ 4; 3 ] ~room:1_000
    |> List.map (fun (item : K.item) -> item.id)
  in
  let ids = Alcotest.(check (list int)) in
  ids "a turn that others see" [ 0; 2; 4; 3 ] (received Shared);
  ids "a turn alone with ann" [ 0; 1; 2; 4; 3 ] (received (Alone_with "ann"));
  ids "a turn alone with bo" [ 0; 2; 4; 3 ] (received (Alone_with "bo"));
  ids "after the Goal ended" [ 0; 2; 4 ] (received ~source_state:goal_ended Shared);
  Alcotest.(check (list bool))
    "in effect after the Goal ended"
    [ true; true; true; false; true ]
    (List.map (K.in_effect ~source_state:goal_ended) store.items)
;;

let () =
  Alcotest.run
    "keeper_knowledge_store"
    [ ( "store"
      , [ Alcotest.test_case "answers are kept" `Quick (with_path answers_are_kept)
        ; Alcotest.test_case
            "an item not shown still counts"
            `Quick
            (with_path an_item_not_shown_still_counts)
        ; Alcotest.test_case "the file follows the laws" `Quick the_file_follows_the_laws
        ; Alcotest.test_case "wrong stores are refused" `Quick wrong_stores_are_refused
        ; Alcotest.test_case
            "a missing directory is unavailable"
            `Quick
            (with_path a_missing_directory_is_unavailable)
        ] )
    ; "turn", [ Alcotest.test_case "a turn receives by name" `Quick a_turn_receives_by_name ]
    ]
;;
