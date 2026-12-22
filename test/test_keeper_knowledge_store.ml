module K = Keeper_knowledge
module Store = Keeper_knowledge_store
module Sql = Sqlite3

let ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Store.error_to_string error)
;;

let same what expected found = if expected <> found then Alcotest.failf "%s differs" what

let is_unavailable what = function
  | Error (Store.Unavailable _) -> ()
  | Error (Refused detail) -> Alcotest.failf "%s: refused: %s" what detail
  | Ok _ -> Alcotest.failf "%s: it worked" what
;;

let with_path f () =
  let directory = Filename.temp_dir "keeper-knowledge-" "" in
  Fun.protect
    ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
      Unix.rmdir directory)
    (fun () -> f (Filename.concat directory "keeper.knowledge.db"))
;;

let bytes path = In_channel.with_open_bin path In_channel.input_all

let sql statement path =
  let db = Sql.db_open path in
  Fun.protect
    ~finally:(fun () -> ignore (Sql.db_close db : bool))
    (fun () -> Sql.Rc.check (Sql.exec db statement))
;;

let all_open (_ : K.source) = K.Open
let roomy (_ : K.scope) = 1_000
let text words = Result.get_ok (K.text words)
let public row = { K.row; private_to = None }

let create ?(scope = K.Keeper_wide) ?(binding = K.Standing) kind words row =
  K.Create { kind; scope; binding; text = text words; cites = [ row ] }
;;

let position store = fst (ok (Store.read store))
let held store = snd (ok (Store.read store))

let commit ?(capacity = roomy) ?(source_state = all_open) store position question operations =
  Store.commit store ~at:1.5 position ~capacity ~source_state question operations
;;

(* An answer to a question made from the store as it is now. *)
let answer ?capacity ?source_state store question operations =
  ok (commit ?capacity ?source_state store (position store) question operations)
;;

let one_rule = { K.shown = []; rows = [ public "7:0" ]; upto = 8 }, [ create Constraint "one" "7:0" ]
let add_one_rule store position = commit store position (fst one_rule) (snd one_rule)

(* The expected store is written by hand, not taken from the functions that
   decide the change. *)
let answers_are_kept path =
  let store = ok (Store.open_ ~path) in
  same "a new store" K.empty (held store);
  Alcotest.(check int) "its owner's alone" 0o600 (Unix.stat path).st_perm;
  let hers = { K.row = "12:0"; private_to = Some "ann" } in
  let answers =
    [ ( { K.shown = []; rows = [ public "7:0"; public "7:1" ]; upto = 8 }
      , [ create Constraint "one" "7:0"
        ; create Lesson ~binding:(Until_ends (Task "t")) "two" "7:1"
        ] )
    ; ( { shown = [ 0; 1 ]; rows = [ public "9:0" ]; upto = 10 }
      , [ K.Revise { item = 0; text = text "하나"; cites = [ "9:0" ] }
        ; Merge
            { items = [ 0; 1 ]
            ; kind = Decision
            ; scope = Keeper_wide
            ; binding = Until_ends (Goal "g")
            ; text = text "both"
            ; cites = [ "9:0" ]
            }
        ] )
    ; { shown = [ 2 ]; rows = []; upto = 11 }, [ Retract { item = 2 } ]
    ; ( { shown = []; rows = [ hers ]; upto = 13 }
      , [ create Preference ~scope:(Actor "ann") "hers" "12:0" ] )
    ]
  in
  List.iter
    (fun (question, operations) ->
       same "an answer" Store.Committed (answer store question operations))
    answers;
  let item ?(scope = K.Keeper_wide) ?(binding = K.Standing) id kind words evidence status =
    { K.id; kind; scope; binding; text = text words; evidence; status }
  in
  let expected =
    { K.next_id = 4
    ; answers = 4
    ; read_to = 13
    ; items =
        [ item 0 Constraint "하나" [ public "7:0"; public "9:0" ] (Superseded (2, 1))
        ; item
            1
            Lesson
            ~binding:(Until_ends (Task "t"))
            "two"
            [ public "7:1" ]
            (Superseded (2, 1))
        ; item
            2
            Decision
            ~binding:(Until_ends (Goal "g"))
            "both"
            (List.map public [ "7:0"; "9:0"; "7:1"; "9:0" ])
            (Retracted 2)
        ; item 3 Preference ~scope:(Actor "ann") "hers" [ hers ] Active
        ]
    }
  in
  let again = ok (Store.open_ ~path) in
  same "the store" expected (held again);
  same
    "the log"
    (List.mapi
       (fun number ((question : K.question), operations) ->
          { Store.number; at = 1.5; read_to = question.upto; operations })
       answers)
    (ok (Store.answers again))
;;

(* The proofs say when an operation is refused. This checks what the file and
   the question tell them: who alone saw a row, whose an item is, and which
   Task or Goal ended. *)
let the_laws_get_the_names path =
  let store = ok (Store.open_ ~path) in
  let until_task = K.Until_ends (Task "x") in
  let until_goal = K.Until_ends (Goal "x") in
  same
    "the items"
    Store.Committed
    (answer
       store
       { shown = []; rows = [ public "7:0" ]; upto = 8 }
       [ create Decision ~binding:until_task "until the Task ends" "7:0"
       ; create Decision ~binding:until_goal "until the Goal ends" "7:0"
       ; create Preference ~scope:(Actor "ann") "for ann" "7:0"
       ]);
  let before = held store in
  let refused what ?source_state ?(shown = []) ?(rows = [ public "9:0" ]) operation why =
    same
      what
      (Store.Rejected [ 0, why ])
      (answer ?source_state store { shown; rows; upto = 10 } [ operation ])
  in
  let ann_saw = [ { K.row = "9:0"; private_to = Some "ann" } ] in
  let task_ended = function
    | K.Task "x" -> K.Ended
    | Task _ | Goal _ -> Open
  in
  let goal_unreadable = function
    | K.Goal "x" -> K.Unreadable
    | Task _ | Goal _ -> Open
  in
  let confirm item = K.Confirm { item; cites = [ "9:0" ] } in
  refused
    "a rule for every turn, from what ann alone saw"
    ~rows:ann_saw
    (create Constraint "leak" "9:0")
    Wider_than_question;
  refused
    "an item of bo's, from what ann alone saw"
    ~rows:ann_saw
    (create Preference ~scope:(Actor "bo") "leak" "9:0")
    Wider_than_question;
  refused
    "a rule for every turn, beside ann's item"
    ~shown:[ 2 ]
    (create Constraint "leak" "9:0")
    Wider_than_question;
  refused
    "an item of an ended Task"
    ~source_state:task_ended
    ~shown:[ 0; 1 ]
    (confirm 0)
    (Source_ended 0);
  refused
    "an item of a Goal that cannot be read"
    ~source_state:goal_unreadable
    ~shown:[ 0; 1 ]
    (confirm 1)
    (Source_unreadable 1);
  refused
    "a new item of an ended Task"
    ~source_state:task_ended
    (create Lesson ~binding:until_task "late" "9:0")
    Binding_ended;
  refused
    "a new item of a Goal that cannot be read"
    ~source_state:goal_unreadable
    (create Lesson ~binding:until_goal "late" "9:0")
    Binding_unreadable;
  same "the store after refusals" before (held store);
  same
    "the Goal's item while the Task has ended"
    Store.Committed
    (answer
       ~source_state:task_ended
       store
       { shown = [ 0; 1 ]; rows = [ public "9:0" ]; upto = 10 }
       [ confirm 1 ])
;;

(* An item fills its scope's core even when the question does not show it. *)
let items_not_shown_still_count () =
  List.iter
    (fun (kind, scope) ->
       with_path
         (fun path ->
            let store = ok (Store.open_ ~path) in
            (* A line of twenty letters takes 23 bytes. *)
            let capacity other = if other = scope then 40 else 0 in
            let add letter =
              answer
                ~capacity
                store
                { shown = []; rows = [ public "7:0" ]; upto = 8 }
                [ create ~scope kind (String.make 20 letter) "7:0" ]
            in
            same "the first" Store.Committed (add 'a');
            same "the second" (Store.Rejected [ 0, K.Core_full ]) (add 'b'))
         ())
    [ K.Constraint, K.Keeper_wide
    ; Constraint, Actor "ann"
    ; Preference, Keeper_wide
    ; Preference, Actor "ann"
    ]
;;

let pick rng values = List.nth values (Random.State.int rng (List.length values))
let one_in rng n = Random.State.int rng n = 0
let people = [ "ann"; "bo" ]
let sources = [ K.Task "task-1"; Task "task-2"; Goal "goal-1"; Goal "goal-2" ]

(* A question about one person at most, and an answer that the laws often
   accept. Every draw is bound by its own [let]: OCaml does not say in which
   order it evaluates arguments, and a seed must always give one answer. *)
let random_answer rng (store : K.store) =
  let person = if one_in rng 3 then Some (pick rng people) else None in
  let whose = Option.fold ~none:K.Keeper_wide ~some:(fun person -> K.Actor person) person in
  let rows =
    List.init
      (1 + Random.State.int rng 3)
      (fun place -> { K.row = Printf.sprintf "%d:%d" store.read_to place; private_to = person })
  in
  let shown =
    List.filter
      (fun (item : K.item) ->
         (item.scope = Keeper_wide || item.scope = whose) && not (one_in rng 2))
      store.items
  in
  let may_change =
    List.filter (fun (item : K.item) -> item.status = Active && item.scope = whose) shown
  in
  let cites () =
    if one_in rng 30
    then []
    else if one_in rng 30
    then [ "elsewhere" ]
    else [ (pick rng rows).row ]
  in
  let item () =
    if one_in rng 30
    then Random.State.int rng (store.next_id + 1)
    else (pick rng may_change).id
  in
  let kind () = pick rng [ K.Constraint; Preference; Decision; Lesson; Commitment ] in
  let scope () =
    if one_in rng 30 then pick rng [ K.Keeper_wide; Actor "ann"; Actor "bo" ] else whose
  in
  let binding () =
    if Random.State.bool rng then K.Standing else Until_ends (pick rng sources)
  in
  let words () =
    let number = Random.State.int rng 1000 in
    let more = Random.State.int rng 30 in
    text (Printf.sprintf "규칙 %d%s" number (String.make more 'x'))
  in
  let operation (_ : int) =
    let choice = if may_change = [] then 0 else Random.State.int rng 10 in
    if choice <= 3
    then (
      let kind = kind () in
      let scope = scope () in
      let binding = binding () in
      let text = words () in
      K.Create { kind; scope; binding; text; cites = cites () })
    else if choice <= 5
    then (
      let item = item () in
      Confirm { item; cites = cites () })
    else if choice <= 7
    then (
      let item = item () in
      let text = words () in
      Revise { item; text; cites = cites () })
    else if choice = 8
    then (
      let first = item () in
      let second = item () in
      let kind = kind () in
      let scope = scope () in
      let binding = binding () in
      let text = words () in
      Merge { items = [ first; second ]; kind; scope; binding; text; cites = cites () })
    else Retract { item = item () }
  in
  let operations = List.init (Random.State.int rng 4) operation in
  let upto = store.read_to + 1 + Random.State.int rng 5 in
  { K.shown = List.map (fun (item : K.item) -> item.id) shown; rows; upto }, operations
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
           | K.Keeper_wide -> 60
           | Actor _ -> 40
         in
         let expected = ref K.empty and log = ref [] in
         let now = ref (position file) in
         let earlier = ref !now in
         for step = 1 to 30 do
           List.iter
             (fun source ->
                if one_in rng 10
                then Hashtbl.replace states source (pick rng [ K.Open; Ended; Unreadable; Open ]))
             sources;
           let before = !expected in
           let question, operations = random_answer rng before in
           let is_late = before.answers > 0 && one_in rng 10 in
           let asked_at = if is_late then !earlier else !now in
           let at = float_of_int step in
           let found =
             ok (Store.commit file ~at asked_at ~capacity ~source_state question operations)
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
                expected := after;
                earlier := !now;
                now := position file));
           same (what ^ ": the file") (!now, !expected) (ok (Store.read file))
         done;
         let again = ok (Store.open_ ~path) in
         same (Printf.sprintf "seed %d, opened again" seed) !expected (held again);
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

(* The second item cannot be written when the answer and the first already
   are. Nothing of the answer may stay. *)
let an_answer_is_kept_whole path =
  let store = ok (Store.open_ ~path) in
  sql
    "CREATE TRIGGER cut BEFORE INSERT ON items WHEN NEW.id = 1 BEGIN SELECT RAISE(ABORT, 'cut'); END"
    path;
  (match
     commit
       store
       (position store)
       { shown = []; rows = [ public "7:0" ]; upto = 8 }
       [ create Constraint "one" "7:0"; create Constraint "two" "7:0" ]
   with
   | Error (_ : Store.error) -> ()
   | Ok (_ : Store.outcome) -> Alcotest.fail "the cut answer was committed");
  same "the store" K.empty (held store);
  same "the log" [] (ok (Store.answers store))
;;

(* A question can still be out when its store is deleted and made again, or
   put back from a copy. *)
let an_answer_stays_with_its_store path =
  let of_the_deleted = position (ok (Store.open_ ~path)) in
  Sys.remove path;
  let store = ok (Store.open_ ~path) in
  same "deleted and made again" Store.Moved (ok (add_one_rule store of_the_deleted));
  let copy = bytes path in
  same "its own answer" Store.Committed (ok (add_one_rule store (position store)));
  let of_the_replaced = position store in
  Out_channel.with_open_bin path (fun channel -> output_string channel copy);
  same "put back from a copy" Store.Moved (ok (add_one_rule store of_the_replaced));
  same "the store" K.empty (held store);
  same "another answer" Store.Committed (ok (add_one_rule store (position store)));
  same "as many answers again" Store.Moved (ok (add_one_rule store of_the_replaced))
;;

(* A process can stop after it made the file and before it made the tables. *)
let an_empty_file_becomes_a_store path =
  Out_channel.with_open_bin path ignore;
  let store = ok (Store.open_ ~path) in
  same "a new store" K.empty (held store);
  Alcotest.(check int) "its owner's alone" 0o600 (Unix.stat path).st_perm;
  Unix.chmod path 0o644;
  same "opened again" K.empty (held (ok (Store.open_ ~path)));
  Alcotest.(check int) "again its owner's alone" 0o600 (Unix.stat path).st_perm
;;

let wrong_stores_are_refused () =
  let is_refused what spoil =
    with_path
      (fun path ->
         let store = ok (Store.open_ ~path) in
         same "an answer" Store.Committed (ok (add_one_rule store (position store)));
         spoil path;
         let before = bytes path in
         (match Store.open_ ~path with
          | Error (Store.Refused _) -> ()
          | Error (Unavailable detail) -> Alcotest.failf "%s: unavailable: %s" what detail
          | Ok (_ : Store.t) -> Alcotest.failf "%s was opened" what);
         Alcotest.(check bool) (what ^ ": left as it is") true (String.equal before (bytes path)))
      ()
  in
  is_refused "a file that is no database" (fun path ->
    Out_channel.with_open_bin path (fun channel -> output_string channel (String.make 4096 'x')));
  is_refused "another program's database" (fun path ->
    Sys.remove path;
    sql "CREATE TABLE theirs (x)" path);
  List.iter
    (fun (what, statement) -> is_refused what (sql statement))
    [ "another version", "PRAGMA user_version = 2"
    ; "a store without a position", "DELETE FROM position"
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
  is_unavailable
    "a store in no directory"
    (Store.open_ ~path:(Filename.concat path "keeper.knowledge.db"))
;;

(* Another process may write the file for a while. The call waits as long as
   every store's writer does, five seconds, and the answer is not lost. *)
let a_locked_store_is_unavailable path =
  let store = ok (Store.open_ ~path) in
  let asked_at = position store in
  let other = Sql.db_open path in
  Fun.protect
    ~finally:(fun () -> ignore (Sql.db_close other : bool))
    (fun () ->
       Sql.Rc.check (Sql.exec other "BEGIN IMMEDIATE");
       is_unavailable "a locked store" (add_one_rule store asked_at);
       Sql.Rc.check (Sql.exec other "ROLLBACK"));
  same "once it is free" Store.Committed (ok (add_one_rule store asked_at))
;;

(* The proofs cover who receives what. This checks that the names reach them:
   the same person and the same Goal on both sides. *)
let a_turn_receives_by_name () =
  let store =
    K.commit
      ~capacity:roomy
      ~source_state:all_open
      { shown = []; rows = [ public "7:0" ]; upto = 8 }
      K.empty
      [ create Constraint "for every turn" "7:0"
      ; create Preference ~scope:(Actor "ann") "for ann" "7:0"
      ; create Decision ~binding:(Until_ends (Task "t")) "until the Task ends" "7:0"
      ; create Commitment ~binding:(Until_ends (Goal "g")) "until the Goal ends" "7:0"
      ; create Lesson "found by a search" "7:0"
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
  let case name run = Alcotest.test_case name `Quick run in
  Alcotest.run
    "keeper_knowledge_store"
    [ ( "answers"
      , [ case "answers are kept" (with_path answers_are_kept)
        ; case "the laws get the names" (with_path the_laws_get_the_names)
        ; case "items not shown still count" items_not_shown_still_count
        ; case "the file follows the laws" the_file_follows_the_laws
        ; case "an answer is kept whole" (with_path an_answer_is_kept_whole)
        ; case "an answer stays with its store" (with_path an_answer_stays_with_its_store)
        ] )
    ; ( "files"
      , [ case "an empty file becomes a store" (with_path an_empty_file_becomes_a_store)
        ; case "wrong stores are refused" wrong_stores_are_refused
        ; case "a missing directory is unavailable" (with_path a_missing_directory_is_unavailable)
        ; case "a locked store is unavailable" (with_path a_locked_store_is_unavailable)
        ] )
    ; "turn", [ case "a turn receives by name" a_turn_receives_by_name ]
    ]
;;
