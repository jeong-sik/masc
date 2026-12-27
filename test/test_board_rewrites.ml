(** A Board file is written again only to make rows leave it.

    What each operation writes at once, what waits for the next flush, and that
    a restart reads back the Board that was running, whether or not a flush came
    first. *)

open Masc

module Access = Masc_board_handlers.Board_access

let () = Mirage_crypto_rng_unix.use_default ()

let require = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Board.show_board_error error)

let open_store base_path =
  let store = Board.create_store ~base_path () in
  require (Board.initialize_store store);
  store

(** {1 What people do on the Board} *)

let post ?hearth store content =
  match
    Board.create_post store ~lookup:Recipient_lookup.none_declared ~author:"writer" ~content
      ~post_kind:Board.Human_post ?hearth ~ttl_hours:0 ()
  with
  | Ok (post : Board.post) -> Board.Post_id.to_string post.id
  | Error failure -> Alcotest.fail (Board.Post_publication_failure.to_string failure)

let edit store content post_id =
  ignore
    (require
       (Board.update_post_with_outcome store ~lookup:Recipient_lookup.none_declared ~post_id
          ~editor:"writer" ~content ()))

let answer store content post_id =
  let (comment : Board.comment) =
    require
      (Board.add_comment store ~reader:Access.Operator ~lookup:Recipient_lookup.none_declared
         ~post_id ~author:"reader" ~content ~ttl_hours:0 ())
  in
  Board.Comment_id.to_string comment.id

let vote store ~voter direction post_id =
  ignore (require (Board.vote store ~reader:Access.Operator ~voter ~post_id ~direction))

let react store target_type target_id =
  ignore
    (require
       (Board.toggle_reaction store ~reader:Access.Operator ~target_type ~target_id
          ~user_id:"reader" ~emoji:"👍"))

let expire (store : Board.store) comment_id =
  let (comment : Board.comment) = Hashtbl.find store.comments comment_id in
  Hashtbl.replace store.comments comment_id { comment with expires_at = 1.0 };
  Alcotest.(check (pair int int)) "the expired answer is removed" (0, 1)
    (Masc_board_handlers.Board_core.sweep store)

let require_durable = function
  | Board.Durable_deletion -> ()
  | Board.Deletion_decision_pending detail | Board.Deletion_persistence_pending detail ->
    Alcotest.fail detail

let delete store post_id =
  require_durable
    (require (Board.delete_post store ~authorization:Board.Operator_deletion ~post_id))

(** {1 What the files hold} *)

let all_files : Board.Rewrites.file list = [ Posts; Comments; Votes; Reactions; Sub_boards ]

let name (file : Board.Rewrites.file) =
  match file with
  | Posts -> "posts"
  | Comments -> "comments"
  | Votes -> "votes"
  | Reactions -> "reactions"
  | Sub_boards -> "sub-boards"

let path store (file : Board.Rewrites.file) =
  match file with
  | Posts -> Board.persist_path store
  | Comments -> Board.comments_path store
  | Votes -> Board.vote_log_path store
  | Reactions -> Board.reactions_path store
  | Sub_boards -> Board.sub_boards_path store

let table_size (store : Board.store) (file : Board.Rewrites.file) =
  match file with
  | Posts -> Hashtbl.length store.posts
  | Comments -> Hashtbl.length store.comments
  | Votes -> Hashtbl.length store.vote_log
  | Reactions -> Hashtbl.length store.reactions
  | Sub_boards -> Hashtbl.length store.sub_boards

let content store file = In_channel.with_open_bin (path store file) In_channel.input_all

let row_count store file =
  if not (Sys.file_exists (path store file)) then 0
  else
    String.split_on_char '\n' (content store file)
    |> List.filter (fun line -> not (String.equal line ""))
    |> List.length

(* A rewrite puts a new file in the place of the old one. An append keeps the
   file, and no write keeps its bytes too. *)
let identity store file = (Unix.stat (path store file)).Unix.st_ino, content store file

let check_identity label store file expected =
  Alcotest.(check (pair int string)) label expected (identity store file)

let check_due label (expected : Board.Rewrites.file list) (store : Board.store) =
  Alcotest.(check (list string)) label (List.map name expected)
    (List.map name (Board.Rewrites.elements store.rewrites_due))

(* The rule itself: a file with more rows than there are things in memory is
   due for a rewrite. *)
let check_files (store : Board.store) =
  List.iter
    (fun file ->
       if not (Board.Rewrites.mem file store.rewrites_due) then
         Alcotest.(check int)
           (name file ^ ": one row for each, or the file is due")
           (table_size store file) (row_count store file))
    all_files

let rows table =
  Hashtbl.fold (fun id row rows -> (id, row) :: rows) table []
  |> List.sort (fun (one, _) (other, _) -> String.compare one other)

let check_same label running restarted =
  let changed =
    List.filter (fun (id, row) -> Hashtbl.find_opt restarted id <> Some row) (rows running)
  and added = List.filter (fun (id, _) -> not (Hashtbl.mem running id)) (rows restarted) in
  Alcotest.(check (pair (list string) (list string)))
    (label ^ ": what a restart changes and adds") ([], [])
    (List.map fst changed, List.map fst added)

let votes (store : Board.store) =
  let by_name = Hashtbl.create 16 in
  Hashtbl.iter
    (fun vote cast ->
       Hashtbl.replace by_name (Masc_board_handlers.Board_vote_key.to_string vote) cast)
    store.vote_log;
  by_name

let answers_by_post (store : Board.store) =
  List.map (fun (post_id, ids) -> post_id, List.sort String.compare ids)
    (rows store.comments_by_post)

(* The counts and the activity time of a post are in this comparison: its row
   may hold older ones. *)
let check_restart base_path (running : Board.store) =
  let restarted = open_store base_path in
  check_same "posts" running.posts restarted.posts;
  check_same "comments" running.comments restarted.comments;
  check_same "votes" (votes running) (votes restarted);
  check_same "reactions" running.reactions restarted.reactions;
  check_same "sub-boards" running.sub_boards restarted.sub_boards;
  Alcotest.(check (list (pair string (list string)))) "answers of each post"
    (answers_by_post running) (answers_by_post restarted)

(** {1 Cases} *)

let test_votes_and_answers_write_their_own_row base_path =
  let store = open_store base_path in
  let post_id = post store "voted on and answered" in
  let comment_id = answer store "the first answer" post_id in
  let posts = identity store Posts in
  let comments_file, comments = identity store Comments in
  vote store ~voter:"voter" Board.Up post_id;
  ignore
    (require
       (Board.vote_comment store ~reader:Access.Operator ~voter:"voter" ~comment_id
          ~direction:Board.Up));
  ignore (answer store "the second answer" post_id : string);
  check_due "nothing has to leave a file" [] store;
  Board.flush_dirty store;
  check_identity "the posts file was not written" store Posts posts;
  let same_file, now = identity store Comments in
  Alcotest.(check int) "the comments file is the same file" comments_file same_file;
  Alcotest.(check bool) "with the second answer at its end" true
    (String.starts_with ~prefix:comments now);
  Alcotest.(check int) "and nothing else" 2 (row_count store Comments);
  let (saved : Board.post) = Hashtbl.find (open_store base_path).posts post_id in
  Alcotest.(check (pair int int)) "a restart counts the vote and both answers" (1, 2)
    (saved.votes_up, saved.reply_count);
  check_restart base_path store

let test_a_changed_vote_keeps_one_row base_path =
  let store = open_store base_path in
  let post_id = post store "voted on twice by one reader" in
  vote store ~voter:"voter" Board.Up post_id;
  check_due "a first vote replaces nothing" [] store;
  vote store ~voter:"voter" Board.Down post_id;
  Alcotest.(check int) "the change is in the ledger at once" 2 (row_count store Votes);
  check_due "the vote it replaces has to go" [ Votes ] store;
  check_restart base_path store;
  Board.flush_dirty store;
  Alcotest.(check int) "the next flush leaves one row" 1 (row_count store Votes);
  check_due "and nothing due" [] store;
  check_restart base_path store

let test_an_edit_outlives_a_process_that_never_flushed base_path =
  let store = open_store base_path in
  let post_id = post store "the old text" in
  edit store "the new text" post_id;
  Alcotest.(check int) "the edit is in the file at once" 2 (row_count store Posts);
  check_due "the text it replaces has to go" [ Posts ] store;
  (* The process ends here. *)
  let next = open_store base_path in
  check_restart base_path store;
  check_due "the next process still owes the rewrite" [ Posts ] next;
  Board.flush_dirty next;
  Alcotest.(check int) "its flush leaves one row" 1 (row_count next Posts);
  check_due "and nothing due" [] next;
  check_restart base_path next

let test_a_deletion_rewrites_only_what_held_a_row base_path =
  let store = open_store base_path in
  let kept = post store "kept with its answer, its vote and its reaction" in
  ignore (answer store "an answer" kept : string);
  vote store ~voter:"voter" Board.Up kept;
  react store Board.Reaction_post kept;
  let silent = post store "nobody answered" in
  let others : Board.Rewrites.file list = [ Comments; Votes; Reactions ] in
  let before = List.map (fun file -> file, identity store file) others in
  delete store silent;
  Alcotest.(check int) "its row left the posts file" 1 (row_count store Posts);
  List.iter
    (fun (file, before) ->
       check_identity (name file ^ ": the file was not written") store file before)
    before;
  check_due "nothing due" [] store;
  delete store kept;
  List.iter
    (fun file -> Alcotest.(check int) (name file ^ ": no row left") 0 (row_count store file))
    all_files;
  check_restart base_path store

let test_a_failed_rewrite_is_tried_again base_path =
  let store = open_store base_path in
  let post_id = post store "the old text" in
  vote store ~voter:"voter" Board.Up post_id;
  vote store ~voter:"voter" Board.Down post_id;
  edit store "the new text" post_id;
  check_due "both files are due" [ Posts; Votes ] store;
  let posts = path store Posts in
  let held = posts ^ ".held" in
  Unix.rename posts held;
  Unix.mkdir posts 0o700;
  Board.flush_dirty store;
  Unix.rmdir posts;
  Unix.rename held posts;
  Alcotest.(check int) "the votes were rewritten all the same" 1 (row_count store Votes);
  check_due "the posts file is still due" [ Posts ] store;
  Board.flush_dirty store;
  Alcotest.(check int) "the next flush rewrites it" 1 (row_count store Posts);
  check_due "and nothing is due" [] store;
  check_restart base_path store

let last_active (store : Board.store) post_id =
  let (post : Board.post) = Hashtbl.find store.posts post_id in
  post.updated_at

(* An answer can be what gave its post the activity time. Once it has expired,
   memory and its row say so until the post itself is written again. *)
let test_an_expired_answer_stays_until_its_post_says_when base_path =
  let store = open_store base_path in
  let post_id = post store "answered once" in
  let answered = answer store "the only answer" post_id in
  let active = last_active store post_id in
  expire store answered;
  check_due "both files are due" [ Posts; Comments ] store;
  ignore (post (open_store base_path) "by another process" : string);
  Board.flush_dirty store;
  check_due "the posts file had moved, so neither was written" [ Posts; Comments ] store;
  Alcotest.(check int) "the answer's row is still there" 1 (row_count store Comments);
  Alcotest.(check (float 0.)) "a restart reads the activity time from it" active
    (last_active (open_store base_path) post_id);
  require (Board.reobserve_posts store);
  Alcotest.(check (float 0.)) "reading the posts again keeps the activity time" active
    (last_active store post_id);
  Board.flush_dirty store;
  check_due "nothing is due" [] store;
  Alcotest.(check int) "the answer's row is gone" 0 (row_count store Comments);
  check_restart base_path store

(* A reader on the pool keeps its worker while it waits for persistence. The
   rewrite holds persistence, so it may not wait for a worker. *)
let test_a_rewrite_waits_for_no_pool_worker env base_path =
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let store = open_store base_path in
  expire store (answer store "the only answer" (post store "answered once"));
  let reader =
    Board.with_persist_lock store (fun () ->
      let started, start = Eio.Promise.create () in
      let reader =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Domain_pool_ref.submit_cpu_or_inline ~name:"reader" (fun () ->
            Eio.Promise.resolve start ();
            Board.with_persist_lock store ignore))
      in
      Eio.Promise.await started;
      require (Masc_board_handlers.Board_core_persist.rewrite_comments store);
      reader)
  in
  Eio.Promise.await_exn reader;
  Alcotest.(check (pair int int)) "the posts and the comments were rewritten" (1, 0)
    (row_count store Posts, row_count store Comments)

let test_a_damaged_vote_ledger_still_counts base_path =
  let store = open_store base_path in
  let post_id = post store "voted on before the ledger was damaged" in
  vote store ~voter:"voter" Board.Up post_id;
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (path store Votes)
    (fun out -> output_string out "{not a vote\n");
  let damaged = Board.create_store ~base_path () in
  (match Board.initialize_store damaged with
   | Error (Board.Io_error _) -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error)
   | Ok () -> Alcotest.fail "a damaged vote ledger was accepted");
  let (saved : Board.post) = Hashtbl.find damaged.posts post_id in
  Alcotest.(check int) "the vote that could be read counts" 1 saved.votes_up

(** {1 Any order of operations} *)

type step =
  | Create
  | Edit
  | Pin
  | Close
  | Answer
  | Vote
  | Vote_on_answer
  | React
  | Delete
  | Hearth
  | Flush

let steps =
  [| Create; Create; Create; Edit; Edit; Pin; Close; Answer; Answer; Vote; Vote; Vote_on_answer
   ; React; Delete; Hearth; Flush |]

let hearth = "lab"

let take_step (store : Board.store) random =
  (* The oldest first, so one seed picks the same ones in every run. *)
  let on_any table ~created_at act =
    let oldest_first =
      List.map (fun (id, row) -> created_at row, id) (rows table) |> List.sort compare
    in
    if oldest_first <> [] then
      act (snd (List.nth oldest_first (Random.State.int random (List.length oldest_first))))
  in
  let on_post = on_any store.posts ~created_at:(fun (post : Board.post) -> post.created_at) in
  let on_answer =
    on_any store.comments ~created_at:(fun (comment : Board.comment) -> comment.created_at)
  in
  let found post_id : Board.post = Hashtbl.find store.posts post_id in
  let text () = Printf.sprintf "text %d" (Random.State.int random 1_000) in
  let voter () = Printf.sprintf "voter-%d" (Random.State.int random 3) in
  let direction () = if Random.State.bool random then Board.Up else Board.Down in
  let cast_or_repeated = function
    | Ok (_ : int) | Error (Board.Already_voted _) -> ()
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  match steps.(Random.State.int random (Array.length steps)) with
  | Create ->
    let hearth = if Random.State.bool random then Some hearth else None in
    ignore (post ?hearth store (text ()) : string)
  | Edit -> on_post (edit store (text ()))
  | Pin ->
    on_post (fun post_id ->
      require (Board.set_pinned store ~post_id ~pinned:(not (found post_id).pinned)))
  | Close ->
    on_post (fun post_id ->
      require
        (match (found post_id).closed with
         | Some _ -> Board.reopen ~authorize:(fun _ -> Ok ()) store ~post_id
         | None ->
           Board.set_closed store ~post_id ~closed_by:"writer" ~successor:Board.No_successor
             ~summary:"done" ()))
  | Answer ->
    on_post (fun post_id ->
      if Option.is_none (found post_id).closed then
        ignore (answer store (text ()) post_id : string))
  | Vote ->
    on_post (fun post_id ->
      cast_or_repeated
        (Board.vote store ~reader:Access.Operator ~voter:(voter ()) ~post_id
           ~direction:(direction ())))
  | Vote_on_answer ->
    on_answer (fun comment_id ->
      cast_or_repeated
        (Board.vote_comment store ~reader:Access.Operator ~voter:(voter ()) ~comment_id
           ~direction:(direction ())))
  | React ->
    if Random.State.bool random then on_post (react store Board.Reaction_post)
    else on_answer (react store Board.Reaction_comment)
  | Delete -> on_post (delete store)
  | Hearth ->
    (match rows store.sub_boards with
     | [] ->
       ignore
         (require
            (Board.create_sub_board store ~slug:hearth ~name:"Lab" ~description:"trials"
               ~owner:"writer" ()))
     | (sub_board_id, _) :: _ ->
       require_durable
         (require
            (Board.delete_sub_board store ~authorization:Board.Operator_sub_board_deletion
               ~sub_board_id)))
  | Flush -> Board.flush_dirty store

let steps_in_a_run = 80
let steps_between_restarts = 10

let test_a_restart_reads_back_the_running_board seed base_path =
  let store = open_store base_path in
  let random = Random.State.make [| seed |] in
  for step = 1 to steps_in_a_run do
    take_step store random;
    check_files store;
    if step mod steps_between_restarts = 0 then check_restart base_path store
  done;
  Board.flush_dirty store;
  check_due "the last flush leaves nothing due" [] store;
  check_files store;
  check_restart base_path store

let in_workspace_with_env test () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "masc-board-rewrites-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.clear_fs (); Fs_compat.remove_tree base_path)
    (fun () -> Masc_test_deps.with_workspace base_path (fun () -> test env base_path))

let () =
  let case_with_env title test = Alcotest.test_case title `Quick (in_workspace_with_env test) in
  let case title test = case_with_env title (fun _env -> test) in
  Alcotest.run "Board rewrites"
    [ "what an operation writes",
      [ case "votes and answers write only their own row" test_votes_and_answers_write_their_own_row
      ; case "a changed vote keeps one row" test_a_changed_vote_keeps_one_row
      ; case "an edit outlives a process that never flushed"
          test_an_edit_outlives_a_process_that_never_flushed
      ; case "a deletion rewrites only the files that held a row"
          test_a_deletion_rewrites_only_what_held_a_row
      ; case "a failed rewrite is tried again" test_a_failed_rewrite_is_tried_again
      ; case "an expired answer stays until its post says when it was active"
          test_an_expired_answer_stays_until_its_post_says_when
      ; case_with_env "a rewrite waits for no pool worker" test_a_rewrite_waits_for_no_pool_worker
      ; case "a damaged vote ledger still counts" test_a_damaged_vote_ledger_still_counts ]
    ; "any order of operations",
      List.map
        (fun seed ->
           case (Printf.sprintf "a restart reads back the running Board (seed %d)" seed)
             (test_a_restart_reads_back_the_running_board seed))
        [ 1; 2; 3; 4 ] ]
