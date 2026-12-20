(** Test Board_dispatch - routing and JSONL backend integration *)

open Masc

(* These tests pin how the Board routes a text, not who is declared: every name
   with the shape of a Board identity stands for itself.  Which names are
   declared, and what the author is told about the others, is pinned in
   test_board_recipient_resolution. *)
let get_created = function
  | Ok value -> value
  | Error failure ->
    Alcotest.fail (Masc.Board.Post_publication_failure.to_string failure)

let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

(** A temp directory name for one workspace; nothing is created. *)
let fresh_test_dir () =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc-test-board-dispatch-%06x" (Random.bits ()))

(** Temp directory for test isolation — set before any Board.global call *)
let fresh_test_base_path () =
  let dir = fresh_test_dir () in
  Masc_test_deps.adopt_workspace dir;
  dir

(** Wrap test body in Eio runtime with isolated JSONL backend *)
let with_eio f () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = fresh_test_base_path () in
  Fs_compat.mkdir_p base_path;
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  f ()

(* Deny board writes through permissions instead of breaking the workspace
   boundary: the store files lose their write bits (append fails) and the
   workspace directory loses create/rename rights (the rewrite stage fails),
   while reads and workspace observation keep working. The earlier fixture
   replaced .masc with a regular file, which made the posts source re-observe
   a refused workspace and latch Posts_refused — every write then stayed
   refused even after the fixture restored the directory (#47727). *)
let with_blocked_board_masc_dir f =
  (* Root ignores file permission bits, so a permission-denied fixture would
     silently stop denying writes and the blocked-phase assertions would
     fail for the opposite reason. The previous regular-file fixture stayed
     effective under root; this one skips instead of lying. *)
  if Unix.geteuid () = 0 then Alcotest.skip ();
  let store = Board.global () in
  let masc_dir = (Board.workspace_masc_dir store) in
  let paths =
    [ Board.persist_path store; Board.comments_path store; Board.vote_log_path store
    ; Board.reactions_path store; Board.sub_boards_path store ]
  in
  List.iter Fs_compat.invalidate_cached_writer paths;
  let file_modes =
    List.filter_map
      (fun path ->
         if Sys.file_exists path then Some (path, (Unix.stat path).Unix.st_perm) else None)
      paths
  in
  let dir_mode = (Unix.stat masc_dir).Unix.st_perm in
  List.iter (fun (path, _) -> Unix.chmod path 0o444) file_modes;
  Unix.chmod masc_dir 0o555;
  Fun.protect
    ~finally:(fun () ->
      Unix.chmod masc_dir dir_mode;
      List.iter (fun (path, mode) -> Unix.chmod path mode) file_modes;
      List.iter Fs_compat.invalidate_cached_writer paths)
    f

let seed_post_without_kind () =
  let now = Time_compat.now () in
  let post_id = Printf.sprintf "missing-kind-%06x" (Random.bits ()) in
  let path = Board.persist_path (Board.global ()) in
  let dir = Filename.dirname path in
  Fs_compat.mkdir_p dir;
  let json =
    `Assoc
      [
        ("id", `String post_id);
        ("author", `String "dm-keeper");
        ("title", `String "Missing kind");
        ("body", `String "keeper");
        ("content", `String "keeper");
        ("visibility", `String "internal");
        ("created_at", `Float now);
        ("updated_at", `Float now);
        ("expires_at", `Float 0.0);
        ("votes_up", `Int 0);
        ("votes_down", `Int 0);
        ("score", `Int 0);
        ("reply_count", `Int 0);
        ("pinned", `Bool false);
        ("meta", `Assoc [ ("source", `String "masc_board_post") ]);
      ]
  in
  Fs_compat.append_lines path (Yojson.Safe.to_string json ^ "\n");
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  post_id

(** {1 Backend Selection} *)

let test_default_backend () =
  Alcotest.(check string) "default is jsonl"
    "jsonl" (Board_dispatch.backend_name ())

let test_backend_returns_jsonl () =
  let (_ : Board.store) = Board_dispatch.backend () in
  ()

(** {1 Post CRUD via Dispatch} *)

let test_create_and_get_post () =
  match
    Board_dispatch.create_post ~author:"test-agent" ~content:"dispatch test post"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      Alcotest.(check string) "author" "test-agent" (Board.Agent_id.to_string post.author);
      match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok fetched ->
          Alcotest.(check string) "content matches"
            "dispatch test post" fetched.body

let test_acknowledged_foreign_targets () =
  let require = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Board.show_board_error error) in
  let open_store () =
    let store = Board.create_store ~base_path:(Env_config_core.base_path ()) () in
    require (Board.initialize_store store);
    store in
  let publish ?visibility text =
    get_created (Board.create_post (open_store ()) ~lookup:every_name_declared
      ~author:"publisher" ~content:text ~post_kind:Board.Human_post ?visibility ()) in
  let reader = Masc_board_handlers.Board_access.named "participant" in
  let post = publish "a post acknowledged by another store" in
  let post_id = Board.Post_id.to_string post.id in
  Alcotest.(check int) "vote on a previously unseen post" 1
    (require (Board_dispatch.vote ~reader ~post_id ~voter:"participant" ~direction:Board.Up));
  let publish_comment content =
    require (Board.add_comment (open_store ()) ~reader ~lookup:every_name_declared
      ~author:"publisher" ~post_id ~content ()) in
  let first = publish_comment "a comment acknowledged by another store" in
  let first_id = Board.Comment_id.to_string first.id in
  Alcotest.(check int) "vote on a previously unseen comment" 1
    (require (Board_dispatch.vote_comment ~reader ~comment_id:first_id
      ~voter:"participant" ~direction:Board.Up));
  let second = publish_comment "the parent of a nested reply" in
  let nested = require (Board_dispatch.add_comment ~reader ~post_id
      ~parent_id:(Board.Comment_id.to_string second.id) ~author:"participant"
      ~content:"a nested reply" ()) in
  let fresh = open_store () in
  let durable_post = require (Board.read_post fresh ~post_id |> Result.map_error Board.board_error_of_read_error) in
  Alcotest.(check int) "all acknowledged replies survived" 3 durable_post.reply_count;
  Alcotest.(check int) "post vote survived" 1 durable_post.votes_up;
  Alcotest.(check int) "comment vote survived" 1
    (require (Board.get_comment fresh ~comment_id:first_id)).votes_up;
  let durable_reply = require (Board.get_comment fresh ~comment_id:(Board.Comment_id.to_string nested.id)) in
  Alcotest.(check bool) "durable parent is the acknowledged comment" true
    (durable_reply.parent_id = Some second.id);
  let hidden = publish ~visibility:Board.Direct "private @recipient" in
  let private_id = Board.Post_id.to_string hidden.id in
  match Board_dispatch.vote ~reader ~post_id:private_id ~voter:"participant" ~direction:Board.Up with
  | Error (Board.Post_not_found _) -> ()
  | Error error -> Alcotest.fail (Board.show_board_error error)
  | Ok _ -> Alcotest.fail "refresh must preserve direct readership"

let test_rejected_reply_keeps_ephemeral_attachment () =
  let require = function Ok value -> value | Error error -> Alcotest.fail (Board.show_board_error error) in
  let base_path = Env_config_core.base_path () in
  let reader = Masc_board_handlers.Board_access.named "participant" in
  let publish text = get_created (Board_dispatch.create_post ~author:"publisher" ~content:text
      ~post_kind:Board.Human_post ()) |> fun post -> Board.Post_id.to_string post.id in
  let thread = publish "a thread with an existing reply" in
  let other = publish "another thread" in
  let first = require (Board_dispatch.add_comment ~reader ~post_id:thread ~author:"participant"
      ~content:"the only reply" ()) in
  let parent = Board.Comment_id.to_string first.id in
  let attachments = Attachment_store.create ~base_path in
  let retention = Attachment_store.Ephemeral { keeper = "participant" } in
  let id = match Attachment_store.put ~origin:Attachment_store.User_upload
      ~created_by:"participant" ~retention attachments ~bytes:"GIF89a\001\000\001\000\000\000\000;" with
    | Ok metadata -> metadata.id
    | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error) in
  let submit post_id parent_id =
    let args = `Assoc ["post_id", `String post_id; "parent_id", `String parent_id;
      "author", `String "participant"; "content", `String "reply with an attachment";
      "attachment_ids", `List [`String id]] in
    Board_tool_dispatch.handle_tool ~reader ~result_boundary:Tool_output.Sent_to_client
      "masc_board_comment" args in
  let refused post_id parent_id =
    let result = submit post_id parent_id in
    Alcotest.(check bool) "invalid reply refused before attachment promotion" true
      (Option.is_some (Tool_result.failure_class result));
    match Attachment_store.get_meta attachments ~id with
    | Ok (Some metadata) -> Alcotest.(check bool) "attachment still ephemeral" true (metadata.retention = retention)
    | Ok None -> Alcotest.fail "ephemeral attachment disappeared"
    | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error) in
  let typo = "post.with.dot" in
  Alcotest.(check bool) "the post id parser rejects the typo" true
    (Result.is_error (Board.Post_id.of_string typo));
  refused typo parent;
  refused other parent;
  refused other (Board.Comment_id.to_string (Board.Comment_id.generate ()));
  let foreign = Board.create_store ~base_path () in
  require (Board.initialize_store foreign);
  ignore (require (Board.delete_post foreign ~authorization:Board.Operator_deletion ~post_id:thread));
  refused thread parent;
  let fresh = Board.create_store ~base_path () in
  require (Board.initialize_store fresh);
  let survivor = require (Board.read_post fresh ~post_id:other |> Result.map_error Board.board_error_of_read_error) in
  Alcotest.(check int) "no attempted reply was appended" 0 survivor.reply_count;
  let valid = require (Board_dispatch.add_comment ~reader ~post_id:other ~author:"participant"
      ~content:"the parent of an accepted attachment" ()) in
  let accepted = submit other (Board.Comment_id.to_string valid.id) in
  Alcotest.(check bool) "valid attached reply accepted" true
    (Option.is_none (Tool_result.failure_class accepted));
  match Attachment_store.get_meta attachments ~id with
  | Ok (Some metadata) -> Alcotest.(check bool) "accepted attachment is durable" true
      (metadata.retention = Attachment_store.Durable)
  | Ok None -> Alcotest.fail "accepted attachment disappeared"
  | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error)

let test_content_update_time_survives_activity_and_reload () =
  let get = function Ok value -> value | Error error -> Alcotest.fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"content-owner"
      ~title:"original title" ~body:"original body" ~content:"original body"
      ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let read () = get (Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id) in
  let same expected = Alcotest.(check (float 0.0)) "content clock preserved"
      expected (read ()).content_updated_at in
  Alcotest.(check (float 0.0)) "content starts at creation"
    post.created_at post.content_updated_at;
  Unix.sleepf 0.01;
  ignore (get (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"peer" ~content:"reply" ()));
  ignore (get (Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~voter:"peer" ~direction:Board.Up));
  ignore (get (Board_dispatch.set_pinned ~post_id ~pinned:true));
  same post.content_updated_at;
  let edit ?new_author ~editor ~title ~body () =
    Unix.sleepf 0.01;
    get (Board_dispatch.update_post ~post_id ~editor ~title ~body ~content:body ?new_author ())
  in
  let unchanged = edit ~editor:"content-owner" ~title:post.title ~body:post.body () in
  same post.content_updated_at;
  let body_edit = edit ~editor:"content-owner" ~title:post.title ~body:"edited body" () in
  Alcotest.(check bool) "body edit advances content clock" true
    (body_edit.content_updated_at > unchanged.content_updated_at);
  let title_edit = edit ~editor:"content-owner" ~title:"edited title" ~body:body_edit.body () in
  Alcotest.(check bool) "title edit advances content clock" true
    (title_edit.content_updated_at > body_edit.content_updated_at);
  let transferred = edit ~editor:"content-owner" ~new_author:"new-content-owner"
      ~title:title_edit.title ~body:title_edit.body () in
  Alcotest.(check bool) "author edit advances content clock" true
    (transferred.content_updated_at > title_edit.content_updated_at);
  Board_dispatch.flush ();
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  same transferred.content_updated_at;
  let fields = match Board.post_to_yojson (read ()) with
    | `Assoc fields -> fields | _ -> Alcotest.fail "post encoder did not emit an object" in
  Alcotest.(check bool) "missing content clock is rejected" true
    (Option.is_none (Board.post_of_yojson (`Assoc (List.remove_assoc "content_updated_at" fields))));
  Alcotest.(check bool) "nonfinite content clock is rejected" true
    (Option.is_none (Board.post_of_yojson (`Assoc
      (("content_updated_at", `Float nan) :: List.remove_assoc "content_updated_at" fields))))

let test_edit_emits_exact_signal_only_for_changed_content () =
  let get = function Ok value -> value | Error error -> Alcotest.fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"initial body"
      ~title:"thread" ~body:"initial body" ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let signals = ref [] in
  Board_dispatch.set_board_signal_hook (fun signal -> signals := signal :: !signals);
  let edit body = get (Board_dispatch.update_post ~post_id ~editor:"editor"
      ~content:body ~title:"thread" ~body ()) in
  ignore (edit "initial body");
  Alcotest.(check int) "no-op emits no event" 0 (List.length !signals);
  let updated = edit "@reader inspect this edit" in
  (match !signals with
   | [{ Board_dispatch.signal; audience = Board.Targets [target] }] ->
     Alcotest.(check string) "edited mention is the recipient" "reader" (Board.Agent_id.to_string target);
     Alcotest.(check string) "signal carries edited body" updated.body signal.content;
     (match signal.kind with
      | Board_dispatch.Board_post_updated { content_updated_at } ->
        Alcotest.(check (float 0.)) "signal uses persisted content clock" updated.content_updated_at content_updated_at
      | _ -> Alcotest.fail "edit must not masquerade as post creation")
   | _ -> Alcotest.fail "expected one addressed edit event");
  ignore (edit "@reader inspect this edit");
  Alcotest.(check int) "repeated normalized content emits no new event" 1 (List.length !signals);
  let fetched = get (Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id) in
  Alcotest.(check string) "published edit is readable" updated.body fetched.body

let test_edit_rejects_invalid_audience_before_mutation () =
  let get = function Ok value -> value | Error error -> Alcotest.fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"@reader private"
      ~title:"private" ~body:"@reader private" ~visibility:Board.Direct ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let signals = ref 0 in
  Board_dispatch.set_board_signal_hook (fun _ -> incr signals);
  (match Board_dispatch.update_post ~post_id ~editor:"editor" ~content:"unaddressed"
      ~title:"private" ~body:"unaddressed" () with
   | Error (Board.Validation_error _) -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error)
   | Ok _ -> Alcotest.fail "invalid direct audience must reject edit");
  Alcotest.(check int) "invalid edit emits nothing" 0 !signals;
  Alcotest.(check string) "invalid edit preserves body" post.body (get (Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id)).body

let test_edit_persistence_failure_emits_no_signal () =
  let post = match Board_dispatch.create_post ~author:"editor" ~content:"original"
      ~post_kind:Board.Human_post () with
    | Ok post -> post | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error) in
  let signals = ref 0 in
  Board_dispatch.set_board_signal_hook (fun _ -> incr signals);
  with_blocked_board_masc_dir (fun () ->
  (match Board_dispatch.update_post ~post_id:(Board.Post_id.to_string post.id)
      ~editor:"editor" ~content:"@reader failed persistence" () with
   | Error (Board.Io_error _) -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error)
   | Ok _ -> Alcotest.fail "blocked persistence must fail");
  Alcotest.(check int) "unpersisted edit emits nothing" 0 !signals;
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:(Board.Post_id.to_string post.id) with
   | Ok unchanged ->
     Alcotest.(check string) "failed edit preserves in-memory body" post.body unchanged.body;
     Alcotest.(check (float 0.)) "failed edit preserves content clock" post.content_updated_at unchanged.content_updated_at
   | Error error -> Alcotest.fail (Board.show_board_error error))
  );
  (match Board_dispatch.update_post ~post_id:(Board.Post_id.to_string post.id)
      ~editor:"editor" ~content:"@reader failed persistence" () with
   | Ok _ -> () | Error error -> Alcotest.fail (Board.show_board_error error));
  Alcotest.(check int) "same-content retry emits exactly one edit" 1 !signals

let test_update_post_by_owner () =
  match
    Board_dispatch.create_post ~author:"editor-agent"
      ~content:"original body before edit" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"editor-agent"
          ~content:"edited body after change" ()
      with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok updated -> (
          Alcotest.(check string) "body updated" "edited body after change"
            updated.body;
          Alcotest.(check bool) "updated_at not regressed" true
            (updated.updated_at >= post.updated_at);
          (* edit persists: a fresh get returns the edited content *)
          match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
          | Error e -> Alcotest.fail (Board.show_board_error e)
          | Ok fetched ->
              Alcotest.(check string) "edit persisted via get"
                "edited body after change" fetched.body))

let test_update_post_rejects_non_owner () =
  match
    Board_dispatch.create_post ~author:"owner-agent"
      ~content:"body owned by owner-agent" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"intruder-agent"
          ~content:"hijacked content" ()
      with
      | Ok _ -> Alcotest.fail "non-owner edit must be rejected"
      | Error (Board.Unauthorized _) -> (
          (* the original content must survive a rejected edit *)
          match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
          | Error e -> Alcotest.fail (Board.show_board_error e)
          | Ok fetched ->
              Alcotest.(check string) "original preserved on rejected edit"
                "body owned by owner-agent" fetched.body)
      | Error e ->
          Alcotest.fail ("expected Unauthorized, got " ^ Board.show_board_error e))

let test_update_post_transfers_author_by_owner () =
  match
    Board_dispatch.create_post ~author:"transfer-owner"
      ~content:"transfer original body" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"transfer-owner"
          ~content:"transfer updated body" ~new_author:"transfer-next" ()
      with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok updated -> (
          Alcotest.(check string) "author transferred" "transfer-next"
            (Board.Agent_id.to_string updated.author);
          Alcotest.(check string) "content updated during transfer"
            "transfer updated body" updated.body;
          match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
          | Error e -> Alcotest.fail (Board.show_board_error e)
          | Ok fetched ->
              Alcotest.(check string) "transferred author persisted"
                "transfer-next"
                (Board.Agent_id.to_string fetched.author)))

let test_update_post_rejects_non_owner_transfer () =
  match
    Board_dispatch.create_post ~author:"transfer-owner"
      ~content:"non-owner transfer original" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"transfer-intruder"
          ~content:"hijacked transfer body" ~new_author:"transfer-intruder" ()
      with
      | Ok _ -> Alcotest.fail "non-owner transfer must be rejected"
      | Error (Board.Unauthorized _) -> (
          match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
          | Error e -> Alcotest.fail (Board.show_board_error e)
          | Ok fetched ->
              Alcotest.(check string) "original author preserved"
                "transfer-owner"
                (Board.Agent_id.to_string fetched.author);
              Alcotest.(check string) "original content preserved"
                "non-owner transfer original" fetched.body)
      | Error e ->
          Alcotest.fail ("expected Unauthorized, got " ^ Board.show_board_error e))

let test_update_post_rejects_invalid_new_author () =
  match
    Board_dispatch.create_post ~author:"transfer-owner"
      ~content:"invalid transfer original" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"transfer-owner"
          ~content:"invalid transfer body" ~new_author:"not a valid author" ()
      with
      | Ok _ -> Alcotest.fail "invalid new_author must be rejected"
      | Error (Board.Validation_error _) -> (
          match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
          | Error e -> Alcotest.fail (Board.show_board_error e)
          | Ok fetched ->
              Alcotest.(check string) "author preserved after invalid transfer"
                "transfer-owner"
                (Board.Agent_id.to_string fetched.author);
              Alcotest.(check string) "content preserved after invalid transfer"
                "invalid transfer original" fetched.body)
      | Error e ->
          Alcotest.fail
            ("expected Validation_error, got " ^ Board.show_board_error e))

let test_update_post_missing_id () =
  match
    Board_dispatch.update_post ~post_id:"missing-post-id-zzz" ~editor:"any-agent"
      ~content:"replacement" ()
  with
  | Ok _ -> Alcotest.fail "edit of missing post must fail"
  | Error (Board.Post_not_found _) -> ()
  | Error e ->
      Alcotest.fail ("expected Post_not_found, got " ^ Board.show_board_error e)

let test_update_post_rejects_empty_content () =
  match
    Board_dispatch.create_post ~author:"empty-edit-agent"
      ~content:"non-empty original" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"empty-edit-agent"
          ~content:"   " ()
      with
      | Ok _ -> Alcotest.fail "empty content edit must fail"
      | Error (Board.Validation_error _) -> ()
      | Error e ->
          Alcotest.fail
            ("expected Validation_error, got " ^ Board.show_board_error e))

(* Exercises the explicit [?title]/[?body] params (the default-only path is
   covered by [test_update_post_by_owner]) and asserts the fields documented as
   immutable on edit — [post_kind] and [visibility] — are preserved. *)
let test_update_post_with_explicit_title_and_body () =
  match
    Board_dispatch.create_post ~author:"titler-agent"
      ~content:"original" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"titler-agent"
          ~content:"content fallback" ~title:"Explicit Title"
          ~body:"Explicit body text" ()
      with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok updated ->
          Alcotest.(check string) "title from ?title" "Explicit Title"
            updated.title;
          Alcotest.(check string) "body from ?body" "Explicit body text"
            updated.body;
          Alcotest.(check bool) "post_kind preserved" true
            (updated.post_kind = post.post_kind);
          Alcotest.(check bool) "visibility preserved" true
            (updated.visibility = post.visibility))

let meta_has_source (meta : Yojson.Safe.t option) : bool =
  match meta with
  | Some (`Assoc fields) -> List.mem_assoc "source" fields
  | _ -> false

(* stdlib-only substring containment; avoids a [re] dep for this test exe. *)
let check_source_io_error = function
  | Error (Board.Io_error _) -> ()
  | Error error -> Alcotest.fail ("expected Io_error, got " ^ Board.show_board_error error)
  | Ok _ -> Alcotest.fail "expected source persistence Io_error"

(* The bytes a snapshot holds, copied out for comparison with the file. *)
let content_string content =
  let length = Fs_compat.Private_jsonl_content.length content in
  let bytes = Bytes.create length in
  Fs_compat.Private_jsonl_content.blit content ~src_offset:0 bytes ~dst_offset:0 ~len:length;
  Bytes.unsafe_to_string bytes

let posts_observation store =
  match store.Board.posts_source with
  | Board.Posts_readable { observation; _ } ->
    observation.source_path, content_string observation.snapshot.content, observation.snapshot.cursor
  | Board.Posts_unobserved | Board.Posts_refused _ | Board.Posts_unsettled _ ->
    Alcotest.fail "fixture must retain a readable posts source"

let check_retained_posts_source (path, bytes, cursor) store =
  let retained_path, retained_bytes, retained_cursor = posts_observation store in
  Alcotest.(check string) "retained posts path" path retained_path;
  Alcotest.(check string) "retained exact posts bytes" bytes retained_bytes;
  Alcotest.(check bool) "retained posts cursor" true
    (Fs_compat.Private_jsonl_cursor.equal cursor retained_cursor)

let check_publication_io_error = function
  | Error failure ->
    Alcotest.(check bool) "blocked path is proven before publication" true
      (Board.Post_publication_failure.effect_disposition failure = Failure_effect.Proven_pre_effect);
    Alcotest.(check bool) "refused append has no committed receipt" true
      (Option.is_none (Board.Post_publication_failure.committed failure));
    (match Board.Post_publication_failure.cause failure with
     | Board.Post_publication_failure.Board_error error ->
       check_source_io_error (Error error)
     | Board.Post_publication_failure.Raised _ ->
       Alcotest.fail ("expected Io_error, got " ^
         Board.Post_publication_failure.to_string failure))
  | Ok _ -> Alcotest.fail "expected publication Io_error"

let test_update_post_preserves_meta_and_body () =
  match
    Board_dispatch.create_post ~author:"stateful-agent"
      ~content:"plain original body" ~post_kind:Board.Human_post
      ~meta_json:(`Assoc [ "source", `String "operator" ]) ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> (
      Alcotest.(check bool) "original metadata present" true
        (meta_has_source post.meta_json);
      let pid = Board.Post_id.to_string post.id in
      match
        Board_dispatch.update_post ~post_id:pid ~editor:"stateful-agent"
          ~content:"visible text with ordinary brackets [progress: halfway]" ()
      with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok updated ->
          Alcotest.(check bool) "metadata preserved" true
            (meta_has_source updated.meta_json);
          Alcotest.(check string) "body preserved verbatim"
            "visible text with ordinary brackets [progress: halfway]"
            updated.body)

let test_keeper_signal_hook_failure_does_not_abort_create_post () =
  Board_dispatch.set_board_signal_hook (fun _ ->
      failwith "keeper signal hook failed");
  match
    Board_dispatch.create_post ~author:"test-agent"
      ~content:"post must survive keeper wake failure"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      Alcotest.(check string) "content persisted despite hook failure"
        "post must survive keeper wake failure" post.body

let test_keeper_signal_hook_cancellation_propagates () =
  Board_dispatch.set_board_signal_hook (fun _ ->
      raise (Eio.Cancel.Cancelled (Failure "synthetic-cancel")));
  let raised = ref false in
  (try
     ignore
       (Board_dispatch.create_post ~author:"test-agent"
          ~content:"cancel should propagate through keeper wake hook"
          ~post_kind:Board.Human_post ());
   with Eio.Cancel.Cancelled _ -> raised := true);
  Alcotest.(check bool) "cancellation propagated" true !raised

(* [create_post] has no content dedup: identical bodies from one keeper turn
   become two posts and fan out twice. The idempotent entry point is
   [create_post_once_by_fusion_run_id], which keys on a run id rather than on
   content.

   Pinned rather than left unasserted because the read side has no defence: a
   keeper that posts the same body twice reaches every subscriber twice. If
   dedup returns, this fails and the author has to say so. *)
let test_identical_content_creates_two_posts () =
  let keeper_signals = ref 0 in
  let sse_post_created = ref 0 in
  Board_dispatch.set_board_signal_hook (fun _ -> incr keeper_signals);
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Post_created _ -> incr sse_post_created
    | _ -> ());
  let create () =
    Board_dispatch.create_post ~author:"dedup-agent"
      ~content:"same post body from one keeper turn"
      ~visibility:Board.Public ~post_kind:Board.Automation_post ~hearth:"keepers" ~thread_id:"turn-15650" ()
  in
  let first =
    match create () with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let second =
    match create () with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  Alcotest.(check bool)
    "identical content yields a distinct post"
    false
    (String.equal
       (Board.Post_id.to_string first.id)
       (Board.Post_id.to_string second.id));
  Alcotest.(check int) "keeper signal emitted per post" 2 !keeper_signals;
  Alcotest.(check int) "SSE post_created emitted per post" 2 !sse_post_created

let test_create_post_persistence_failure_returns_error_without_fanout () =
  let active = Board.global () in
  let observed_source = posts_observation active in
  let keeper_signals = ref 0 in
  let sse_post_created = ref 0 in
  Board_dispatch.set_board_signal_hook (fun _ -> incr keeper_signals);
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Post_created _ -> incr sse_post_created
    | _ -> ());
  with_blocked_board_masc_dir (fun () ->
  let before_errors = Board.persist_error_count () in
  check_publication_io_error
    (Board_dispatch.create_post
       ~author:"persist-fail-agent"
       ~content:"this post must not survive a failed append"
       ~post_kind:Board.Human_post
       ());
  Alcotest.(check bool)
    "persist error counter incremented"
    true
    (Board.persist_error_count () > before_errors);
  check_retained_posts_source observed_source active;
  Alcotest.(check int) "keeper signal not emitted" 0 !keeper_signals;
  Alcotest.(check int) "SSE post_created not emitted" 0 !sse_post_created;
  Alcotest.(check int)
    "failed create rolled back in-memory post"
    0
    (List.length (Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~limit:10 ()))
  )

let test_structured_post_roundtrip () =
  let meta = `Assoc [("source", `String "keeper_autonomy")] in
  match Board_dispatch.create_post ~author:"alpha"
          ~title:"Explicit title"
          ~content:"Visible line\n\nSupporting detail"
          ~post_kind:Board.Automation_post
          ~meta_json:meta
          () with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      Alcotest.(check string) "title stored" "Explicit title" post.title;
      Alcotest.(check string) "body stored" "Visible line\n\nSupporting detail" post.body;
      Alcotest.(check bool) "metadata stored" true (meta_has_source post.meta_json);
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      Result.get_ok (Board_dispatch.init_jsonl
        ~base_path:(Env_config_core.base_path ())
        ~recipient_lookup:every_name_declared ());
      match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok fetched ->
          Alcotest.(check string) "roundtrip title" "Explicit title" fetched.title;
          Alcotest.(check string) "roundtrip body"
            "Visible line\n\nSupporting detail" fetched.body;
          Alcotest.(check bool) "roundtrip metadata" true
            (Option.equal Yojson.Safe.equal (Some meta) fetched.meta_json);
          Alcotest.(check string) "roundtrip kind" "automation"
            (Board.post_kind_to_string fetched.post_kind)

let test_board_sse_post_created_includes_post_kind () =
  let seen = ref None in
  Board_dispatch.set_board_sse_hook (fun event -> seen := Some event);
  (match
     Board_dispatch.create_post ~author:"sse-agent"
       ~content:"sse post kind payload"
       ~visibility:Board.Public ~post_kind:Board.Automation_post ()
   with
   | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
   | Ok _ -> ());
  match !seen with
  | Some (Board_dispatch.Post_created { post_kind; _ }) ->
      Alcotest.(check string) "sse post_kind" "automation"
        (Board.post_kind_to_string post_kind)
  | Some _ -> Alcotest.fail "expected post_created SSE event"
  | None -> Alcotest.fail "expected board SSE event"

exception Board_sse_hook_bug

(* The SSE hook runs after the store took the edit, before the Keeper signal.
   A hook that raises must leave the edit's result and its signal as they are. *)
let test_board_sse_hook_failure_keeps_the_edit_and_its_signal () =
  let post = get_created (Board_dispatch.create_post ~author:"sse-hook-editor"
      ~content:"before the hook fails" ~title:"hook" ~body:"before the hook fails"
      ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let signals = ref [] in
  Board_dispatch.set_board_signal_hook (fun signal -> signals := signal :: !signals);
  Board_dispatch.set_board_sse_hook (fun _ -> raise Board_sse_hook_bug);
  let edited = "@reader edited while the hook fails" in
  (match Board_dispatch.update_post ~post_id ~editor:"sse-hook-editor"
      ~content:edited ~title:"hook" ~body:edited () with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error)
   | exception Board_sse_hook_bug ->
     Alcotest.fail "the SSE hook exception must not replace the stored edit");
  (match !signals with
   | [ { Board_dispatch.signal = { kind = Board_dispatch.Board_post_updated _; _ }; _ } ] -> ()
   | _ -> Alcotest.fail "expected the edit's Keeper signal");
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok fetched ->
    Alcotest.(check string) "the edit is stored" edited fetched.body
  | Error e -> Alcotest.fail (Board.show_board_error e)

let test_list_posts () =
  ignore (Board_dispatch.create_post ~author:"lister" ~content:"list test 1"
            ~post_kind:Board.Human_post ());
  ignore (Board_dispatch.create_post ~author:"lister" ~content:"list test 2"
            ~post_kind:Board.Human_post ());
  let posts = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~limit:10 () in
  Alcotest.(check bool) "at least 2 posts" true (List.length posts >= 2)

let test_list_posts_negative_limit_returns_empty () =
  ignore (Board_dispatch.create_post ~author:"negative-limit"
            ~content:"negative limit probe" ~post_kind:Board.Human_post ());
  let posts = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~limit:(-1) () in
  Alcotest.(check int) "negative limit closes to empty" 0 (List.length posts)

let test_list_posts_with_sort () =
  let posts_hot = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Hot ~limit:5 () in
  let posts_recent = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent ~limit:5 () in
  let posts_trending = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Trending ~limit:5 () in
  let posts_updated = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Updated ~limit:5 () in
  let posts_discussed = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Discussed ~limit:5 () in
  let counts = List.map List.length [posts_hot; posts_recent; posts_trending; posts_updated; posts_discussed] in
  let all_same = List.for_all (fun c -> c = List.hd counts) counts in
  Alcotest.(check bool) "all sort orders return same count" true all_same

(* A hand-written meta object cannot stay valid: the current schema requires
   some fifty fields and rejects anything outside itself, so every field the
   schema gains or moves breaks this fixture. [meta_of_json_fixture] fills the
   rest from the canonical defaults, which is also how
   [test_keeper_waiting_inventory] recovered from the same two drifts —
   [agent_name] spelled by hand, and [sandbox_profile] / [network_mode], which
   are keeper TOML fields rather than meta JSON fields. *)
let board_observation_meta name =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
  | Ok meta -> meta
  | Error message -> Alcotest.failf "board observation meta failed: %s" message

let test_first_board_observation_starts_at_current_head () =
  let base_path = Env_config_core.base_path () in
  let keeper_name = "cursor-bootstrap" in
  let meta = board_observation_meta keeper_name in
  ignore (Keeper_registry.For_testing.register ~base_path keeper_name meta);
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
       let old_post =
         match
           Board_dispatch.create_post
             ~author:"external-author"
             ~content:("@" ^ keeper_name ^ " historical post must not replay")
             ~post_kind:Board.Human_post
             ()
         with
         | Ok post -> post
         | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
       in
       let events, new_count, mention_count =
         Keeper_world_observation.collect_board_events ~base_path ~meta
       in
       Alcotest.(check int)
         "historical events are not replayed"
         0
         (List.length events);
       Alcotest.(check int) "historical post is not counted as new" 0 new_count;
       Alcotest.(check int) "historical mention is not counted" 0 mention_count;
       let cursor_ts, cursor_post_id =
         Keeper_registry.get_board_cursor ~base_path keeper_name
       in
       Alcotest.(check (float 0.0))
         "cursor starts at exact current Board head"
         old_post.updated_at
         cursor_ts;
       Alcotest.(check (option string))
         "cursor records current head post id"
         (Some (Board.Post_id.to_string old_post.id))
         cursor_post_id;
       Unix.sleepf 0.01;
       let new_post =
         match
           Board_dispatch.create_post
             ~author:"external-author"
             ~content:("@" ^ keeper_name ^ " new post must be observed")
             ~post_kind:Board.Human_post
             ()
         with
         | Ok post -> post
         | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
       in
       let snapshot () =
         Keeper_event_queue_persistence.load_result ~base_path ~keeper_name
         |> function Ok queue -> Keeper_event_queue.to_list queue
           | Error detail -> Alcotest.fail detail in
       let preview, _, _ = Keeper_world_observation.collect_board_events_without_advancing_cursor
           ~base_path ~meta in
       Alcotest.(check int) "read-only preview shows new event" 1 (List.length preview);
       Alcotest.(check int) "preview does not queue event" 0 (List.length (snapshot ()));
       let events, new_count, mention_count =
         Keeper_world_observation.collect_board_events ~base_path ~meta
       in
       Alcotest.(check int) "live collection returns no ephemeral delivery" 0 (List.length events);
       Alcotest.(check int) "new event is durably queued once" 1 (List.length (snapshot ()));
       Alcotest.(check int) "new post count" 1 new_count;
       Alcotest.(check int) "new mention count" 1 mention_count;
       match snapshot () with
       | [ event ] ->
         Alcotest.(check string)
           "new event id"
           (Board.Post_id.to_string new_post.id)
           event.Keeper_event_queue.post_id
       | _ -> Alcotest.fail "expected exactly one new Board event")

let test_dashboard_projection_does_not_produce_attention_candidate () =
  let base_path = Env_config_core.base_path () in
  let keeper_name = "projection-read-only" in
  let meta =
    { (board_observation_meta keeper_name) with
      board_interests = [ "Ambient Board evidence" ] }
  in
  let entry = Keeper_registry.For_testing.register ~base_path keeper_name meta in
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
       ignore
         (Keeper_world_observation.collect_board_events ~base_path ~meta
           : Keeper_world_observation.pending_board_event list * int * int);
       Unix.sleepf 0.01;
       (match
          Board_dispatch.create_post
            ~author:"external-author"
            ~content:"ambient post requiring the structured attention judge"
            ~post_kind:Board.Human_post
            ()
        with
        | Ok _ -> ()
        | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error));
       ignore
         (Keeper_world_observation.collect_board_events_without_advancing_cursor
            ~base_path
            ~meta
           : Keeper_world_observation.pending_board_event list * int * int);
       (match
          Keeper_board_attention_candidate.load_candidates
            ~base_path
            ~keeper_name
        with
        | Ok [] -> ()
        | Ok candidates ->
          Alcotest.failf
            "read-only projection persisted %d attention candidates"
            (List.length candidates)
        | Error detail ->
          Alcotest.failf "candidate projection read failed: %s" detail);
       Alcotest.(check bool)
         "read-only projection did not wake the Keeper"
         false
         (Keeper_wake_flag.get entry.fiber_wakeup);
       ignore
         (Keeper_world_observation.collect_board_events ~base_path ~meta
           : Keeper_world_observation.pending_board_event list * int * int);
       (match
          Keeper_board_attention_candidate.load_candidates
            ~base_path
            ~keeper_name
        with
        | Ok [ { status = Keeper_board_attention_candidate.Pending _; _ } ] -> ()
        | Ok candidates ->
          Alcotest.failf
            "live owner collection persisted %d candidates instead of one Pending"
            (List.length candidates)
        | Error detail ->
          Alcotest.failf "owner candidate read failed: %s" detail);
       (* The live collector records the candidate and asks
          [Keeper_board_attention_worker_wake] for a judgment. Neither it nor
          [Wake.request] touches [fiber_wakeup]: the keeper wakes once the
          worker has judged, which [test_keeper_board_attention_worker] covers.
          Pinned as [false] so a synchronous wake here — which would put the
          keeper on a candidate the judge has not seen — fails. *)
       Alcotest.(check bool)
         "live owner collection defers the wake to the judgment worker"
         false
         (Keeper_wake_flag.get entry.fiber_wakeup))
;;

(* [vote] returns the post's score after the vote, not the amount this vote
   changed it. The two are equal for the first voter, which is why the field
   could sit under the name [delta] and read correctly everywhere it was tried
   (#27675). A second voter separates them: the total is 2, a change is 1. *)
let test_vote_returns_total_score_not_change () =
  let post =
    match
      Board_dispatch.create_post ~author:"score-author"
        ~content:"two voters separate a total from a change" ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  let vote_exn ~voter =
    match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter ~post_id ~direction:Board.Up with
    | Ok score -> score
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let first = vote_exn ~voter:"score-voter-a" in
  let second = vote_exn ~voter:"score-voter-b" in
  Alcotest.(check int) "first vote: total and change agree" 1 first;
  Alcotest.(check int) "second vote returns the total, not the change" 2 second
;;

let test_recent_sort_bypasses_hot_cutoff () =
  let create_post_exn ~author ~content =
    match
      Board_dispatch.create_post ~author ~content
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let vote_up_exn ~post_id ~voter =
    match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter ~post_id ~direction:Board.Up with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  for i = 1 to 101 do
    let hot_post =
      create_post_exn ~author:(Printf.sprintf "hot-author-%03d" i)
        ~content:(Printf.sprintf "hot post %03d" i)
    in
    vote_up_exn ~post_id:(Board.Post_id.to_string hot_post.id)
      ~voter:(Printf.sprintf "hot-voter-%03d" i)
  done;
  let cold_post =
    create_post_exn ~author:"recent-cold-author"
      ~content:"latest cold post should still win recent sort"
  in
  let cold_post_id = Board.Post_id.to_string cold_post.id in
  let recent_posts =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent ~limit:1 ()
  in
  let hot_posts =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Hot ~limit:1 ()
  in
  let recent_post_id =
    match recent_posts with
    | post :: _ -> Board.Post_id.to_string post.id
    | [] -> Alcotest.fail "expected recent posts"
  in
  let hot_post_id =
    match hot_posts with
    | post :: _ -> Board.Post_id.to_string post.id
    | [] -> Alcotest.fail "expected hot posts"
  in
  Alcotest.(check string) "recent returns latest post beyond hot top 100"
    cold_post_id recent_post_id;
  Alcotest.(check bool) "hot ranking still excludes cold post" false
    (String.equal hot_post_id cold_post_id)

let test_list_posts_with_filters () =
  let keeper_meta = `Assoc [ ("source", `String "masc_board_post") ] in
  let scoped_authors = [ "filter-human"; "filter-harness-bot"; "filter-keeper" ] in
  let is_scoped_author (p : Board.post) =
    List.mem (Board.Agent_id.to_string p.author) scoped_authors
  in
  ignore (Board_dispatch.create_post ~author:"filter-human" ~content:"human-filter-test"
            ~post_kind:Board.Human_post ());
  ignore (Board_dispatch.create_post ~author:"filter-harness-bot"
            ~content:"automation" ~visibility:Board.Internal ~ttl_hours:1
            ~hearth:"dashboard-harness" ~post_kind:Board.Automation_post ());
  ignore (Board_dispatch.create_post ~author:"filter-keeper" ~content:"keeper"
            ~post_kind:Board.Automation_post ~meta_json:keeper_meta ());
  let all_posts =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent ~limit:50 ()
    |> List.filter is_scoped_author
  in
  let no_system =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent ~exclude_system:true
      ~limit:50 ()
    |> List.filter is_scoped_author
  in
  let no_automation =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent
      ~exclude_automation:true ~limit:50 ()
    |> List.filter is_scoped_author
  in
  let human_only =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent ~exclude_system:true
      ~exclude_automation:true ~limit:50 ()
    |> List.filter is_scoped_author
  in
  Alcotest.(check int) "all posts" 3 (List.length all_posts);
  Alcotest.(check int) "exclude system" 3 (List.length no_system);
  Alcotest.(check int) "exclude automation" 1 (List.length no_automation);
  Alcotest.(check int) "exclude both" 1 (List.length human_only);
  Alcotest.(check string) "human remains" "filter-human"
    (human_only |> List.hd |> fun (p : Board.post) -> Board.Agent_id.to_string p.author)

let test_list_posts_matches_comment_author () =
  let matching_post =
    match
      Board_dispatch.create_post ~author:"post-owner-a"
        ~content:"comment author should surface this post"
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let other_post =
    match
      Board_dispatch.create_post ~author:"post-owner-b"
        ~content:"different comment author"
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let matching_post_id = Board.Post_id.to_string matching_post.id in
  let other_post_id = Board.Post_id.to_string other_post.id in
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:matching_post_id
       ~author:"comment-match-agent" ~content:"I touched this thread" ()
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:other_post_id
       ~author:"comment-other-agent" ~content:"Different author" ()
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let filtered =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent
      ~author_filter:"MATCH-AGENT" ~limit:20 ()
  in
  let ids =
    List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id) filtered
  in
  Alcotest.(check bool) "matching comment author includes post" true
    (List.mem matching_post_id ids);
  Alcotest.(check bool) "non matching comment author excluded" false
    (List.mem other_post_id ids)

let test_author_filter_treats_wildcards_literally () =
  ignore
    (Board_dispatch.create_post ~author:"wildcard-alpha"
       ~content:"literal wildcard filter" ~post_kind:Board.Human_post ());
  let filtered =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Board_dispatch.Recent
      ~author_filter:"%" ~limit:20 ()
  in
  Alcotest.(check int) "percent does not match all authors" 0
    (List.length filtered)

let test_recent_author_match_applies_before_limit () =
  let own =
    match
      Board_dispatch.create_post ~author:"exact-owner"
        ~content:"owned before unrelated traffic"
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  for index = 1 to 3 do
    ignore
      (Board_dispatch.create_post
         ~author:(Printf.sprintf "unrelated-%d" index)
         ~content:"newer unrelated traffic"
         ~post_kind:Board.Human_post
         ())
  done;
  let posts =
    Board_dispatch.list_recent_posts_matching_author_unchecked
      ~author_matches:(fun author ->
        String.equal (Board.Agent_id.to_string author) "exact-owner")
      ~limit:1
      ()
  in
  match posts with
  | [ post ] ->
    Alcotest.(check string)
      "newer unrelated posts do not consume the result limit"
      (Board.Post_id.to_string own.id)
      (Board.Post_id.to_string post.id)
  | _ -> Alcotest.fail "expected exactly one matching author post"

let post_ids posts =
  List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id) posts

(* The Board search box asks [list_posts ~text_query] for the whole Board
   (#52957). The text is found in the title, the body, the author id or the
   hearth, whatever its case. *)
let test_list_posts_text_query_matches_each_field () =
  let create ~author ~title ~content ?hearth () =
    let post =
      get_created
        (Board_dispatch.create_post ~author ~title ~content ?hearth
           ~post_kind:Board.Human_post ())
    in
    Board.Post_id.to_string post.id
  in
  let in_title =
    create ~author:"search-writer" ~title:"Quarterly ZQNEEDLE report"
      ~content:"nothing to see" ()
  in
  let in_body =
    create ~author:"search-writer" ~title:"Plain heading"
      ~content:"the zqneedle sits in the body" ()
  in
  let in_author =
    create ~author:"zqneedle-writer" ~title:"Plain heading" ~content:"plain text" ()
  in
  let in_hearth =
    create ~author:"search-writer" ~title:"Plain heading" ~content:"plain text"
      ~hearth:"zqneedle-hearth" ()
  in
  let _unmatched =
    create ~author:"search-writer" ~title:"Plain heading" ~content:"plain text" ()
  in
  let found text_query =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator
      ~sort_by:Board_dispatch.Recent ~text_query ~limit:50 ()
    |> post_ids
    |> List.sort String.compare
  in
  let expected = List.sort String.compare [ in_title; in_body; in_author; in_hearth ] in
  Alcotest.(check (list string)) "each field matches" expected (found "zqneedle");
  Alcotest.(check (list string)) "case does not matter" expected (found "ZqNeEdLe")

(* Hot without a full scan cuts a window of the top 500 posts before any
   filter runs. A text query reads every post, so a match ranked past that
   window is still found. *)
let test_list_posts_text_query_reads_past_the_hot_window () =
  let hot_window = 500 in
  let buried =
    get_created
      (Board_dispatch.create_post ~author:"buried-writer"
         ~content:"the zqburied post ranks last" ~post_kind:Board.Human_post ())
  in
  let buried_id = Board.Post_id.to_string buried.id in
  (* One down vote ranks it below every filler post, whatever their times. *)
  (match
     Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator
       ~voter:"buried-voter" ~post_id:buried_id ~direction:Board.Down
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  for index = 1 to hot_window do
    ignore
      (get_created
         (Board_dispatch.create_post ~author:"filler-writer"
            ~content:(Printf.sprintf "filler post %03d" index)
            ~post_kind:Board.Human_post ()))
  done;
  let hot ?text_query () =
    Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator
      ~sort_by:Board_dispatch.Hot ?text_query ~limit:10 ()
    |> post_ids
  in
  Alcotest.(check bool) "the buried post is not on the first Hot page" false
    (List.mem buried_id (hot ()));
  Alcotest.(check (list string)) "the text query finds it" [ buried_id ]
    (hot ~text_query:"zqburied" ())

(* A search never tells a reader of a post it cannot read, and a blank text
   filters nothing. *)
let test_list_posts_text_query_keeps_readers_and_ignores_blank_text () =
  let owner = "search-direct-owner" in
  let public =
    get_created
      (Board_dispatch.create_post ~author:owner ~content:"public zqsecret note"
         ~visibility:Board.Public ~post_kind:Board.Human_post ())
  in
  let _private_post =
    get_created
      (Board_dispatch.create_post ~author:owner
         ~content:"@search-direct-target private zqsecret note"
         ~visibility:Board.Direct ~post_kind:Board.Human_post ())
  in
  let ids reader ?text_query () =
    Board_dispatch.list_posts ~reader ~sort_by:Board_dispatch.Recent ?text_query
      ~limit:50 ()
    |> post_ids
  in
  let stranger = Masc_board_handlers.Board_access.named "search-stranger" in
  let operator = Masc_board_handlers.Board_access.Operator in
  Alcotest.(check (list string)) "a stranger finds only the public post"
    [ Board.Post_id.to_string public.id ] (ids stranger ~text_query:"zqsecret" ());
  Alcotest.(check int) "the operator finds both posts" 2
    (List.length (ids operator ~text_query:"zqsecret" ()));
  List.iter
    (fun blank ->
      Alcotest.(check (list string)) "a blank text filters nothing"
        (ids operator ()) (ids operator ~text_query:blank ()))
    [ ""; "   " ]

let test_post_without_kind_is_rejected () =
  let post_id = seed_post_without_kind () in
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Error (Board.Post_not_found _) -> ()
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok _ -> Alcotest.fail "post without post_kind must be rejected"

(** {1 Comment Operations} *)

let test_add_and_get_comments () =
  match
    Board_dispatch.create_post ~author:"commenter" ~content:"post for comments"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      (match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid ~author:"responder" ~content:"nice post" () with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok _ -> ());
      match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok comments ->
          Alcotest.(check bool) "has comment" true (List.length comments >= 1)

let test_comment_signal_preserves_comment_and_parent_identity () =
  let post =
    match
      Board_dispatch.create_post
        ~author:"commenter"
        ~content:"post for nested comments"
        ~post_kind:Board.Human_post
        ()
    with
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  let parent =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        ~post_id
        ~author:"first-responder"
        ~content:"parent comment"
        ()
    with
    | Error error -> Alcotest.fail (Board.show_board_error error)
    | Ok comment -> comment
  in
  let seen = ref None in
  Board_dispatch.set_board_signal_hook (fun signal -> seen := Some signal);
  let reply =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        ~post_id
        ~author:"second-responder"
        ~content:"child comment"
        ~parent_id:(Board.Comment_id.to_string parent.id)
        ()
    with
    | Error error -> Alcotest.fail (Board.show_board_error error)
    | Ok comment -> comment
  in
  match !seen with
  | Some { Board_dispatch.signal; _ } ->
    (match signal.kind with
     | Board_dispatch.Board_comment_added { comment_id; parent_id } ->
       Alcotest.(check (option string))
         "comment id comes from the accepted comment"
         (Some (Board.Comment_id.to_string reply.id))
         (Some (Board.Comment_id.to_string comment_id));
       Alcotest.(check (option string))
         "parent id comes from the accepted comment"
         (Some (Board.Comment_id.to_string parent.id))
         (Option.map Board.Comment_id.to_string parent_id)
     | Board_dispatch.Board_post_created
     | Board_dispatch.Board_post_updated _
     | Board_dispatch.Board_reaction_changed _
     | Board_dispatch.Board_vote_cast _ ->
       Alcotest.fail "comment write emitted the wrong Board signal kind")
  | None -> Alcotest.fail "comment write emitted no Board signal"

let test_comment_persists_post_reply_count () =
  let post =
    match
      Board_dispatch.create_post ~author:"automation-author"
        ~content:"automation post for reply_count persistence"
        ~post_kind:Board.Automation_post ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"automation-commenter"
       ~content:"automation/direct comment reply" ()
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ());
  (* Write-ahead (#28952): the comment append is the durable WAL row;
     the posts snapshot picks up the bumped reply_count on the next
     flush, exactly like vote counts — not inline with the comment. *)
  Board.flush_dirty (Board_dispatch.backend ());
  let persisted_reply_count =
    Board.persist_path (Board.global ())
    |> Fs_compat.load_jsonl
    |> List.find_map (fun json ->
      match Safe_ops.json_string_opt "id" json with
      | Some id when String.equal id post_id ->
        Some (Safe_ops.json_int ~default:(-1) "reply_count" json)
      | _ -> None)
  in
  Alcotest.(check (option int))
    "post snapshot reply_count updated by the flush after a comment"
    (Some 1)
    persisted_reply_count;
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok fetched ->
    Alcotest.(check int) "reply_count survives restart" 1 fetched.reply_count

let test_add_comment_persistence_failure_rolls_back_without_fanout () =
  let post =
    match
      Board_dispatch.create_post
        ~author:"comment-persist-fail-author"
        ~content:"post before comment append failure"
        ~post_kind:Board.Human_post
        ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  let keeper_signals = ref 0 in
  let sse_comment_added = ref 0 in
  Board_dispatch.set_board_signal_hook (fun _ -> incr keeper_signals);
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Comment_added _ -> incr sse_comment_added
    | _ -> ());
  with_blocked_board_masc_dir (fun () ->
  let before_errors = Board.persist_error_count () in
  check_source_io_error
    (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
       ~post_id
       ~author:"comment-persist-fail-responder"
       ~content:"this comment must not survive a failed append"
       ());
  Alcotest.(check bool)
    "persist error counter incremented"
    true
    (Board.persist_error_count () > before_errors);
  Alcotest.(check int) "keeper signal not emitted" 0 !keeper_signals;
  Alcotest.(check int) "SSE comment_added not emitted" 0 !sse_comment_added;
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok fetched ->
       Alcotest.(check int) "reply_count rolled back" 0 fetched.reply_count);
  match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok comments ->
      Alcotest.(check int)
        "failed comment rolled back in-memory comment"
        0
        (List.length comments)
  )

let test_get_post_and_comments_atomic () =
  match
    Board_dispatch.create_post ~author:"atomic-author"
      ~content:"atomic read body" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      (match
         Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid ~author:"first"
           ~content:"first comment" ()
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok _ -> ());
      (match
         Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid ~author:"second"
           ~content:"second comment" ()
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok _ -> ());
      match Board_dispatch.get_post_and_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok (fetched, comments) ->
          Alcotest.(check string) "post content matches"
            "atomic read body" fetched.body;
          Alcotest.(check int) "comment count" 2 (List.length comments)

let test_get_post_and_comments_missing_post () =
  match Board_dispatch.get_post_and_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id:"never-existed" with
  | Ok _ -> Alcotest.fail "expected Post_not_found"
  | Error (Board.Post_not_found _) -> ()
  | Error e ->
      Alcotest.fail
        (Printf.sprintf "expected Post_not_found, got %s"
           (Board.show_board_error e))

(* A read answers only that the id did not parse or that nothing has it. The
   [board_error] form keeps the same answers for callers that also write. *)
let test_read_answers_only_parse_and_absence () =
  (match Board_dispatch.read_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:"never-existed" with
   | Error (Board.Read_post_not_found "never-existed") -> ()
   | Error e -> Alcotest.fail ("expected Read_post_not_found, got " ^ Board.show_board_read_error e)
   | Ok _ -> Alcotest.fail "a missing post was read");
  (match Board_dispatch.read_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id:"../escape" with
   | Error (Board.Read_invalid_id _) -> ()
   | Error e -> Alcotest.fail ("expected Read_invalid_id, got " ^ Board.show_board_read_error e)
   | Ok _ -> Alcotest.fail "an invalid post id was read");
  (match Board_dispatch.read_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id:"never-existed" with
   | Error (Board.Read_post_not_found "never-existed") -> ()
   | Ok _ -> Alcotest.fail "a missing post returned comments"
   | Error e -> Alcotest.fail ("expected Read_post_not_found, got " ^ Board.show_board_read_error e));
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:"never-existed" with
  | Error (Board.Post_not_found "never-existed") -> ()
  | Error e -> Alcotest.fail ("expected Post_not_found, got " ^ Board.show_board_error e)
  | Ok _ -> Alcotest.fail "a missing post was read"

(** {1 Vote Operations} *)

let test_vote_post () =
  match
    Board_dispatch.create_post ~author:"voter-test" ~content:"vote me"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"judge" ~post_id:pid ~direction:Board.Up with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok score ->
          Alcotest.(check int) "score after upvote" 1 score

let test_vote_dedup () =
  match
    Board_dispatch.create_post ~author:"dedup-test" ~content:"dedup vote"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      ignore (Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"same-voter" ~post_id:pid ~direction:Board.Up);
      match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"same-voter" ~post_id:pid ~direction:Board.Up with
      | Ok _ -> Alcotest.fail "Expected Already_voted error"
      | Error (Board.Already_voted _) -> ()
      | Error e -> Alcotest.fail (Board.show_board_error e)

let test_vote_flip () =
  match
    Board_dispatch.create_post ~author:"flip-test" ~content:"flip vote"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      ignore (Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"flipper" ~post_id:pid ~direction:Board.Up);
      match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"flipper" ~post_id:pid ~direction:Board.Down with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok score ->
          Alcotest.(check int) "score after flip" (-1) score

let test_current_vote_lookup () =
  let vote_label = Option.map Board.vote_direction_to_string in
  match
    Board_dispatch.create_post ~author:"state-test" ~content:"state vote"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      (match Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:"reader" ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok vote ->
           Alcotest.(check (option string)) "post vote starts empty" None
             (vote_label vote));
      ignore (Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"reader" ~post_id:pid ~direction:Board.Up);
      (match Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:"reader" ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok vote ->
           Alcotest.(check (option string)) "post vote state" (Some "up")
             (vote_label vote));
      (match
         Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid ~author:"commenter"
           ~content:"vote this comment" ()
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok comment ->
           let cid = Board.Comment_id.to_string comment.id in
           (match
              Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:"reader"
                ~comment_id:cid
            with
            | Error e -> Alcotest.fail (Board.show_board_error e)
            | Ok vote ->
                Alcotest.(check (option string)) "comment vote starts empty" None
                  (vote_label vote));
           ignore
             (Board_dispatch.vote_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:"reader" ~comment_id:cid
                ~direction:Board.Down);
           match
             Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:"reader"
               ~comment_id:cid
           with
           | Error e -> Alcotest.fail (Board.show_board_error e)
           | Ok vote ->
               Alcotest.(check (option string)) "comment vote state"
                 (Some "down") (vote_label vote))

(* A flusher start that fails must clear the started flag so a later backend
   access can start one. The rollback compared against a freshly allocated
   [Active (b, true)], which [Atomic.compare_and_set] never matches, so the
   flag stayed set and no flusher ever started again. *)
let test_failed_flusher_start_clears_the_flag () =
  try
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env)
      ~sw
      (fun () ->
        let base_path = fresh_test_base_path () in
        Fs_compat.mkdir_p base_path;
        Board.reset_global_for_test ();
        Board_dispatch.reset_for_test ();
        (* The flusher forks on whatever switch the context names; a finished
           one makes the fork raise, which is the failure under test. *)
        let finished = Eio.Switch.run (fun inner -> inner) in
        Eio_context.with_turn_switch finished (fun () ->
          Result.get_ok (Board_dispatch.init_jsonl
            ~base_path:(Env_config_core.base_path ())
            ~recipient_lookup:every_name_declared ()));
        Alcotest.(check bool) "a failed start leaves no started flag" false
          (Board_dispatch.flusher_started_for_test ());
        Eio.Switch.fail sw Exit)
  with Exit -> ()

let test_vote_persisted_by_flusher_actor () =
  try
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env)
      ~clock
      ~mono_clock:(Eio.Stdenv.mono_clock env)
      ~sw
      (fun () ->
        let base_path = fresh_test_base_path () in
        Fs_compat.mkdir_p base_path;
        Board.reset_global_for_test ();
        Board_dispatch.reset_for_test ();
        Result.get_ok (Board_dispatch.init_jsonl
          ~base_path:(Env_config_core.base_path ())
          ~recipient_lookup:every_name_declared ());
        let post_id =
          match
            Board_dispatch.create_post ~author:"persist-test" ~content:"persist my vote"
              ~post_kind:Board.Human_post ()
          with
          | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
          | Ok post -> Board.Post_id.to_string post.id
        in
        (match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"judge" ~post_id ~direction:Board.Up with
         | Error e -> Alcotest.fail (Board.show_board_error e)
         | Ok _ -> ());
        let store = Board_dispatch.backend () in
        store.last_flush <- 0.0;
        (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
         | Ok _ -> ()
         | Error e -> Alcotest.fail (Board.show_board_error e));
        Eio.Time.sleep clock 0.1;
        Board.reset_global_for_test ();
        Board_dispatch.reset_for_test ();
        Result.get_ok (Board_dispatch.init_jsonl
          ~base_path:(Env_config_core.base_path ())
          ~recipient_lookup:every_name_declared ());
        (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
         | Error e -> Alcotest.fail (Board.show_board_error e)
         | Ok post ->
             Alcotest.(check int) "vote persisted after restart" 1 post.votes_up);
        Eio.Switch.fail sw Exit)
  with Exit -> ()


let test_reaction_toggle_and_summary () =
  match
    Board_dispatch.create_post ~author:"reaction-author"
      ~content:"reactable post" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let post_id = Board.Post_id.to_string post.id in
      (match
         Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
           ~target_id:post_id ~user_id:"reactor" ~emoji:"🚀"
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok (receipt : Board_dispatch.reaction_write) ->
           Alcotest.(check string) "reaction parent from write" post_id
             (Board.Post_id.to_string receipt.post_id);
           let result = receipt.reaction in
           Alcotest.(check bool) "reacted" true result.reacted;
           Alcotest.(check int) "summary length" 1 (List.length result.summary);
           (match result.summary with
            | summary :: _ ->
                Alcotest.(check string) "summary emoji" "🚀" summary.emoji;
                Alcotest.(check int) "summary count" 1 summary.count;
                Alcotest.(check bool) "summary reacted" true summary.reacted;
                Alcotest.(check (list string)) "summary recent users"
                  [ "reactor" ]
                  (List.map Board.Agent_id.to_string summary.recent_user_ids)
            | [] -> Alcotest.fail "expected reaction summary"));
      (match
         Board_dispatch.list_reactions ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
           ~target_id:post_id ~user_id:"reactor" ()
       with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok summaries ->
           Alcotest.(check int) "listed summary length" 1
             (List.length summaries));
      (match
         Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
           ~target_id:post_id ~user_id:"reactor" ~emoji:"🚀"
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok (receipt : Board_dispatch.reaction_write) ->
           let result = receipt.reaction in
           Alcotest.(check bool) "reacted after untoggle" false
             result.reacted;
           Alcotest.(check int) "summary empty after untoggle" 0
             (List.length result.summary))

let test_reaction_persistence_failure_returns_error_without_publish () =
  let post =
    match
      Board_dispatch.create_post
        ~author:"reaction-author"
        ~content:"reaction persistence boundary"
        ~post_kind:Board.Human_post
        ()
    with
    | Ok post -> post
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
  in
  let post_id = Board.Post_id.to_string post.id in
  let keeper_signals = ref 0 in
  let sse_reactions = ref 0 in
  Board_dispatch.set_board_signal_hook (fun _ -> incr keeper_signals);
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Reaction_changed _ -> incr sse_reactions
    | _ -> ());
  with_blocked_board_masc_dir (fun () ->
  let before_errors = Board.persist_error_count () in
  check_source_io_error
    (Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator
       ~target_type:Board.Reaction_post
       ~target_id:post_id
       ~user_id:"reactor"
       ~emoji:"🚀");
  Alcotest.(check bool)
    "persist error counter incremented"
    true
    (Board.persist_error_count () > before_errors);
  Alcotest.(check int) "Keeper signal not published" 0 !keeper_signals;
  Alcotest.(check int) "SSE reaction not published" 0 !sse_reactions;
  match
    Board_dispatch.list_reactions ~reader:Masc_board_handlers.Board_access.Operator
      ~target_type:Board.Reaction_post
      ~target_id:post_id
      ~user_id:"reactor"
      ()
  with
  | Error error -> Alcotest.fail (Board.show_board_error error)
  | Ok summaries ->
    Alcotest.(check int) "failed reaction stays absent in memory" 0 (List.length summaries)
  )
;;

let test_comment_reaction_survives_restart () =
  match
    Board_dispatch.create_post ~author:"reaction-author"
      ~content:"comment reaction parent" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let post_id = Board.Post_id.to_string post.id in
      let comment_id =
        match
          Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"commenter"
            ~content:"reactable comment" ()
        with
        | Error e -> Alcotest.fail (Board.show_board_error e)
        | Ok comment -> Board.Comment_id.to_string comment.id
      in
      (match
         Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_comment
           ~target_id:comment_id ~user_id:"reactor" ~emoji:"👏"
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok _ -> ());
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      Result.get_ok (Board_dispatch.init_jsonl
        ~base_path:(Env_config_core.base_path ())
        ~recipient_lookup:every_name_declared ());
      match
        Board_dispatch.list_reactions ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_comment
          ~target_id:comment_id ~user_id:"reactor" ()
      with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok summaries ->
          Alcotest.(check int) "restored summary length" 1
            (List.length summaries);
          match summaries with
          | summary :: _ ->
              Alcotest.(check string) "restored emoji" "👏" summary.emoji;
              Alcotest.(check int) "restored count" 1 summary.count;
              Alcotest.(check bool) "restored reacted" true summary.reacted;
              Alcotest.(check (list string)) "restored recent users"
                [ "reactor" ]
                (List.map Board.Agent_id.to_string summary.recent_user_ids)
          | [] -> Alcotest.fail "expected restored reaction summary"

let test_reaction_summary_recent_user_ids () =
  match
    Board_dispatch.create_post ~author:"reaction-author"
      ~content:"recent reactors parent" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let post_id = Board.Post_id.to_string post.id in
      List.iter
        (fun user_id ->
           match
             Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
               ~target_id:post_id ~user_id ~emoji:"👍"
           with
           | Ok _ -> ()
           | Error e -> Alcotest.fail (Board.show_board_error e))
        [ "reactor-a"; "reactor-b"; "reactor-c" ];
      match
        Board_dispatch.list_reactions ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
          ~target_id:post_id ~user_id:"reactor-b" ()
      with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok summaries ->
          match summaries with
          | summary :: _ ->
              Alcotest.(check string) "summary emoji" "👍" summary.emoji;
              Alcotest.(check int) "summary count" 3 summary.count;
              Alcotest.(check bool) "selected user reacted" true
                summary.reacted;
              Alcotest.(check int) "recent user cap input length" 3
                (List.length summary.recent_user_ids);
              List.iter
                (fun user_id ->
                   Alcotest.(check bool)
                     (Printf.sprintf "recent includes %s" user_id)
                     true
                     (List.exists
                        (fun u -> String.equal (Board.Agent_id.to_string u) user_id)
                        summary.recent_user_ids))
                [ "reactor-a"; "reactor-b"; "reactor-c" ]
          | [] -> Alcotest.fail "expected reaction summary"

let test_reaction_summary_batch () =
  match
    Board_dispatch.create_post ~author:"reaction-author"
      ~content:"batch reactors parent" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let post_id = Board.Post_id.to_string post.id in
      let comment_id =
        match
          Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"commenter"
            ~content:"batch reaction child" ()
        with
        | Error e -> Alcotest.fail (Board.show_board_error e)
        | Ok comment -> Board.Comment_id.to_string comment.id
      in
      List.iter
        (fun (target_type, target_id, user_id, emoji) ->
           match
             Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type ~target_id ~user_id
               ~emoji
           with
           | Ok _ -> ()
           | Error e -> Alcotest.fail (Board.show_board_error e))
        [
          (Board.Reaction_post, post_id, "reactor-a", "👍");
          (Board.Reaction_post, post_id, "reactor-b", "👍");
          (Board.Reaction_comment, comment_id, "reactor-b", "👏");
        ];
      let rows =
        match Board_dispatch.list_reactions_batch ~reader:Masc_board_handlers.Board_access.Operator
          ~targets:
            [
              (Board.Reaction_post, post_id);
              (Board.Reaction_comment, comment_id);
            ]
          ~user_id:"reactor-b" () with
        | Ok rows -> rows
        | Error error -> Alcotest.fail (Board.show_board_error error)
      in
      let summaries_for target =
        List.assoc_opt target rows |> Option.value ~default:[]
      in
      (match summaries_for (Board.Reaction_post, post_id) with
       | summary :: _ ->
           Alcotest.(check string) "post emoji" "👍" summary.emoji;
           Alcotest.(check int) "post count" 2 summary.count;
           Alcotest.(check bool) "post reacted" true summary.reacted
       | [] -> Alcotest.fail "expected post reaction summary");
      (match summaries_for (Board.Reaction_comment, comment_id) with
       | summary :: _ ->
           Alcotest.(check string) "comment emoji" "👏" summary.emoji;
           Alcotest.(check int) "comment count" 1 summary.count;
           Alcotest.(check bool) "comment reacted" true summary.reacted
       | [] -> Alcotest.fail "expected comment reaction summary")

let test_dashboard_detail_uses_authenticated_reaction_actor () =
  let post =
    match
      Board_dispatch.create_post
        ~author:"reaction-author"
        ~content:"credential-bound reaction state"
        ~post_kind:Board.Human_post
        ()
    with
    | Ok post -> post
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
  in
  let post_id = Board.Post_id.to_string post.id in
  (match
     Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator
       ~target_type:Board.Reaction_post
       ~target_id:post_id
       ~user_id:"credential-owner"
       ~emoji:"👍"
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error));
  let status, body =
    Server_routes_http_runtime.board_post_detail_json ~reader:Masc_board_handlers.Board_access.Operator
      ~config:None
      ~voter:(Some "forgeable-query-voter")
      ~reaction_actor:(Some "credential-owner")
      ~response_format:Server_board_post_response_format.Flat
      ~post_id ()
  in
  Alcotest.(check bool) "detail status" true (status = `OK);
  let open Yojson.Safe.Util in
  let summary =
    Yojson.Safe.from_string body
    |> member "reactions"
    |> to_list
    |> List.find_opt (fun json -> String.equal (json |> member "emoji" |> to_string) "👍")
  in
  match summary with
  | None -> Alcotest.fail "expected thumbs-up reaction summary"
  | Some summary ->
    Alcotest.(check bool)
      "reacted is bound to authenticated credential, not query voter"
       true
       (summary |> member "reacted" |> to_bool)

let test_dashboard_comment_context_contains_page_and_focus_ancestors () =
  let post = match Board_dispatch.create_post ~author:"context-reader"
      ~content:"comment context" ~post_kind:Board.Human_post () with
    | Ok post -> post | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error) in
  let post_id = Board.Post_id.to_string post.id in
  let add ?parent_id content = match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id
      ~author:"context-reader" ~content ?parent_id () with
    | Ok comment -> Board.Comment_id.to_string comment.id
    | Error error -> Alcotest.fail (Board.show_board_error error) in
  let root = add "root" in
  let old_reply = add ~parent_id:root "old focused reply" in
  for index = 1 to 20 do ignore (add (string_of_int index)) done;
  let newest_reply = add ~parent_id:root "newest reply" in
  let read ?focused_comment () =
    let status, body = Server_routes_http_runtime.board_post_detail_json ~reader:Masc_board_handlers.Board_access.Operator
      ?focused_comment ~config:None ~voter:None ~reaction_actor:None
      ~response_format:Server_board_post_response_format.Flat ~post_id () in
    Alcotest.(check bool) "detail available" true (status = `OK);
    Yojson.Safe.from_string body in
  let ids key json = Yojson.Safe.Util.(json |> member key |> to_list)
    |> List.map (fun row -> Yojson.Safe.Util.(row |> member "id" |> to_string)) in
  let latest = read () in
  Alcotest.(check bool) "ordinary numeric page excludes old root" false
    (List.mem root (ids "comments" latest));
  Alcotest.(check bool) "newest reply stays in the page" true
    (List.mem newest_reply (ids "comments" latest));
  Alcotest.(check bool) "ordinary context restores its parent" true
    (List.mem root (ids "comment_context" latest));
  let focused = read ~focused_comment:old_reply () in
  Alcotest.(check bool) "direct focus includes the old reply" true
    (List.mem old_reply (ids "comment_context" focused));
  Alcotest.(check bool) "direct focus retains its ancestor" true
    (List.mem root (ids "comment_context" focused));
  let missing = read ~focused_comment:"deleted-comment" () in
  Alcotest.(check (list string)) "missing focus still returns the ordinary context"
    (ids "comment_context" latest) (ids "comment_context" missing);
  (match Board_dispatch.vote_comment ~reader:Masc_board_handlers.Board_access.Operator ~comment_id:newest_reply ~voter:"context-voter"
      ~direction:Board.Up with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error));
  let voted = read () in
  Alcotest.(check bool) "a vote does not invalidate pagination structure" true
    (Yojson.Safe.Util.member "comment_revision" latest =
     Yojson.Safe.Util.member "comment_revision" voted);
  ignore (add "appended after the page");
  let changed = read () in
  Alcotest.(check bool) "appending invalidates the page snapshot revision" true
    (Yojson.Safe.Util.member "comment_revision" latest <>
     Yojson.Safe.Util.member "comment_revision" changed)

let test_board_post_response_format_query_contract () =
  let check_format label expected query =
    match Server_board_post_response_format.of_query query with
    | Error _ -> Alcotest.fail (label ^ ": expected a supported format")
    | Ok actual ->
      Alcotest.(check string)
        label
        (Server_board_post_response_format.to_wire expected)
        (Server_board_post_response_format.to_wire actual)
  in
  check_format
    "missing format defaults to nested"
    Server_board_post_response_format.Nested
    None;
  check_format
    "flat format is normalized at the boundary"
    Server_board_post_response_format.Flat
    (Some " FLAT ");
  match Server_board_post_response_format.of_query (Some "yaml") with
  | Ok _ -> Alcotest.fail "unsupported format must be rejected"
  | Error error ->
    let open Yojson.Safe.Util in
    let json = Server_board_post_response_format.error_json error in
    Alcotest.(check string)
      "typed error code"
      "unsupported_board_post_response_format"
      (json |> member "code" |> to_string)

let test_board_sse_reaction_changed () =
  let post_id =
    match
      Board_dispatch.create_post ~author:"reaction-author"
        ~content:"sse reaction parent" ~visibility:Board.Public ~post_kind:Board.Human_post ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> Board.Post_id.to_string post.id
  in
  let seen = ref None in
  Board_dispatch.set_board_sse_hook (fun event -> seen := Some event);
  (match
     Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
       ~target_id:post_id ~user_id:"reactor" ~emoji:"🔥"
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ());
  match !seen with
  | Some
      (Board_dispatch.Reaction_changed
         { target_type; target_id; user_id; emoji; reacted }) ->
      Alcotest.(check string) "target type" "post"
        (Board.reaction_target_type_to_string target_type);
      Alcotest.(check string) "target id" post_id target_id;
      Alcotest.(check string) "user" "reactor" user_id;
      Alcotest.(check string) "emoji" "🔥" emoji;
      Alcotest.(check bool) "reacted" true reacted
  | Some _ -> Alcotest.fail "expected reaction_changed SSE event"
  | None -> Alcotest.fail "expected board SSE event"

let test_board_signal_reaction_changed_resolves_comment_parent () =
  let post =
    match
      Board_dispatch.create_post ~author:"reaction-author"
        ~title:"Reaction parent title"
        ~content:"reaction parent content @keeper-alpha"
        ~post_kind:Board.Human_post ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  let comment =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"comment-author"
        ~content:"comment target" ()
    with
    | Error e -> Alcotest.fail (Board.show_board_error e)
    | Ok comment -> comment
  in
  let comment_id = Board.Comment_id.to_string comment.id in
  let seen = ref None in
  Board_dispatch.set_board_signal_hook (fun signal -> seen := Some signal);
  (match
     Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_comment
       ~target_id:comment_id ~user_id:"reactor" ~emoji:"👏"
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ());
  match !seen with
  | Some addressed ->
    let signal = addressed.Board_dispatch.signal in
    (match signal.Board_dispatch.kind with
     | Board_dispatch.Board_reaction_changed
         { target_type; target_id; user_id; emoji; reacted } ->
      Alcotest.(check string) "parent post id" post_id signal.Board_dispatch.post_id;
      Alcotest.(check string) "signal author is reactor" "reactor" signal.author;
      Alcotest.(check string) "target type" "comment"
        (Board.reaction_target_type_to_string target_type);
      Alcotest.(check string) "target id" comment_id target_id;
      Alcotest.(check string) "user" "reactor" user_id;
      Alcotest.(check string) "emoji" "👏" emoji;
      Alcotest.(check bool) "reacted" true reacted;
      Alcotest.(check string) "parent title" "Reaction parent title" signal.title;
      Alcotest.(check string) "parent content" "reaction parent content @keeper-alpha" signal.content
      ; (match addressed.audience with
         | Board.Thread_participants -> ()
         | _ -> Alcotest.fail "reaction audience must be thread participants")
     | _ -> Alcotest.fail "expected reaction_changed board signal")
  | None -> Alcotest.fail "expected reaction_changed board signal"

(* #29457: a vote is a board signal addressed at the voted-on author. The
   signal's [author] is the voter (the actor) and the payload carries whose
   writing was voted on, so the keeper router can wake that lane directly. *)
let vote_signals_seen () =
  let seen = ref [] in
  Board_dispatch.set_board_signal_hook (fun signal -> seen := signal :: !seen);
  fun () -> List.rev !seen

let test_nonpublic_votes_schedule_maintenance () =
  let module Persist = Masc_board_handlers.Board_core_persist in
  let reader = Masc_board_handlers.Board_access.Operator in
  let thread = get_created (Board_dispatch.create_post ~author:"owner"
      ~content:"thread" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string thread.id in
  let reply = Result.get_ok (Board_dispatch.add_comment ~reader ~post_id
      ~author:"reply-author" ~content:"reply" ()) in
  let comment_id = Board.Comment_id.to_string reply.id in
  let store = Board_dispatch.backend () in
  let voter = "peer" and direction = Board.Down in
  let scheduled vote =
    (* A single sweep and flush can fill this test store's inbox. No
       consumer runs here. Start each cast with all slots available. *)
    while Option.is_some (Eio.Stream.take_nonblocking store.flusher_inbox) do () done;
    Persist.reset_sweep_schedule_for_test store;
    ignore (Result.get_ok (vote ()));
    let sweep, flush = Persist.sweep_schedule_timestamps_for_test store in
    sweep > 0., flush > 0.
  in
  let post = scheduled (fun () -> Board_dispatch.vote ~reader ~post_id ~voter ~direction) in
  let comment = scheduled (fun () -> Board_dispatch.vote_comment ~reader ~comment_id ~voter ~direction) in
  Alcotest.(check (pair (pair bool bool) (pair bool bool)))
    "both votes reserve sweep and flush" ((true,true),(true,true)) (post,comment)

let test_vote_stream_rechecks_visibility () =
  let reader = Masc_board_handlers.Board_access.Operator in
  let create visibility =
    let post = get_created (Board_dispatch.create_post ~author:"first-owner"
        ~content:"thread" ~visibility ~post_kind:Board.Human_post ()) in
    Board.Post_id.to_string post.id
  in
  let internal = create Board.Internal and visible = create Board.Public in
  let events = ref [] in
  Board_dispatch.set_board_sse_hook (fun event -> events := event :: !events);
  let cast post_id =
    match Board_dispatch.vote ~reader ~voter:"worker" ~post_id ~direction:Board.Up with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  cast internal;
  Alcotest.(check bool) "internal vote is redacted" true
    (!events = [Board_dispatch.Board_changed]);
  let removed = ref false in
  Board_dispatch.set_board_signal_hook (fun { Board_dispatch.signal; _ } ->
    match signal.kind with
    | Board_dispatch.Board_vote_cast _ ->
      let result = Board_dispatch.delete_post
          ~authorization:Board.Operator_deletion ~post_id:visible in
      removed := Result.is_ok result;
      events := []
    | _ -> ());
  cast visible;
  Alcotest.(check bool) "post deleted before public stream" true !removed;
  Alcotest.(check bool) "removed post vote is redacted" true
    (!events = [Board_dispatch.Board_changed])

let after_persist_release action run =
  let module Hooks = Masc_board_handlers.Board_metrics_hooks in
  let quiet : Hooks.observer =
    { observe_persist_lock_acquire_sec = ignore
    ; observe_persist_lock_held_sec = ignore
    ; inc_dispatch_flusher_start_outcome = (fun () -> ()) }
  in
  let after _ =
    Hooks.set_observer quiet;
    action ()
  in
  Hooks.set_observer { quiet with observe_persist_lock_held_sec = after };
  Fun.protect ~finally:(fun () -> Hooks.set_observer quiet) run

let test_comment_vote_read_observes_one_state () =
  let reader = Masc_board_handlers.Board_access.Operator in
  let parent = get_created (Board_dispatch.create_post ~author:"owner" ~content:"private @reader"
      ~visibility:Board.Direct ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string parent.id in
  let comment = Result.get_ok (Board_dispatch.add_comment ~reader ~post_id
      ~author:"commenter" ~content:"reply" ()) in
  let comment_id = Board.Comment_id.to_string comment.id in
  let voter = "participant" in
  let cast direction =
    ignore (Result.get_ok (Board_dispatch.vote_comment ~reader ~voter ~comment_id ~direction)) in
  cast Board.Up;
  let read () = Board_dispatch.current_vote_for_comment ~reader ~voter ~comment_id in
  let at_release = after_persist_release (fun () -> cast Board.Down) read in
  Alcotest.(check bool) "parent and vote were read together" true
    (at_release = Ok (Some Board.Up));
  Alcotest.(check bool) "the later read observes the new direction" true
    (read () = Ok (Some Board.Down));
  let hidden = Masc_board_handlers.Board_access.Anonymous in
  Alcotest.(check bool) "hidden post stays absent without exposing the voter error" true
    (Board_dispatch.current_vote_for_post ~reader:hidden ~voter:"" ~post_id
      = Error (Board.Post_not_found post_id));
  Alcotest.(check bool) "hidden parent hides the comment without exposing the voter error" true
    (Board_dispatch.current_vote_for_comment ~reader:hidden ~voter:"" ~comment_id
      = Error (Board.Comment_not_found comment_id));
  let exception Reader_unavailable in
  let transient = Masc_board_handlers.Board_access.Named
      { name = "reader"; addressed_by = (fun _ -> raise Reader_unavailable) } in
  (match Board_dispatch.current_vote_for_comment ~reader:transient ~voter ~comment_id with
   | exception Reader_unavailable -> ()
   | _ -> Alcotest.fail "the reader callback must report its failure");
  Alcotest.(check bool) "a failed audience lookup leaves the Board usable" true
    (read () = Ok (Some Board.Down))

let test_vote_before_author_transfer () =
  let reader = Masc_board_handlers.Board_access.Operator in
  let post = get_created (Board_dispatch.create_post ~author:"first-owner"
      ~content:"original thread" ~visibility:Board.Public ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let observed = ref [] in
  Board_dispatch.set_board_signal_hook (fun addressed ->
    let signal = addressed.Board_dispatch.signal in
    match signal.kind with
    | Board_dispatch.Board_vote_cast vote ->
      observed := (vote.target_author, signal.content) :: !observed
    | _ -> ());
  (* A second writer wins the interval after the vote releases persistence
     and before its dispatcher runs. Perform the real edit at that boundary. *)
  let transfer () =
    match Board_dispatch.update_post ~post_id ~editor:"first-owner"
            ~content:"transferred thread" ~new_author:"next-owner" () with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  after_persist_release transfer (fun () ->
    match Board_dispatch.vote ~reader ~voter:"peer" ~post_id ~direction:Board.Up with
    | Ok score -> Alcotest.(check int) "vote committed" 1 score
    | Error e -> Alcotest.fail (Board.show_board_error e));
  let current = Result.get_ok (Board_dispatch.get_post ~reader ~post_id) in
  Alcotest.(check string) "the edit took effect" "next-owner" (Board.Agent_id.to_string current.author);
  Alcotest.(check (list (pair string string))) "signal belongs to the vote's publication"
    ["first-owner", "original thread"] !observed

let test_board_signal_vote_cast_on_post () =
  let post =
    match
      Board_dispatch.create_post ~author:"vote-author" ~title:"Vote parent"
        ~content:"vote parent content" ~visibility:Board.Public ~post_kind:Board.Human_post ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  let announced = ref [] in
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Post_voted { post_id; voter; _ } ->
      announced := (post_id, voter) :: !announced
    | _ -> ());
  let signals = vote_signals_seen () in
  (match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"  voter-one " ~post_id:(" " ^ post_id ^ " ") ~direction:Board.Up with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ());
  Alcotest.(check (list (pair string string))) "SSE uses the ledger identities"
    [post_id, "voter-one"] !announced;
  (match signals () with
   | [ addressed ] ->
     let signal = addressed.Board_dispatch.signal in
     (match signal.Board_dispatch.kind with
      | Board_dispatch.Board_vote_cast { target; target_author; voter; direction } ->
        (match target with
         | Board_dispatch.Vote_on_post id ->
           Alcotest.(check string) "target is the post" post_id id
         | Board_dispatch.Vote_on_comment _ -> Alcotest.fail "expected a post target");
        Alcotest.(check string) "target author" "vote-author" target_author;
        Alcotest.(check string) "voter" "voter-one" voter;
        Alcotest.(check string) "direction" "up"
          (Board.vote_direction_to_string direction);
        Alcotest.(check string) "signal author is the voter" "voter-one" signal.author;
        Alcotest.(check string) "signal post" post_id signal.Board_dispatch.post_id;
        Alcotest.(check string) "signal title" "Vote parent" signal.title;
        (match addressed.audience with
         | Board.Thread_participants -> ()
         | _ -> Alcotest.fail "vote audience must be thread participants")
      | _ -> Alcotest.fail "expected vote_cast board signal")
   | signals ->
     Alcotest.failf "expected exactly one board signal, got %d" (List.length signals));
  (* A same-direction duplicate is Already_voted: no store change, no signal. *)
  (match Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"voter-one" ~post_id ~direction:Board.Up with
   | Error (Board.Already_voted _) -> ()
   | Ok _ -> Alcotest.fail "expected Already_voted"
   | Error e -> Alcotest.fail (Board.show_board_error e));
  Alcotest.(check int) "duplicate vote emits no signal" 1 (List.length (signals ()))

let test_board_signal_vote_cast_on_comment_names_comment_author () =
  let post =
    match
      Board_dispatch.create_post ~author:"vote-post-author" ~title:"Comment vote parent"
        ~content:"comment vote parent content" ~visibility:Board.Public ~post_kind:Board.Human_post ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  let comment =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"vote-comment-author"
        ~content:"comment vote target" ()
    with
    | Error e -> Alcotest.fail (Board.show_board_error e)
    | Ok comment -> comment
  in
  let comment_id = Board.Comment_id.to_string comment.id in
  let announced = ref [] in
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Comment_voted { comment_id; voter; _ } ->
      announced := (comment_id, voter) :: !announced
    | _ -> ());
  let signals = vote_signals_seen () in
  (match
     Board_dispatch.vote_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:"  voter-two " ~comment_id:(" " ^ comment_id ^ " ") ~direction:Board.Down
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ());
  Alcotest.(check (list (pair string string))) "SSE uses the ledger identities"
    [comment_id, "voter-two"] !announced;
  match signals () with
  | [ addressed ] ->
    let signal = addressed.Board_dispatch.signal in
    (match signal.Board_dispatch.kind with
     | Board_dispatch.Board_vote_cast { target; target_author; voter; direction } ->
       (match target with
        | Board_dispatch.Vote_on_comment id ->
          Alcotest.(check string) "target is the comment" comment_id id
        | Board_dispatch.Vote_on_post _ -> Alcotest.fail "expected a comment target");
       Alcotest.(check string) "target author is the commenter" "vote-comment-author"
         target_author;
       Alcotest.(check string) "voter" "voter-two" voter;
       Alcotest.(check string) "direction" "down"
         (Board.vote_direction_to_string direction);
       Alcotest.(check string) "signal post is the parent" post_id
         signal.Board_dispatch.post_id
     | _ -> Alcotest.fail "expected vote_cast board signal")
  | signals ->
    Alcotest.failf "expected exactly one board signal, got %d" (List.length signals)

let test_reaction_rejects_unsupported_emoji () =
  match
    Board_dispatch.create_post ~author:"reaction-author"
      ~content:"unsupported reaction parent" ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let post_id = Board.Post_id.to_string post.id in
      match
        Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
          ~target_id:post_id ~user_id:"reactor" ~emoji:"😄"
      with
      | Ok _ -> Alcotest.fail "expected Validation_error"
      | Error (Board.Validation_error _) -> ()
      | Error e -> Alcotest.fail (Board.show_board_error e)

(** {1 Stats / Search / Hearth} *)

let test_stats () =
  let stats = Board_dispatch.stats ~reader:Masc_board_handlers.Board_access.Operator () in
  match stats with
  | `Assoc fields ->
      Alcotest.(check bool) "has post_count"
        true (List.mem_assoc "post_count" fields)
  | _ -> Alcotest.fail "stats should be JSON object"

let test_search () =
  ignore (Board_dispatch.create_post ~author:"searcher"
            ~content:"unique_dispatch_search_term" ~post_kind:Board.Human_post ());
  let results = Board_dispatch.search ~reader:Masc_board_handlers.Board_access.Operator ~query:"unique_dispatch_search_term" ~limit:10 in
  Alcotest.(check bool) "found search result" true (List.length results >= 1)

let test_hearths () =
  ignore (Board_dispatch.create_post ~author:"hearth-test" ~content:"fire topic"
    ~hearth:"test-hearth" ~post_kind:Board.Human_post ());
  ignore (Board_dispatch.create_post ~author:"hearth-system" ~content:"system topic"
    ~hearth:"system-hearth" ~post_kind:Board.System_post ());
  ignore (Board_dispatch.create_post ~author:"hearth-automation" ~content:"automation topic"
    ~hearth:"automation-hearth" ~post_kind:Board.Automation_post ());
  let hearths = Board_dispatch.list_hearths ~reader:Masc_board_handlers.Board_access.Operator () in
  let count name rows = List.assoc_opt name rows |> Option.value ~default:0 in
  Alcotest.(check bool) "has hearths" true (List.length hearths >= 3);
  Alcotest.(check int) "unfiltered system count" 1 (count "system-hearth" hearths);
  Alcotest.(check int) "unfiltered automation count" 1 (count "automation-hearth" hearths);
  let without_system = Board_dispatch.list_hearths ~reader:Masc_board_handlers.Board_access.Operator ~exclude_system:true () in
  Alcotest.(check int) "system excluded" 0 (count "system-hearth" without_system);
  Alcotest.(check int) "automation retained" 1 (count "automation-hearth" without_system);
  let direct_only =
    Board_dispatch.list_hearths ~reader:Masc_board_handlers.Board_access.Operator ~exclude_system:true ~exclude_automation:true ()
  in
  Alcotest.(check int) "automation excluded" 0 (count "automation-hearth" direct_only);
  Alcotest.(check int) "human retained" 1 (count "test-hearth" direct_only)

let test_whitespace_hearth_becomes_none () =
  (* Issue #40070: a whitespace-only hearth must not become Some "" in the
     store. The list filter (board_dispatch.ml) trims and lowercases before
     matching, so a stored Some "" identifies a hearth that cannot be
     selected by any hearth= value. Treat whitespace-only as None. *)
  match
    Board_dispatch.create_post ~author:"hearth-ws" ~content:"whitespace hearth"
      ~hearth:"   " ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      Alcotest.(check (option string)) "whitespace-only hearth stored as None"
        None post.hearth

let test_set_thread_id () =
  match
    Board_dispatch.create_post ~author:"thread-test" ~content:"link me"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      match Board_dispatch.set_thread_id ~post_id:pid ~thread_id:"thread-abc" with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok () ->
          match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
          | Error e -> Alcotest.fail (Board.show_board_error e)
          | Ok p ->
              Alcotest.(check (option string)) "thread_id set"
                (Some "thread-abc") p.thread_id

let test_set_pinned () =
  match
    Board_dispatch.create_post ~author:"pin-test" ~content:"pin me"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      Alcotest.(check bool) "post starts unpinned" false post.pinned;
      (match Board_dispatch.set_pinned ~post_id:pid ~pinned:true with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok () -> ());
      (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok p -> Alcotest.(check bool) "pinned set in memory" true p.pinned);
      (* set_pinned marks the post dirty, so the flag must survive a restart
         (unlike set_thread_id which is in-memory only). *)
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      Result.get_ok (Board_dispatch.init_jsonl
        ~base_path:(Env_config_core.base_path ())
        ~recipient_lookup:every_name_declared ());
      (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok p -> Alcotest.(check bool) "pinned survives restart" true p.pinned);
      (match Board_dispatch.set_pinned ~post_id:pid ~pinned:false with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok () -> ());
      match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok p -> Alcotest.(check bool) "unpinned after toggle off" false p.pinned

let test_set_pinned_missing_post () =
  match Board_dispatch.set_pinned ~post_id:"never-existed" ~pinned:true with
  | Ok () -> Alcotest.fail "expected Post_not_found"
  | Error (Board.Post_not_found _) -> ()
  | Error e -> Alcotest.fail (Board.show_board_error e)

let test_set_pinned_persistence_failure_rolls_back () =
  let post =
    match
      Board_dispatch.create_post
        ~author:"pin-persist-fail-author"
        ~content:"pin must roll back on failed append"
        ~post_kind:Board.Human_post
        ()
    with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> post
  in
  let post_id = Board.Post_id.to_string post.id in
  let active = Board.global () in
  let observed_source = posts_observation active in
  let cursor_before = Board_dispatch.current_post_cursor () in
  with_blocked_board_masc_dir (fun () ->
  let before_errors = Board.persist_error_count () in
  check_source_io_error (Board_dispatch.set_pinned ~post_id ~pinned:true);
  check_retained_posts_source observed_source active;
  Alcotest.(check (pair (float 0.0) (option string))) "refused pin restores cursor index"
    cursor_before (Board_dispatch.current_post_cursor ());
  Alcotest.(check bool)
    "persist error counter incremented"
    true
    (Board.persist_error_count () > before_errors);
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok fetched ->
      Alcotest.(check bool) "pinned rolled back" false fetched.pinned

(* An edit, a thread change, a pin, a close, a reopen and a delete each change
   what a page of the board answers, so each raises one [Post_changed] naming
   the post and what was done to it. *)
  )

let check_updated_cursor_against_posts () =
  let posts = Board_dispatch.list_posts_unchecked ~limit:max_int () in
  let token (post : Board.post) = post.updated_at, Board.Post_id.to_string post.id in
  let compare_token (at, ai) (bt, bi) =
    let order = Float.compare at bt in if order <> 0 then order else String.compare ai bi in
  let sorted = List.sort (fun a b -> compare_token (token a) (token b)) posts in
  let ids = List.map (fun (p : Board.post) -> Board.Post_id.to_string p.id) in
  let cursors = (neg_infinity, None) :: List.map (fun p -> let ts, id = token p in ts, Some id) sorted in
  List.iter (fun ((ts, id) as cursor) ->
    let expected = List.filter (fun p -> compare_token (token p) (ts, Option.value ~default:"" id) > 0) sorted in
    Alcotest.(check (list string)) "indexed range matches current source order"
      (ids expected) (ids (Board_dispatch.list_posts_after_cursor_unchecked cursor))) cursors;
  match List.rev sorted with
  | [] -> Alcotest.(check (option string)) "empty board has no head ID" None (snd (Board_dispatch.current_post_cursor ()))
  | latest :: _ ->
    let ts, id = token latest in
    Alcotest.(check (pair (float 0.0) (option string))) "indexed head matches current post" (ts, Some id)
      (Board_dispatch.current_post_cursor ())
;;

let test_each_post_write_announces_its_change () =
  let changes = ref [] in
  let others = ref 0 in
  Board_dispatch.set_board_sse_hook (function
    | Board_dispatch.Post_changed { post_id; change } ->
      changes := (post_id, Board_dispatch.post_change_to_string change) :: !changes
    | _ -> incr others);
  let post =
    match
      Board_dispatch.create_post ~author:"write-hook" ~content:"a post to write to"
        ~visibility:Board.Public ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  let ok label = function
    | Ok _ -> check_updated_cursor_against_posts ()
    | Error e -> Alcotest.fail (label ^ ": " ^ Board.show_board_error e)
  in
  Alcotest.(check int) "creating raises its own event" 1 !others;
  ok "update"
    (Board_dispatch.update_post ~post_id ~editor:"write-hook"
       ~content:"a post to write to, edited" ());
  (* The store trims the id it is given; the event names the post as stored. *)
  ok "thread"
    (Board_dispatch.set_thread_id ~post_id:(" " ^ post_id ^ " ")
       ~thread_id:"write-hook-thread");
  ok "pin" (Board_dispatch.set_pinned ~post_id ~pinned:true);
  ok "unpin" (Board_dispatch.set_pinned ~post_id ~pinned:false);
  ok "close"
    (Board_dispatch.set_closed ~post_id ~closed_by:"write-hook"
       ~successor:Board.No_successor ~summary:"done" ());
  ok "reopen" (Board_dispatch.reopen ~post_id);
  ok "delete" (Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id);
  Alcotest.(check (list (pair string string)))
    "each write is announced once, in order"
    (List.map (fun change -> (post_id, change))
       [ "edited"; "thread_set"; "pinned"; "unpinned"; "closed"; "reopened";
         "deleted" ])
    (List.rev !changes);
  Alcotest.(check int) "no other event was raised" 1 !others

let test_comment_and_vote_advance_cursor_index () =
  let post = get_created (Board_dispatch.create_post ~author:"cursor-writer" ~content:"cursor parent"
    ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let store = Board.global () in
  let require = function Ok _ -> () | Error error -> Alcotest.fail (Board.show_board_error error) in
  require (Board.add_comment store ~reader:Masc_board_handlers.Board_access.Operator
    ~lookup:every_name_declared ~post_id ~author:"cursor-reader" ~content:"comment changes parent" ());
  check_updated_cursor_against_posts ();
  require (Board.vote store ~reader:Masc_board_handlers.Board_access.Operator
    ~voter:"cursor-reader" ~post_id ~direction:Board.Up);
  check_updated_cursor_against_posts ()
;;

(* A write the store refuses changed nothing, so nothing is announced. *)
let test_direct_comments_cannot_expand_readership () =
  let post = get_created (Board_dispatch.create_post ~author:"writer"
      ~content:"@reader private thread" ~visibility:Board.Direct ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let store = Board.global () in
  let count () = List.length (Result.get_ok (Board.read_comments store ~post_id)) in
  let before = count () in
  List.iter (fun content ->
    match Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store ~lookup:every_name_declared ~post_id ~author:"writer" ~content () with
    | Error (Board.Validation_error _) -> ()
    | Error error -> Alcotest.fail (Board.show_board_error error)
    | Ok _ -> Alcotest.fail "a comment enlarged the private thread's readers")
    ["@@all secret"; "@outsider secret"];
  Alcotest.(check int) "refused comments leave no rows" before (count ());
  List.iter (fun content ->
    match Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store ~lookup:every_name_declared ~post_id ~author:"writer" ~content () with
    | Ok _ -> () | Error error -> Alcotest.fail (Board.show_board_error error))
    ["@reader allowed"; "@writer allowed"; "ordinary reply"];
  Alcotest.(check int) "existing readers and ordinary replies still work" (before + 3) (count ())

let test_a_refused_post_write_announces_nothing () =
  let events = ref 0 in
  Board_dispatch.set_board_sse_hook (fun _ -> incr events);
  let missing = "never-existed-write-hook" in
  let refused label = function
    | Ok _ -> Alcotest.fail (label ^ ": a missing post took the write")
    | Error _ -> ()
  in
  refused "update"
    (Board_dispatch.update_post ~post_id:missing ~editor:"write-hook"
       ~content:"nothing to edit" ());
  refused "thread" (Board_dispatch.set_thread_id ~post_id:missing ~thread_id:"t");
  refused "pin" (Board_dispatch.set_pinned ~post_id:missing ~pinned:true);
  refused "close"
    (Board_dispatch.set_closed ~post_id:missing ~closed_by:"write-hook"
       ~successor:Board.No_successor ~summary:"done" ());
  refused "reopen" (Board_dispatch.reopen ~post_id:missing);
  refused "delete" (Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id:missing);
  Alcotest.(check int) "no refused write was announced" 0 !events

let test_set_closed_and_reopen_round_trip () =
  match
    Board_dispatch.create_post ~author:"close-test" ~content:"close me"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      Alcotest.(check bool) "post starts open" true (Option.is_none post.closed);
      (match
         Board_dispatch.set_closed ~post_id:pid ~closed_by:"an-operator"
           ~successor:Board.No_successor ~summary:"wrapped up" ()
       with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok () -> ());
      (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok p ->
           (match p.closed with
            | None -> Alcotest.fail "expected closed state in memory"
            | Some c ->
                Alcotest.(check string) "closed_by recorded" "an-operator"
                  (Board.Agent_id.to_string c.closed_by);
                Alcotest.(check (option string)) "summary recorded"
                  (Some "wrapped up") c.summary));
      (* set_closed marks the post dirty via append_post, so it must survive
         a restart the same way set_pinned does. *)
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      Result.get_ok (Board_dispatch.init_jsonl
        ~base_path:(Env_config_core.base_path ())
        ~recipient_lookup:every_name_declared ());
      (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok p ->
           Alcotest.(check bool) "closed survives restart" true
             (Option.is_some p.closed));
      (match Board_dispatch.reopen ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok () -> ());
      match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
      | Error e -> Alcotest.fail (Board.show_board_error e)
      | Ok p ->
          Alcotest.(check bool) "reopened after toggle off" true
            (Option.is_none p.closed)

let test_set_closed_missing_post () =
  match
    Board_dispatch.set_closed ~post_id:"never-existed" ~closed_by:"op"
      ~successor:Board.No_successor ~summary:"no such post" ()
  with
  | Ok () -> Alcotest.fail "expected Post_not_found"
  | Error (Board.Post_not_found _) -> ()
  | Error e -> Alcotest.fail (Board.show_board_error e)

let refused_close_leaves_post_open ~successor ~expect_message () =
  match
    Board_dispatch.create_post ~author:"close-test" ~content:"close me"
      ~post_kind:Board.Human_post ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post ->
      let pid = Board.Post_id.to_string post.id in
      (match
         Board_dispatch.set_closed ~post_id:pid ~closed_by:"an-operator"
           ~successor:(successor pid) ~summary:"wrapped up" ()
       with
       | Error (Board.Validation_error message) ->
           Alcotest.(check bool) "successor is refused with a reason" true
             (expect_message pid message)
       | Ok () -> Alcotest.fail "the close was accepted"
       | Error e -> Alcotest.fail (Board.show_board_error e));
      (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pid with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok p ->
           Alcotest.(check bool) "refused close leaves the post open" true
             (Option.is_none p.closed))

let test_set_closed_refuses_self_successor () =
  refused_close_leaves_post_open
    ~successor:(fun pid -> Board.Successor pid)
    ~expect_message:(fun pid message ->
      String.equal message (Printf.sprintf "post %s cannot be its own successor" pid))
    ()

let test_set_closed_refuses_missing_successor () =
  refused_close_leaves_post_open
    ~successor:(fun _ -> Board.Successor "never-existed")
    ~expect_message:(fun _ message ->
      String_util.string_contains_substring
        ~needle:"does not refer to an existing post" message)
    ()

let test_reopen_missing_post () =
  match Board_dispatch.reopen ~post_id:"never-existed" with
  | Ok () -> Alcotest.fail "expected Post_not_found"
  | Error (Board.Post_not_found _) -> ()
  | Error e -> Alcotest.fail (Board.show_board_error e)

(** {1 Validation} *)

let test_empty_content () =
  match
    Board_dispatch.create_post ~author:"validator" ~content:""
      ~post_kind:Board.Human_post ()
  with
  | Ok _ -> Alcotest.fail "Expected validation error for empty content"
  | Error failure when
      (match Board.Post_publication_failure.cause failure with
       | Board.Post_publication_failure.Board_error (Board.Validation_error _) -> true
       | Board.Post_publication_failure.Board_error _
       | Board.Post_publication_failure.Raised _ -> false) -> ()
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)

let test_invalid_author () =
  match
    Board_dispatch.create_post ~author:"" ~content:"valid content"
      ~post_kind:Board.Human_post ()
  with
  | Ok _ -> Alcotest.fail "Expected validation error for empty author"
  | Error _ -> ()

let expect_validation_error label = function
  | Error failure ->
    (match Board.Post_publication_failure.cause failure with
     | Board.Post_publication_failure.Board_error (Board.Validation_error _) -> ()
     | Board.Post_publication_failure.Board_error _
     | Board.Post_publication_failure.Raised _ ->
       Alcotest.failf "%s: %s" label (Board.Post_publication_failure.to_string failure))
  | Ok _ -> Alcotest.failf "%s: expected Validation_error" label
;;

let test_direct_post_requires_exact_targets () =
  expect_validation_error
    "targetless Direct post"
    (Board_dispatch.create_post
       ~author:"validator"
       ~content:"private but unaddressed"
       ~visibility:Board.Direct
       ~post_kind:Board.Human_post
       ());
  expect_validation_error
    "Direct broadcast"
    (Board_dispatch.create_post
       ~author:"validator"
       ~content:"@@all private broadcast is contradictory"
       ~visibility:Board.Direct
       ~post_kind:Board.Human_post
       ())
;;

let audience_label = function
  | Board.Targets _ -> "targets"
  | Board.Broadcast -> "broadcast"
  | Board.Thread_participants -> "thread_participants"
  | Board.Discoverable -> "discoverable"
;;

(* [Agent_id.of_string] checks shape only — 1..64 of [a-zA-Z0-9._-] with one
   optional colon — so a candidate it rejects fails on a character or a length
   no keeper name can have. [board_audience.ml] reads those as prose rather
   than as an address that went wrong, and records what the rejection was
   actually catching in the live log: a bare "@" five times, "@@" three times,
   and "@internals/libs/errors/asyncErrorHandler." once.

   A plausible misspelling ("@alcie" for "@alice") passes the shape check and
   is still lost on the read side; that gap needs the keeper registry at the
   write boundary and is not what this pins. *)
let test_malformed_target_is_read_as_prose () =
  Alcotest.(check string)
    "a token no Agent_id can be is prose, not a failed address"
    "discoverable"
    (match
       Board.audience_for_post
         ~lookup:every_name_declared
         ~post_kind:Board.Human_post
         ~visibility:Board.Public
         ~title:""
         ~content:"please inspect @!"
     with
     | Ok (audience, _unresolved) -> audience_label audience
     | Error error -> Board.show_board_error error)
;;

let test_prose_mentions_do_not_record_validation_rejections () =
  (* Reading an old comment must not replay security diagnostics for text
     which is not an identity. This token was observed in live Board prose. *)
  let content = "please inspect @check·lint and @internals/libs/errors" in
  let before = Validation.get_rejection_stats () in
  List.iter
    (fun _ ->
       (match Board.audience_for_comment ~lookup:every_name_declared ~content with
        | Ok (Board.Thread_participants, _unresolved) -> ()
        | Ok _ -> Alcotest.fail "prose unexpectedly addressed a keeper"
        | Error error -> Alcotest.fail (Board.show_board_error error));
       Alcotest.(check (pair int (float 0.0)))
         "repeated prose reads preserve rejection count and timestamp"
         before (Validation.get_rejection_stats ()))
    [ (); (); () ];
  (* A name with a dot or a colon cannot be a candidate (it could leave a
     Keeper's directory once it became a file name), so it is prose beside the
     rejected tokens; only the plain name is a target. *)
  (match
     Board.audience_for_comment
       ~lookup:every_name_declared
       ~content:"@check·lint @edgar.a.poe @keeper:MiXeD.Agent @alice-bot"
   with
   | Ok (Board.Targets targets, unresolved) ->
     Alcotest.(check (list string)) "only the plain name is a target"
       [ "alice-bot" ]
       (List.map Board.Agent_id.to_string targets);
     Alcotest.(check (list string)) "prose is not reported as unresolved" [] unresolved
   | Ok _ -> Alcotest.fail "the plain name lost its target audience"
   | Error error -> Alcotest.fail (Board.show_board_error error));
  Alcotest.(check (pair int (float 0.0)))
    "mixed mentions preserve rejection statistics"
    before (Validation.get_rejection_stats ());
  expect_validation_error "invalid external author"
    (Board_dispatch.create_post ~author:"check·lint" ~content:"valid content"
       ~post_kind:Board.Human_post ());
  let count, timestamp = Validation.get_rejection_stats () in
  Alcotest.(check int) "external identity rejection remains observable"
    (fst before + 1) count;
  Alcotest.(check bool) "external rejection has a timestamp" true
    (timestamp > 0.0)
;;

(* Unlisted means "not in feeds, but accessible", and a keeper's feed is its
   attention collector: an unaddressed Unlisted post is thread activity, so
   no keeper pays an attention judgment for it. Verification verdict receipts
   are written this way. An explicit address or @@all still wins, and an
   Internal post stays discoverable. *)
let test_unlisted_post_is_not_discoverable () =
  let label ~visibility ~content =
    match
      Board.audience_for_post
        ~lookup:every_name_declared
        ~post_kind:Board.Human_post
        ~visibility
        ~title:""
        ~content
    with
    | Ok (audience, _unresolved) -> audience_label audience
    | Error error -> Board.show_board_error error
  in
  Alcotest.(check string)
    "unaddressed unlisted post is thread activity"
    "thread_participants"
    (label ~visibility:Board.Unlisted ~content:"Approved task task-1 (vrf:v1)");
  Alcotest.(check string)
    "addressed unlisted post keeps its targets"
    "targets"
    (label ~visibility:Board.Unlisted ~content:"@keeper-a Approved task task-1");
  Alcotest.(check string)
    "@@all on an unlisted post still broadcasts"
    "broadcast"
    (label ~visibility:Board.Unlisted ~content:"@@all read this");
  Alcotest.(check string)
    "unaddressed internal post stays discoverable"
    "discoverable"
    (label ~visibility:Board.Internal ~content:"Stalled task task-1 (vrf:v1)")
;;

let test_write_boundary_emits_typed_audience () =
  let seen = ref None in
  Board_dispatch.set_board_signal_hook (fun addressed -> seen := Some addressed);
  (match
     Board_dispatch.create_post
       ~author:"validator"
       ~content:"@MiXeD-Agent inspect this"
       ~post_kind:Board.Human_post
       ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error));
  match !seen with
  | None -> Alcotest.fail "typed Board signal was not emitted"
  | Some addressed ->
    (match addressed.Board_dispatch.audience with
     | Board.Targets [ target ] ->
       Alcotest.(check string)
         "Board target retains the typed source identity"
         "MiXeD-Agent"
         (Board.Agent_id.to_string target)
     | _ -> Alcotest.fail "expected one exact Board target")
;;

(* A system post is written by platform code, and the text it carries is
   evidence such as an evaluator message or a commit refusal. An address inside
   that text neither wakes a keeper nor rejects the post, so its audience
   follows its visibility alone. Each address form is tried alone, because the
   mixed text fails on the old behaviour only through its unsupported selector
   and would leave the target and broadcast forms unpinned. The same text on a
   human post still counts as an address. *)
let test_system_post_text_is_not_an_address () =
  let audience ~post_kind ~visibility content =
    Board.audience_for_post
      ~lookup:every_name_declared ~post_kind ~visibility ~title:content ~content
    |> Result.map fst
  in
  let expected_for = function
    | Board.Public | Board.Internal -> "discoverable"
    | Board.Unlisted -> "thread_participants"
    | Board.Direct -> "error"
  in
  List.iter
    (fun content ->
       List.iter
         (fun visibility ->
            let label = Printf.sprintf "%S" content in
            match audience ~post_kind:Board.System_post ~visibility content with
            | Ok found ->
              Alcotest.(check string) label (expected_for visibility) (audience_label found)
            | Error _ ->
              Alcotest.(check string) label (expected_for visibility) "error")
         [ Board.Public; Board.Internal; Board.Unlisted; Board.Direct ])
    [ "gate=evaluator: commit refused @keeper-a"
    ; "gate=evaluator: commit refused @@all"
    ; "gate=evaluator: commit refused @@internal"
    ; "gate=evaluator: commit refused @keeper-a @@internal @@all"
    ];
  let human content =
    match audience ~post_kind:Board.Human_post ~visibility:Board.Internal content with
    | Ok found -> audience_label found
    | Error error -> "error: " ^ Board.show_board_error error
  in
  Alcotest.(check string) "human @name is an address" "targets" (human "refused @keeper-a");
  Alcotest.(check string) "human @@all is a broadcast" "broadcast" (human "refused @@all");
  Alcotest.(check bool) "human unsupported selector is refused" true
    (match audience ~post_kind:Board.Human_post ~visibility:Board.Internal "refused @@internal" with
     | Error (Board.Validation_error _) -> true
     | Error _ | Ok _ -> false)

let test_system_post_with_address_text_is_written_unaddressed () =
  let seen = ref None in
  Board_dispatch.set_board_signal_hook (fun addressed -> seen := Some addressed);
  (match
     Board_dispatch.create_post
       ~author:"system"
       ~content:"Stalled task task-1. gate=evaluator: refused @keeper-a @@internal"
       ~post_kind:Board.System_post
       ~visibility:Board.Internal
       ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error));
  match !seen with
  | None -> Alcotest.fail "typed Board signal was not emitted"
  | Some addressed ->
    Alcotest.(check string)
      "the evidence text addressed nobody"
      "discoverable"
      (audience_label addressed.Board_dispatch.audience)

(* The Fusion sink creates its post once per run, as an unlisted system post
   whose text names a Keeper. The signal carries the audience that creation
   recorded, and an exact replay emits nothing. *)
let test_fusion_creation_emits_the_recorded_audience () =
  let seen = ref [] in
  Board_dispatch.set_board_signal_hook (fun addressed -> seen := addressed :: !seen);
  let origin : Board.post_origin =
    { turn_ref = None
    ; source = Some "fusion"
    ; fusion_run_id = Some "run-audience"
    ; fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "fusion-keeper"))
    }
  in
  let create () =
    Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:"run-audience"
      ~author:"fusion-keeper" ~content:"fusion result headline @first-reader"
      ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:1 ~origin ()
  in
  let created =
    match create () with
    | Ok (Board.Post_created creation) -> creation
    | Ok (Board.Post_already_present _) -> Alcotest.fail "the first creation was a replay"
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
  in
  Alcotest.(check (list string))
    "the first creation emits one signal, scoped to thread participants"
    [ "thread_participants" ]
    (List.map (fun (a : Board_dispatch.addressed_board_signal) ->
         audience_label a.Board_dispatch.audience) !seen);
  Alcotest.(check bool) "the signal carries the audience the post recorded" true
    (created.post.audience = Some created.audience);
  (match create () with
   | Ok (Board.Post_already_present _) -> ()
   | Ok (Board.Post_created _) -> Alcotest.fail "an exact replay created a second post"
   | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error));
  (match
     Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:"run-audience"
       ~author:"fusion-keeper" ~content:"fusion result headline @first-reader"
       ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:1
       ~origin:{ origin with fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "  fusion-keeper  ")) } ()
   with
   | Ok (Board.Post_already_present post) ->
     Alcotest.(check (option string))
       "canonicalized fusion_producer matches exact replay"
       (Some "fusion-keeper")
       (Option.bind post.origin (fun o ->
            Option.map Board.Agent_id.to_string o.Board.fusion_producer))
   | Ok (Board.Post_created _) -> Alcotest.fail "whitespace-padded producer replay created a second post"
   | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error));
  let pre_effect_board_error label = function
    | Ok _ -> Alcotest.failf "%s: expected a pre-effect refusal" label
    | Error failure ->
      Alcotest.(check bool) (label ^ ": refused before publication") true
        (Board.Post_publication_failure.effect_disposition failure =
         Failure_effect.Proven_pre_effect);
      Alcotest.(check bool) (label ^ ": no committed receipt") true
        (Option.is_none (Board.Post_publication_failure.committed failure));
      (match Board.Post_publication_failure.cause failure with
       | Board.Post_publication_failure.Board_error error -> error
       | Board.Post_publication_failure.Raised _ ->
         Alcotest.fail (label ^ ": " ^ Board.Post_publication_failure.to_string failure))
  in
  (match
     pre_effect_board_error "another producer cannot replay the existing run"
       (Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:"run-audience"
          ~author:"other-keeper" ~content:"fusion result headline @first-reader"
          ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:1
          ~origin:{ origin with fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "other-keeper")) } ())
   with
   | Board.Already_exists _ -> ()
   | error -> Alcotest.fail (Board.show_board_error error));
  (match
     pre_effect_board_error "producer must match the requesting author"
       (Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:"run-audience"
          ~author:"fusion-keeper" ~content:"fusion result headline @first-reader"
          ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:1
          ~origin:{ origin with fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "other-keeper")) } ())
   with
   | Board.Validation_error _ -> ()
   | error -> Alcotest.fail (Board.show_board_error error));
  List.iter
    (fun fusion_producer ->
      match
        pre_effect_board_error "invalid Fusion producer origin"
          (Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:"run-no-producer"
             ~author:"fusion-keeper" ~content:"fusion result headline @first-reader"
             ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:1
             ~origin:{ origin with fusion_run_id = Some "run-no-producer"; fusion_producer } ())
      with
      | Board.Validation_error _ -> ()
      | error -> Alcotest.fail (Board.show_board_error error))
    [ None ];
  Alcotest.(check int) "an exact replay emits nothing" 1 (List.length !seen)

let test_post_audience_survives_edit_and_restart () =
  let get = function
    | Ok post -> post
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  let targets (post : Board.post) =
    match post.audience with
    | Some (Board.Targets ids) -> List.map Board.Agent_id.to_string ids
    | _ -> Alcotest.fail "persisted target audience missing"
  in
  let created = get_created (Board_dispatch.create_post ~author:"audience-owner"
      ~content:"@first-reader private evidence" ~visibility:Board.Direct
      ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string created.id in
  Alcotest.(check (list string)) "creation retains audience" ["first-reader"]
    (targets created);
  let edited = get (Board_dispatch.update_post ~post_id ~editor:"audience-owner"
      ~content:"@first-reader revised evidence" ()) in
  Alcotest.(check (list string)) "edit preserves Direct readers" ["first-reader"]
    (targets edited);
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  let reloaded = get (Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id) in
  Alcotest.(check (list string)) "restart keeps exact edited audience" ["first-reader"]
    (targets reloaded);
  let wire = Board.post_to_yojson reloaded in
  let without_audience = match wire with
    | `Assoc fields -> `Assoc (List.remove_assoc "audience" fields)
    | _ -> Alcotest.fail "post wire must be an object"
  in
  (match Board.post_of_yojson without_audience with
   | Some post -> Alcotest.(check bool) "missing audience is not inferred from body" true
       (Option.is_none post.audience)
   | None -> Alcotest.fail "post without recorded audience was lost");
  List.iter (fun audience ->
    let invalid = match wire with
      | `Assoc fields -> `Assoc (("audience", audience) :: List.remove_assoc "audience" fields)
      | _ -> Alcotest.fail "post wire must be an object"
    in
    Alcotest.(check bool) "invalid audience cannot become valid read authority" true
      (Option.is_none (Board.post_of_yojson invalid)))
    [ `Assoc ["kind", `String "targets"; "targets", `List []]
    ; `Assoc ["kind", `String "targets"; "targets", `List [`String "bad/id"]]
    ; `Assoc ["kind", `String "broadcast"; "kind", `String "discoverable"]
    ; `Null ]
;;

let test_comment_audience_survives_restart () =
  let get = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  let targets (comment : Board.comment) =
    match comment.audience with
    | Some (Board.Targets ids) -> List.map Board.Agent_id.to_string ids
    | _ -> Alcotest.fail "persisted target audience missing"
  in
  let post = get_created (Board_dispatch.create_post ~author:"audience-owner"
      ~content:"thread root" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let addressed = get (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"commenter"
      ~content:"@first-reader private evidence" ()) in
  let plain = get (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"commenter"
      ~content:"thread follow-up" ()) in
  Alcotest.(check (list string)) "creation retains audience" ["first-reader"]
    (targets addressed);
  Alcotest.(check bool) "an unaddressed comment records thread participants" true
    (plain.audience = Some Board.Thread_participants);
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  let reloaded id =
    match List.find_opt (fun (c : Board.comment) ->
            String.equal (Board.Comment_id.to_string c.id) (Board.Comment_id.to_string id))
            (match Board_dispatch.read_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
             | Ok comments -> comments
             | Error _ -> Alcotest.fail "comments unreadable after restart") with
    | Some comment -> comment
    | None -> Alcotest.fail "comment lost across restart"
  in
  let restored = reloaded addressed.id in
  Alcotest.(check (list string)) "restart keeps exact audience" ["first-reader"]
    (targets restored);
  Alcotest.(check bool) "restart keeps the unaddressed audience" true
    ((reloaded plain.id).audience = Some Board.Thread_participants);
  let wire = Board.comment_to_yojson restored in
  let without_audience = match wire with
    | `Assoc fields -> `Assoc (List.remove_assoc "audience" fields)
    | _ -> Alcotest.fail "comment wire must be an object"
  in
  (match Board.comment_of_yojson without_audience with
   | Some comment -> Alcotest.(check bool) "missing audience is not inferred from content" true
       (Option.is_none comment.audience)
   | None -> Alcotest.fail "comment without recorded audience was lost");
  List.iter (fun audience ->
    let invalid = match wire with
      | `Assoc fields -> `Assoc (("audience", audience) :: List.remove_assoc "audience" fields)
      | _ -> Alcotest.fail "comment wire must be an object"
    in
    Alcotest.(check bool) "invalid audience cannot become valid read authority" true
      (Option.is_none (Board.comment_of_yojson invalid)))
    [ `Assoc ["kind", `String "targets"; "targets", `List []]
    ; `Assoc ["kind", `String "targets"; "targets", `List [`String "bad/id"]]
    ; `Assoc ["kind", `String "broadcast"; "kind", `String "discoverable"]
    ; `Null ]
;;

(** {1 SubBoard CRUD} *)

let test_sub_board_create_and_get () =
  (match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"alpha-board" ~name:"Alpha"
           ~description:"First sub-board" ~owner:"agent-1" () with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok sb ->
      Alcotest.(check string) "slug matches" "alpha-board" sb.Board.slug;
      Alcotest.(check string) "name matches" "Alpha" sb.name;
      Alcotest.(check string) "owner matches" "agent-1"
        (Board.Agent_id.to_string sb.owner);
      let id = Board.Sub_board_id.to_string sb.id in
      (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:id with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok fetched ->
           Alcotest.(check string) "fetched id" id (Board.Sub_board_id.to_string fetched.id)));
  (* lookup by slug *)
  (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"alpha-board" with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok fetched ->
       Alcotest.(check string) "slug lookup" "alpha-board" fetched.Board.slug)

let test_sub_board_list () =
  ignore (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"list-a" ~name:"A" ~description:""
            ~owner:"agent-1" ());
  ignore (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"list-b" ~name:"B" ~description:""
            ~owner:"agent-2" ());
  let all = (Result.get_ok (Board_dispatch.list_sub_boards ~reader:Masc_board_handlers.Board_access.Operator ())) in
  Alcotest.(check bool) "has sub-boards" true (List.length all >= 2)

let test_sub_board_slug_conflict () =
  ignore (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"conflict-slug" ~name:"First"
            ~description:"" ~owner:"agent-1" ());
  (match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"conflict-slug" ~name:"Second"
           ~description:"" ~owner:"agent-2" () with
  | Error Board.Already_exists _ -> ()  (* expected *)
  | Ok _ -> Alcotest.fail "expected Already_exists for duplicate slug"
  | Error e -> Alcotest.fail ("unexpected error: " ^ Board.show_board_error e))

let test_sub_board_delete () =
  (match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"delete-me" ~name:"Temp"
           ~description:"" ~owner:"agent-1" () with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok sb ->
      let id = Board.Sub_board_id.to_string sb.Board.id in
      (match Board_dispatch.delete_sub_board ~authorization:Board.Operator_sub_board_deletion ~sub_board_id:id with
       | Error e -> Alcotest.fail (Board.show_board_error e)
       | Ok (Board.Deletion_decision_pending detail | Board.Deletion_persistence_pending detail) -> Alcotest.fail detail
       | Ok Board.Durable_deletion ->
           (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:id with
            | Error (Board.Invalid_id _) -> ()  (* expected after delete *)
            | Ok _ -> Alcotest.fail "expected not found after delete"
            | Error e -> Alcotest.fail (Board.show_board_error e))))

let sub_board_slugs_from_disk () =
  let path = Board.sub_boards_path (Board.global ()) in
  if not (Fs_compat.file_exists path) then []
  else
    Fs_compat.load_jsonl path
    |> List.filter_map (fun json ->
           match Yojson.Safe.Util.member "slug" json with
           | `String slug -> Some slug
           | _ -> None)

let test_sub_board_create_delete_persisted_snapshot () =
  let created =
    Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"persisted-team" ~name:"Persisted"
      ~description:"" ~owner:"agent-1" ()
  in
  let id =
    match created with
    | Error e -> Alcotest.fail (Board.show_board_error e)
    | Ok sb -> Board.Sub_board_id.to_string sb.Board.id
  in
  Alcotest.(check bool) "created slug persisted" true
    (List.exists (String.equal "persisted-team") (sub_board_slugs_from_disk ()));
  (match Board_dispatch.delete_sub_board ~authorization:Board.Operator_sub_board_deletion ~sub_board_id:id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok (Board.Deletion_decision_pending detail | Board.Deletion_persistence_pending detail) -> Alcotest.fail detail
       | Ok Board.Durable_deletion -> ());
  Alcotest.(check bool) "deleted slug removed from persisted snapshot" false
    (List.exists (String.equal "persisted-team") (sub_board_slugs_from_disk ()))

let test_sub_board_access_default_open () =
  (match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"open-board" ~name:"Open"
           ~description:"" ~owner:"agent-1" () with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok sb ->
      Alcotest.(check bool) "default access is Open"
        true (sb.Board.access = Board.Open))

let test_sub_board_members_include_owner () =
  (match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"member-board" ~name:"Members"
           ~description:"" ~owner:"agent-owner"
           ~members:[" member-a "; "agent-owner"; "member-a"]
           ~access:Board.Members_only () with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok sb ->
       let members = List.map Board.Agent_id.to_string sb.Board.members in
       Alcotest.(check (list string)) "owner first, members deduped"
         ["agent-owner"; "member-a"] members)

let test_sub_board_members_only_post_policy () =
  ignore
    (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"policy-team" ~name:"Policy"
       ~description:"" ~owner:"agent-owner" ~members:["agent-member"]
       ~access:Board.Members_only ());
  (match
     Board_dispatch.create_post ~author:"agent-outsider" ~content:"nope"
       ~post_kind:Board.Human_post ~hearth:"policy-team" ()
   with
   | Error failure when
       (match Board.Post_publication_failure.cause failure with
        | Board.Post_publication_failure.Board_error (Board.Validation_error _) -> true
        | Board.Post_publication_failure.Board_error _
        | Board.Post_publication_failure.Raised _ -> false) -> ()
   | Error e -> Alcotest.fail ("unexpected error: " ^ Board.Post_publication_failure.to_string e)
   | Ok _ -> Alcotest.fail "expected members-only sub-board to reject outsider");
  (match
     Board_dispatch.create_post ~author:"agent-member" ~content:"allowed"
       ~post_kind:Board.Human_post ~hearth:" POLICY-TEAM " ()
   with
   | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
   | Ok _ -> ());
  (match
     Board_dispatch.create_post ~author:"agent-owner" ~content:"owner allowed"
       ~post_kind:Board.Human_post ~hearth:"policy-team" ()
   with
   | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
   | Ok _ -> ())

let test_sub_board_owner_only_post_policy () =
  ignore
    (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"owner-space" ~name:"Owner"
       ~description:"" ~owner:"agent-owner" ~members:["agent-member"]
       ~access:Board.Owner_only ());
  (match
     Board_dispatch.create_post ~author:"agent-member" ~content:"member denied"
       ~post_kind:Board.Human_post ~hearth:"owner-space" ()
   with
   | Error failure when
       (match Board.Post_publication_failure.cause failure with
        | Board.Post_publication_failure.Board_error (Board.Validation_error _) -> true
        | Board.Post_publication_failure.Board_error _
        | Board.Post_publication_failure.Raised _ -> false) -> ()
   | Error e -> Alcotest.fail ("unexpected error: " ^ Board.Post_publication_failure.to_string e)
   | Ok _ -> Alcotest.fail "expected owner-only sub-board to reject member");
  (match
     Board_dispatch.create_post ~author:"agent-owner" ~content:"owner allowed"
       ~post_kind:Board.Human_post ~hearth:"owner-space" ()
   with
   | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
   | Ok _ -> ())

(* Issue #16024 / task-314: PR #13490 enforced sub-board policy for
   [create_post] but the matching gate in [add_comment] was missing,
   so a non-member could comment on a Members_only sub-board through
   any post that already lived in that sub-board.  These tests pin the
   contract: comment policy mirrors post policy on the parent post's
   hearth. *)

let post_in_sub_board ~author ~slug ~content =
  match
    Board_dispatch.create_post ~author ~content
      ~post_kind:Board.Human_post ~hearth:slug ()
  with
  | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  | Ok post -> Board.Post_id.to_string post.id

let test_sub_board_members_only_comment_policy () =
  ignore
    (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"comment-policy-team"
       ~name:"CommentPolicy" ~description:"" ~owner:"agent-owner"
       ~members:["agent-member"] ~access:Board.Members_only ());
  let post_id =
    post_in_sub_board ~author:"agent-owner"
      ~slug:"comment-policy-team" ~content:"seed post"
  in
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"agent-outsider"
       ~content:"outsider reply" ()
   with
   | Error (Board.Validation_error _) -> ()
   | Error e ->
     Alcotest.fail ("unexpected error: " ^ Board.show_board_error e)
   | Ok _ ->
     Alcotest.fail
       "expected members-only sub-board to reject outsider comment");
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"agent-member"
       ~content:"member reply" ()
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ());
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"agent-owner"
       ~content:"owner reply" ()
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ())

let test_sub_board_owner_only_comment_policy () =
  ignore
    (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"comment-owner-space"
       ~name:"CommentOwner" ~description:"" ~owner:"agent-owner"
       ~members:["agent-member"] ~access:Board.Owner_only ());
  let post_id =
    post_in_sub_board ~author:"agent-owner"
      ~slug:"comment-owner-space" ~content:"seed"
  in
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"agent-member"
       ~content:"member reply" ()
   with
   | Error (Board.Validation_error _) -> ()
   | Error e ->
     Alcotest.fail ("unexpected error: " ^ Board.show_board_error e)
   | Ok _ ->
     Alcotest.fail
       "expected owner-only sub-board to reject member comment");
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"agent-owner"
       ~content:"owner reply" ()
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ())

let test_sub_board_open_comment_policy_allows_anyone () =
  ignore
    (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"comment-open"
       ~name:"CommentOpen" ~description:"" ~owner:"agent-owner"
       ~access:Board.Open ());
  let post_id =
    post_in_sub_board ~author:"agent-owner"
      ~slug:"comment-open" ~content:"seed"
  in
  (match
     Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"agent-random"
       ~content:"random reply" ()
   with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok _ -> ())

let test_sub_board_update () =
  let id =
    match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"update-target" ~name:"Before"
             ~description:"old desc" ~owner:"agent-owner" ~access:Board.Open () with
    | Error e -> Alcotest.fail (Board.show_board_error e)
    | Ok sb -> Board.Sub_board_id.to_string sb.Board.id
  in
  (match Board_dispatch.update_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:id ~name:"After"
           ~description:(Board.Set_description "new desc") ~access:Board.Members_only ~members:["agent-a"] () with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok sb ->
       Alcotest.(check string) "updated name" "After" sb.Board.name;
       Alcotest.(check string) "updated description" "new desc" sb.description;
       Alcotest.(check bool) "updated access" true (sb.access = Board.Members_only);
       let members = List.map Board.Agent_id.to_string sb.members in
       Alcotest.(check (list string)) "updated members include owner" ["agent-owner"; "agent-a"] members);
  (* lookup still works after update *)
  (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok sb ->
       Alcotest.(check string) "persisted name" "After" sb.Board.name)

let test_sub_board_delete_clears_orphan_hearth () =
  let sb_id =
    match Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"orphan-hearth" ~name:"Orphan"
             ~description:"" ~owner:"agent-owner" () with
    | Error e -> Alcotest.fail (Board.show_board_error e)
    | Ok sb -> Board.Sub_board_id.to_string sb.Board.id
  in
  let post_result =
    Board_dispatch.create_post ~author:"agent-owner" ~content:"post in orphan"
      ~title:"Orphan post" ~hearth:"orphan-hearth" ~post_kind:Board.Human_post ()
  in
  let post_id =
    match post_result with
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
    | Ok post -> Board.Post_id.to_string post.id
  in
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok post ->
       Alcotest.(check (option string)) "post has hearth before delete"
         (Some "orphan-hearth") post.Board.hearth);
  (match Board_dispatch.delete_sub_board ~authorization:Board.Operator_sub_board_deletion ~sub_board_id:sb_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok (Board.Deletion_decision_pending detail | Board.Deletion_persistence_pending detail) -> Alcotest.fail detail
       | Ok Board.Durable_deletion -> ());
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok post ->
       Alcotest.(check (option string)) "post hearth cleared after sub-board delete"
         None post.Board.hearth);
  Board_dispatch.flush ();
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok post ->
       Alcotest.(check (option string)) "cleared hearth survives restart" None
         post.Board.hearth)

let test_sub_board_post_count_projection () =
  ignore
    (Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"counted" ~name:"Counted"
       ~description:"" ~owner:"agent-owner" ());
  ignore
    (Board_dispatch.create_post ~author:"agent-a" ~content:"one"
       ~post_kind:Board.Human_post ~hearth:"counted" ());
  ignore
    (Board_dispatch.create_post ~author:"agent-b" ~content:"two"
       ~post_kind:Board.Human_post ~hearth:"COUNTED" ());
  ignore
    (Board_dispatch.create_post ~author:"agent-c" ~content:"other"
       ~post_kind:Board.Human_post ~hearth:"other" ());
  (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"counted" with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok sb -> Alcotest.(check int) "derived post_count" 2 sb.Board.post_count);
  let listed =
    (Result.get_ok (Board_dispatch.list_sub_boards ~reader:Masc_board_handlers.Board_access.Operator ()))
    |> List.find_opt (fun sb -> String.equal sb.Board.slug "counted")
  in
  match listed with
  | None -> Alcotest.fail "counted sub-board missing from list"
  | Some sb -> Alcotest.(check int) "listed post_count" 2 sb.Board.post_count

(** {1 Test Runner} *)

(* #50878: the process environment names one workspace and the caller asks for
   another. The store must open on the caller's, and the environment's Board
   files must stay unread and untouched. *)
let test_initialization_opens_requested_workspace_not_environment () =
  let operator = Masc_board_handlers.Board_access.Operator in
  let environment_store = Board_dispatch.backend () in
  let environment_root = Board.workspace_masc_dir environment_store in
  let environment_post =
    match Board_dispatch.create_post ~author:"agent-a"
            ~content:"post in the environment workspace"
            ~post_kind:Board.Human_post () with
    | Ok post -> Board.Post_id.to_string post.id
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  Board.flush_dirty environment_store;
  let environment_files () =
    Sys.readdir environment_root |> Array.to_list |> List.sort String.compare
    |> List.map (fun name ->
      let stat = Unix.stat (Filename.concat environment_root name) in
      Printf.sprintf "%s size=%d mtime=%.6f" name stat.Unix.st_size stat.Unix.st_mtime)
  in
  let before = environment_files () in
  Alcotest.(check bool) "environment workspace holds its post on disk" true
    (Sys.file_exists (Board.persist_path environment_store));
  Board_dispatch.reset_for_test ();
  Board.reset_global_for_test ();
  let requested_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-board-dispatch-requested-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p requested_base;
  let requested_root = Fs_compat.realpath_lenient
      (Common.masc_dir_from_base_path ~base_path:requested_base) in
  (match Board_dispatch.init_jsonl ~base_path:requested_base
           ~recipient_lookup:every_name_declared () with
   | Ok () -> ()
   | Error (Board_dispatch.Workspace_mismatch { active_workspace_masc_dir; _ }) ->
     Alcotest.failf "init opened the environment workspace %s" active_workspace_masc_dir
   | Error (Board_dispatch.Workspace_binding_refused rejection) ->
     Alcotest.fail (Board_workspace_binding.rejection_to_string rejection));
  Alcotest.(check string) "backend store belongs to the requested workspace"
    requested_root (Board.workspace_masc_dir (Board_dispatch.backend ()));
  Alcotest.(check bool) "process store is the backend store" true
    (Board.global () == Board_dispatch.backend ());
  (match Board_dispatch.get_post ~reader:operator ~post_id:environment_post with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "environment workspace post was loaded");
  let requested_post =
    match Board_dispatch.create_post ~author:"agent-b"
            ~content:"post in the requested workspace"
            ~post_kind:Board.Human_post () with
    | Ok post -> Board.Post_id.to_string post.id
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  Board.flush_dirty (Board_dispatch.backend ());
  let persisted_ids path =
    Fs_compat.load_jsonl path |> List.filter_map (Safe_ops.json_string_opt "id") in
  Alcotest.(check (list string)) "requested workspace file holds only its own post"
    [ requested_post ]
    (persisted_ids (Filename.concat requested_root "board_posts.jsonl"));
  Alcotest.(check (list string)) "environment workspace files are untouched"
    before (environment_files ())

let test_initialization_preserves_captured_workspace_and_lookup () =
  let absent_base = fresh_test_dir () in
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ())
    (fun () ->
      Masc_test_deps.with_workspace absent_base @@ fun () ->
      try
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        (try
           Eio.Switch.run (fun init_sw ->
             Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
               ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
               ~sw:init_sw (fun () ->
                 Board.reset_global_for_test ();
                 Board_dispatch.reset_for_test ();
                 let expected_root = Fs_compat.realpath_lenient
                     (Common.masc_dir_from_base_path ~base_path:absent_base) in
                 let original_cwd = Sys.getcwd () in
                 let relative_root = Filename.basename absent_base in
                 Fun.protect ~finally:(fun () -> Unix.chdir original_cwd) (fun () ->
                   Unix.chdir (Filename.dirname absent_base);
                   Alcotest.(check bool) "fresh initialization request is relative" true
                     (Filename.is_relative relative_root);
                   Alcotest.(check bool) "relative initialization target is absent at init" false
                     (Sys.file_exists relative_root);
                   (match Board_dispatch.init_jsonl ~base_path:relative_root
                       ~recipient_lookup:every_name_declared () with
                    | Error (Board_dispatch.Workspace_binding_refused
                        (Board_workspace_binding.Base_path_missing _)) -> ()
                    | Error (Board_dispatch.Workspace_mismatch _
                        | Board_dispatch.Workspace_binding_refused _) | Ok () ->
                      Alcotest.fail "absent BasePath must be refused before initialization");
                   Alcotest.(check string) "missing root installs no backend" "uninitialized"
                     (Board_dispatch.backend_name ());
                   Alcotest.(check bool) "missing root starts no flusher" false
                     (Board_dispatch.flusher_started_for_test ());
                   Alcotest.(check bool) "missing root refusal creates nothing" false
                     (Sys.file_exists absent_base);
                   Fs_compat.mkdir_p absent_base;
                   Result.get_ok (Board_dispatch.init_jsonl ~base_path:relative_root
                     ~recipient_lookup:every_name_declared ()));
                 Alcotest.(check string) "absent relative init captures the absolute workspace"
                   expected_root (Board.workspace_masc_dir (Board.global ()));
                 Alcotest.(check bool) "isolated initialization starts its scoped flusher" true
                   (Board_dispatch.flusher_started_for_test ());
                 Eio.Switch.fail init_sw Exit))
         with Exit -> ());
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
          ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
          (fun () ->
            (match Board_dispatch.init_jsonl ~base_path:""
                ~recipient_lookup:every_name_declared () with
             | _ -> Alcotest.fail "empty initialization workspace must raise Invalid_argument"
             | exception Invalid_argument _ -> ());
            let base_a = fresh_test_base_path () in
            Fs_compat.mkdir_p base_a;
            Board.reset_global_for_test ();
            Board_dispatch.reset_for_test ();
            let retained = Board.global () in
            let root_a = (Board.workspace_masc_dir retained) in
            let base_b = fresh_test_base_path () in
            Fs_compat.mkdir_p base_b;
            let root_b = Fs_compat.realpath_lenient
              (Common.masc_dir_from_base_path ~base_path:base_b) in
            let rejected_calls = ref 0 in
            let rejected_lookup = Recipient_lookup.make (fun _ ->
              incr rejected_calls; Error "replacement lookup must not run") in
            let check_mismatch label = function
              | Error (Board_dispatch.Workspace_mismatch
                  {active_workspace_masc_dir; requested_workspace_masc_dir}) ->
                Alcotest.(check string) (label ^ ": active") root_a active_workspace_masc_dir;
                Alcotest.(check string) (label ^ ": requested") root_b requested_workspace_masc_dir
              | Error (Board_dispatch.Workspace_binding_refused rejection) ->
                Alcotest.fail (Board_workspace_binding.rejection_to_string rejection)
              | Ok () -> Alcotest.fail (label ^ ": expected typed workspace mismatch")
            in
            check_mismatch "early global A refuses init B"
              (Board_dispatch.init_jsonl ~base_path:base_b
                ~recipient_lookup:rejected_lookup ());
            Alcotest.(check string) "failed init has no active backend" "uninitialized"
              (Board_dispatch.backend_name ());
            Alcotest.(check bool) "failed init has no flusher" false
              (Board_dispatch.flusher_started_for_test ());
            Alcotest.(check bool) "failed init retains actual store" true
              (retained == Board.global ());
            Alcotest.(check bool) "failed init creates no target directory" false
              (Sys.file_exists root_b);
            let active = Board_dispatch.backend () in
            Alcotest.(check bool) "read-started backend retains A" true (active == retained);
            check_mismatch "read-started A refuses init B before lookup installation"
              (Board_dispatch.init_jsonl ~base_path:base_b
                ~recipient_lookup:rejected_lookup ());
            Alcotest.(check bool) "read-started mismatch retains actual store" true
              (retained == Board.global ());
            let accepted_calls = ref 0 in
            let original_lookup = Recipient_lookup.make (fun candidate ->
              incr accepted_calls;
              Ok (Result.to_option (Board.Agent_id.parse
                (Recipient_lookup.Candidate.to_string candidate)))) in
            let original_cwd = Sys.getcwd () in
            let relative_root_a = Common.masc_dir_from_base_path
                ~base_path:(Filename.basename base_a) in
            Fun.protect ~finally:(fun () -> Unix.chdir original_cwd) (fun () ->
              Unix.chdir (Filename.dirname base_a);
              Alcotest.(check bool) "initialization request is relative" true
                (Filename.is_relative relative_root_a);
              Result.get_ok (Board_dispatch.init_jsonl ~base_path:(Filename.basename base_a)
                ~recipient_lookup:original_lookup ()));
            check_mismatch "active A refuses init B"
              (Board_dispatch.init_jsonl ~base_path:base_b
                ~recipient_lookup:rejected_lookup ());
            Result.get_ok (Board_dispatch.init_jsonl ~base_path:base_a
              ~recipient_lookup:rejected_lookup ());
            let post = get_created (Board_dispatch.create_post ~author:"writer"
              ~content:"@alice retains the first lookup" ~post_kind:Board.Human_post ()) in
            Alcotest.(check bool) "real addressed producer consults original lookup" true
              (!accepted_calls > 0);
            (match post.audience with
             | Some (Board.Targets recipients) ->
               Alcotest.(check (list string)) "producer records the original lookup's recipient"
                 ["alice"] (List.map Board.Agent_id.to_string recipients)
             | _ -> Alcotest.fail "addressed producer must record Alice as its target");
            Alcotest.(check int) "mismatch and idempotence never install replacement lookup"
              0 !rejected_calls;
            Alcotest.(check bool) "producer under EnvB writes captured A" true
              (Sys.file_exists (Board.persist_path retained));
            Alcotest.(check bool) "producer leaves B untouched" false (Sys.file_exists root_b);
            Alcotest.(check string) "ambient Env is still B" base_b (Env_config_core.base_path ());
            Alcotest.(check bool) "accepted post remains in retained store" true
              (Result.is_ok (Board.read_post retained ~post_id:(Board.Post_id.to_string post.id)));
            Eio.Switch.fail sw Exit)
      with Exit -> ())

let test_initialization_refuses_foreign_workspace_alias ~lookup_installed () =
  let base_a = fresh_test_dir () in
  let alias_path = ref None in
  let base_alias_path = ref None in
  Fun.protect
    ~finally:(fun () ->
      Option.iter Unix.unlink !alias_path;
      Option.iter Unix.unlink !base_alias_path;
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ())
    (fun () ->
      Masc_test_deps.with_workspace base_a @@ fun () ->
      try
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
          ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
          (fun () ->
            Fs_compat.mkdir_p base_a;
            Board.reset_global_for_test ();
            Board_dispatch.reset_for_test ();
            let retained = Board.global () in
            let root_a = (Board.workspace_masc_dir retained) in
            Fs_compat.mkdir_p root_a;
            ignore (Board_dispatch.backend ());
            if lookup_installed then
              Result.get_ok (Board_dispatch.init_jsonl ~base_path:base_a
                ~recipient_lookup:every_name_declared ());
            let flusher_before = Board_dispatch.flusher_started_for_test () in
            let base_b = fresh_test_base_path () in
            Fs_compat.mkdir_p base_b;
            let root_b = Common.masc_dir_from_base_path ~base_path:base_b in
            Unix.symlink root_a root_b;
            alias_path := Some root_b;
            let foreign_calls = ref 0 in
            let foreign_lookup = Recipient_lookup.make (fun _ ->
              incr foreign_calls;
              Ok (Result.to_option (Board.Agent_id.parse "foreign-keeper"))) in
            let initialization = Board_dispatch.init_jsonl ~base_path:base_b
                ~recipient_lookup:foreign_lookup () in
            let addressed = Board_dispatch.create_post ~author:"writer"
                ~content:"@alice must stay in the captured workspace"
                ~post_kind:Board.Human_post () in
            Alcotest.(check int) "foreign lookup is never installed or invoked"
              0 !foreign_calls;
            Alcotest.(check bool) "foreign workspace alias is refused"
              true (Result.is_error initialization);
            Alcotest.(check bool) "refusal retains the original store"
              true (retained == Board.global ());
            Alcotest.(check bool) "refusal retains the scoped flusher"
              flusher_before (Board_dispatch.flusher_started_for_test ());
            if lookup_installed then
              (match (get_created addressed).audience with
               | Some (Board.Targets recipients) ->
                 Alcotest.(check (list string)) "original lookup still resolves Alice"
                   ["alice"] (List.map Board.Agent_id.to_string recipients)
               | _ -> Alcotest.fail "original lookup must remain installed")
            else (
              (match addressed with
               | Error failure ->
                 (match Board.Post_publication_failure.cause failure with
                  | Board.Post_publication_failure.Board_error
                      (Board.Recipient_lookup_failed _) -> ()
                  | Board.Post_publication_failure.Board_error error ->
                    Alcotest.fail (Board.show_board_error error)
                  | Board.Post_publication_failure.Raised exception_ ->
                    Alcotest.fail (Printexc.to_string exception_))
               | Ok _ -> Alcotest.fail "an uninstalled lookup must stay unavailable");
              Result.get_ok (Board_dispatch.init_jsonl ~base_path:base_a
                ~recipient_lookup:every_name_declared ());
              ignore (get_created (Board_dispatch.create_post ~author:"writer"
                ~content:"@alice after the original workspace initializes"
                ~post_kind:Board.Human_post ())));
            Alcotest.(check string) "ambient B never rekeys the store"
              base_b (Env_config_core.base_path ());
            Alcotest.(check bool) "A remains the retained workspace"
              true (String.equal root_a (Fs_compat.realpath_lenient
                (Common.masc_dir_from_base_path ~base_path:base_a)));
            let base_alias = base_a ^ ".root-alias" in
            Unix.symlink base_a base_alias;
            base_alias_path := Some base_alias;
            Result.get_ok (Board_dispatch.init_jsonl ~base_path:base_alias
              ~recipient_lookup:foreign_lookup ());
            Alcotest.(check int) "BasePath alias preserves the first installed lookup"
              0 !foreign_calls;
            Eio.Switch.fail sw Exit)
      with Exit -> ())

let test_direct_reads_and_aggregates () =
  let owner = "direct-owner" in
  let stranger = Masc_board_handlers.Board_access.named "stranger" in
  let target = Masc_board_handlers.Board_access.named "direct-target" in
  let public = get_created (Board_dispatch.create_post ~author:owner
      ~content:"public metric" ~visibility:Board.Public ~hearth:"shared"
      ~post_kind:Board.Human_post ()) in
  let private_post = get_created (Board_dispatch.create_post ~author:owner
      ~content:"@direct-target private metric" ~visibility:Board.Direct ~hearth:"shared"
      ~post_kind:Board.Human_post ()) in
  let public_id = Board.Post_id.to_string public.id in
  let private_id = Board.Post_id.to_string private_post.id in
  let comment = Result.get_ok (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:private_id
      ~author:owner ~content:"private reply" ()) in
  List.iter (fun reader ->
    Alcotest.(check bool) "Direct lookup is absent" true
      (match Board_dispatch.get_post ~reader ~post_id:private_id with
       | Error (Board.Post_not_found _) -> true | Ok _ | Error _ -> false);
    Alcotest.(check (list string)) "hidden newest posts do not consume the page" [public_id]
      (Board_dispatch.list_posts ~reader ~sort_by:Board_dispatch.Recent ~limit:1 ()
       |> List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id));
    Alcotest.(check int) "search hides Direct" 1
      (List.length (Board_dispatch.search ~reader ~query:"metric" ~limit:10));
    Alcotest.(check int) "comments hide their private parent" 0
      (List.length (Board_dispatch.list_comments ~reader ()));
    Alcotest.(check int) "hearth count excludes private posts" 1
      (List.assoc "shared" (Board_dispatch.list_hearths ~reader ())))
    [stranger; Masc_board_handlers.Board_access.Anonymous];
  List.iter (fun reader ->
    Alcotest.(check bool) "Direct author, target and operator may read" true
      (Result.is_ok (Board_dispatch.get_post ~reader ~post_id:private_id)))
    [Masc_board_handlers.Board_access.named owner; target; Masc_board_handlers.Board_access.Operator];
  Alcotest.(check bool) "internal observation remains available" true
    (Result.is_ok (Board_dispatch.read_post_unchecked ~post_id:private_id));
  ignore (Result.get_ok (Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator ~voter:"peer" ~post_id:public_id ~direction:Board.Up));
  ignore (Result.get_ok (Board_dispatch.vote_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:"peer"
    ~comment_id:(Board.Comment_id.to_string comment.id) ~direction:Board.Up));
  Alcotest.(check int) "operator sees both earned votes" 2
    (Board_dispatch.get_agent_karma ~reader:Masc_board_handlers.Board_access.Operator ~agent_name:owner);
  let store = Board_dispatch.backend () in
  let cached = store.Board.karma_cache in
  Alcotest.(check int) "non-reader cannot infer private comment karma" 1
    (Board_dispatch.get_agent_karma ~reader:stranger ~agent_name:owner);
  Alcotest.(check bool) "reader projection reuses the shared karma index" true
    (cached == store.Board.karma_cache);
  Alcotest.(check int) "target sees both votes" 2
    (Board_dispatch.get_agent_karma ~reader:target ~agent_name:owner);
  let reactions = match Board_dispatch.list_reactions_batch ~reader:stranger
    ~targets:[Board.Reaction_post, private_id; Board.Reaction_post, public_id] () with
    | Ok rows -> rows
    | Error error -> Alcotest.fail (Board.show_board_error error) in
  Alcotest.(check bool) "reaction batch contains no private target" false
    (List.exists (fun ((_, id), _) -> String.equal id private_id) reactions);
  (match Board_dispatch.update_post ~post_id:private_id ~editor:owner
     ~content:"@other-target private metric" () with
   | Error (Board.Validation_error _) -> ()
   | Ok _ | Error _ -> Alcotest.fail "Direct edit changed the recorded readers");
  (match Board_dispatch.update_post ~post_id:private_id ~editor:owner
     ~content:private_post.body ~new_author:"other-author" () with
   | Error (Board.Validation_error _) -> ()
   | Ok _ | Error _ -> Alcotest.fail "Direct edit transferred readership through authorship")
;;

let test_workspace_member_direct_readership () =
  let author = Result.get_ok (Board.Agent_id.of_string "human:owner") in
  let addressed = Result.get_ok (Board.Agent_id.of_string "human:other") in
  let keeper = Result.get_ok (Board.Agent_id.of_string "kp-7f3a") in
  let member ~actor ~keepers =
    Masc_board_handlers.Board_access.Workspace_member { actor_id = actor; owned_keeper_ids = keepers }
  in
  let reads ~reader ~audience =
    Masc_board_handlers.Board_access.can_read_fields ~reader ~author
      ~visibility:Board.Direct ~audience
  in
  let to_member = Some (Board_types.Targets [ addressed ]) in
  let to_keeper = Some (Board_types.Targets [ keeper ]) in
  Alcotest.(check bool) "the author reads their own Direct post" true
    (reads ~reader:(member ~actor:"human:owner" ~keepers:[]) ~audience:to_member);
  Alcotest.(check bool) "an addressed member reads it" true
    (reads ~reader:(member ~actor:"human:other" ~keepers:[]) ~audience:to_member);
  Alcotest.(check bool) "an owner reads what was delivered to their Keeper" true
    (reads ~reader:(member ~actor:"human:third" ~keepers:[ "kp-7f3a" ]) ~audience:to_keeper);
  Alcotest.(check bool) "a workspace Admin gets no extra reach" false
    (reads ~reader:(member ~actor:"human:admin" ~keepers:[ "kp-other" ]) ~audience:to_keeper);
  Alcotest.(check bool) "an unaddressed member reads nothing" false
    (reads ~reader:(member ~actor:"human:other" ~keepers:[]) ~audience:to_keeper);
  Alcotest.(check bool) "a member is not the operator" false
    (Masc_board_handlers.Board_access.is_operator (member ~actor:"human:owner" ~keepers:[]));
  Alcotest.(check bool) "the keeper set is order independent" true
    (String.equal
       (Masc_board_handlers.Board_access.cache_key (member ~actor:"human:a" ~keepers:[ "k1"; "k2" ]))
       (Masc_board_handlers.Board_access.cache_key (member ~actor:"human:a" ~keepers:[ "k2"; "k1" ])));
  Alcotest.(check bool) "two members never share a cache entry" false
    (String.equal
       (Masc_board_handlers.Board_access.cache_key (member ~actor:"human:a" ~keepers:[]))
       (Masc_board_handlers.Board_access.cache_key (member ~actor:"human:b" ~keepers:[])))
;;

let () =
  Alcotest.run "Board_dispatch" [
    "Direct access",
    [ Alcotest.test_case "reads, pages and aggregates share readership" `Quick
        (with_eio test_direct_reads_and_aggregates)
    ; Alcotest.test_case "a workspace member reads by authorship, address or owned Keeper" `Quick
        test_workspace_member_direct_readership
    ];
    "backend", [
      Alcotest.test_case "initialization opens the requested workspace, not the environment's" `Quick
        (with_eio test_initialization_opens_requested_workspace_not_environment);
      Alcotest.test_case "initialization preserves captured workspace and lookup" `Quick
        test_initialization_preserves_captured_workspace_and_lookup;
      Alcotest.test_case "read-started initialization refuses foreign workspace alias" `Quick
        (test_initialization_refuses_foreign_workspace_alias ~lookup_installed:false);
      Alcotest.test_case "active initialization refuses foreign workspace alias" `Quick
        (test_initialization_refuses_foreign_workspace_alias ~lookup_installed:true);
      Alcotest.test_case "default backend" `Quick (with_eio test_default_backend);
      Alcotest.test_case "returns jsonl" `Quick (with_eio test_backend_returns_jsonl);
      Alcotest.test_case "writes to acknowledged foreign targets" `Quick
        (with_eio test_acknowledged_foreign_targets);
      Alcotest.test_case "rejected reply preserves ephemeral attachment" `Quick
        (with_eio test_rejected_reply_keeps_ephemeral_attachment);
    ];
    "posts", [
      Alcotest.test_case "edit emits only changed content" `Quick (with_eio test_edit_emits_exact_signal_only_for_changed_content);
      Alcotest.test_case "edit rejects invalid audience" `Quick (with_eio test_edit_rejects_invalid_audience_before_mutation);
      Alcotest.test_case "failed edit persistence emits no signal" `Quick (with_eio test_edit_persistence_failure_emits_no_signal);
      Alcotest.test_case "create and get" `Quick (with_eio test_create_and_get_post);
      Alcotest.test_case "content clock survives activity and reload" `Quick
        (with_eio test_content_update_time_survives_activity_and_reload);
      Alcotest.test_case "each post write announces its change" `Quick
        (with_eio test_each_post_write_announces_its_change);
      Alcotest.test_case "a refused post write announces nothing" `Quick
        (with_eio test_a_refused_post_write_announces_nothing);
      Alcotest.test_case "update by owner persists" `Quick
        (with_eio test_update_post_by_owner);
      Alcotest.test_case "update rejects non-owner" `Quick
        (with_eio test_update_post_rejects_non_owner);
      Alcotest.test_case "update transfers author by owner" `Quick
        (with_eio test_update_post_transfers_author_by_owner);
      Alcotest.test_case "update rejects non-owner transfer" `Quick
        (with_eio test_update_post_rejects_non_owner_transfer);
      Alcotest.test_case "update rejects invalid new_author" `Quick
        (with_eio test_update_post_rejects_invalid_new_author);
      Alcotest.test_case "update missing id" `Quick
        (with_eio test_update_post_missing_id);
      Alcotest.test_case "update rejects empty content" `Quick
        (with_eio test_update_post_rejects_empty_content);
      Alcotest.test_case "update with explicit title and body" `Quick
        (with_eio test_update_post_with_explicit_title_and_body);
      Alcotest.test_case "update preserves metadata and body" `Quick
        (with_eio test_update_post_preserves_meta_and_body);
      Alcotest.test_case "keeper hook failure does not abort create" `Quick
        (with_eio test_keeper_signal_hook_failure_does_not_abort_create_post);
      Alcotest.test_case "keeper hook cancellation propagates" `Quick
        (with_eio test_keeper_signal_hook_cancellation_propagates);
      Alcotest.test_case "identical content creates two posts" `Quick
        (with_eio test_identical_content_creates_two_posts);
      Alcotest.test_case "create append failure returns error without fanout" `Quick
        (with_eio test_create_post_persistence_failure_returns_error_without_fanout);
      Alcotest.test_case "structured roundtrip" `Quick (with_eio test_structured_post_roundtrip);
      Alcotest.test_case "Direct comments retain parent readership" `Quick
        (with_eio test_direct_comments_cannot_expand_readership);
      Alcotest.test_case "SSE post_created includes post_kind" `Quick
        (with_eio test_board_sse_post_created_includes_post_kind);
      Alcotest.test_case "a raising SSE hook keeps the edit and its signal" `Quick
        (with_eio test_board_sse_hook_failure_keeps_the_edit_and_its_signal);
      Alcotest.test_case "list" `Quick (with_eio test_list_posts);
      Alcotest.test_case "negative list limit" `Quick
        (with_eio test_list_posts_negative_limit_returns_empty);
      Alcotest.test_case "sort orders" `Quick (with_eio test_list_posts_with_sort);
      Alcotest.test_case
        "first observation starts at current head"
        `Quick
        (with_eio test_first_board_observation_starts_at_current_head);
      Alcotest.test_case
        "dashboard projection does not produce attention candidate"
        `Quick
        (with_eio test_dashboard_projection_does_not_produce_attention_candidate);
      Alcotest.test_case "recent bypasses hot cutoff" `Quick
        (with_eio test_recent_sort_bypasses_hot_cutoff);
      Alcotest.test_case "filters" `Quick (with_eio test_list_posts_with_filters);
      Alcotest.test_case "comment author filter" `Quick
        (with_eio test_list_posts_matches_comment_author);
      Alcotest.test_case "literal wildcard filter" `Quick
        (with_eio test_author_filter_treats_wildcards_literally);
      Alcotest.test_case "author match precedes recent result limit" `Quick
        (with_eio test_recent_author_match_applies_before_limit);
      Alcotest.test_case "text query matches each field" `Quick
        (with_eio test_list_posts_text_query_matches_each_field);
      Alcotest.test_case "text query reads past the Hot window" `Quick
        (with_eio test_list_posts_text_query_reads_past_the_hot_window);
      Alcotest.test_case "text query keeps readers and ignores blank text" `Quick
        (with_eio test_list_posts_text_query_keeps_readers_and_ignores_blank_text);
      Alcotest.test_case "post without kind is rejected" `Quick
        (with_eio test_post_without_kind_is_rejected);
    ];
    "comments", [
      Alcotest.test_case "add and get" `Quick (with_eio test_add_and_get_comments);
      Alcotest.test_case "signal preserves comment and parent identity" `Quick
        (with_eio test_comment_signal_preserves_comment_and_parent_identity);
      Alcotest.test_case "comment persists post reply_count" `Quick
        (with_eio test_comment_persists_post_reply_count);
      Alcotest.test_case "comment append failure rolls back without fanout" `Quick
        (with_eio test_add_comment_persistence_failure_rolls_back_without_fanout);
      Alcotest.test_case "get_post_and_comments atomic" `Quick
        (with_eio test_get_post_and_comments_atomic);
      Alcotest.test_case "get_post_and_comments missing post" `Quick
        (with_eio test_get_post_and_comments_missing_post);
      Alcotest.test_case "read answers only parse failure and absence" `Quick
        (with_eio test_read_answers_only_parse_and_absence);
    ];
    "votes", [
      Alcotest.test_case "upvote" `Quick (with_eio test_vote_post);
      Alcotest.test_case "dedup" `Quick (with_eio test_vote_dedup);
      Alcotest.test_case "flip" `Quick (with_eio test_vote_flip);
      Alcotest.test_case "current vote lookup" `Quick
        (with_eio test_current_vote_lookup);
      Alcotest.test_case "vote persisted by flusher actor" `Quick
        test_vote_persisted_by_flusher_actor;
      Alcotest.test_case "failed flusher start clears the flag" `Quick
        test_failed_flusher_start_clears_the_flag;
    ];
    "reactions", [
      Alcotest.test_case "toggle and summary" `Quick
        (with_eio test_reaction_toggle_and_summary);
      Alcotest.test_case "persistence failure returns error without publish" `Quick
        (with_eio test_reaction_persistence_failure_returns_error_without_publish);
      Alcotest.test_case "comment reaction survives restart" `Quick
        (with_eio test_comment_reaction_survives_restart);
      Alcotest.test_case "summary recent user ids" `Quick
        (with_eio test_reaction_summary_recent_user_ids);
      Alcotest.test_case "summary batch" `Quick
        (with_eio test_reaction_summary_batch);
       Alcotest.test_case "dashboard detail binds reaction actor" `Quick
         (with_eio test_dashboard_detail_uses_authenticated_reaction_actor);
       Alcotest.test_case "post detail response format boundary" `Quick
         test_board_post_response_format_query_contract;
       Alcotest.test_case "comment context restores page and focus ancestors" `Quick
         (with_eio test_dashboard_comment_context_contains_page_and_focus_ancestors);
       Alcotest.test_case "SSE reaction_changed" `Quick
        (with_eio test_board_sse_reaction_changed);
      Alcotest.test_case "board signal reaction_changed resolves comment parent" `Quick
        (with_eio test_board_signal_reaction_changed_resolves_comment_parent);
      Alcotest.test_case "internal votes schedule Board maintenance" `Quick
        (with_eio test_nonpublic_votes_schedule_maintenance);
      Alcotest.test_case "a reply and its vote share the reader observation" `Quick
        (with_eio test_comment_vote_read_observes_one_state);
      Alcotest.test_case "vote stream respects later deletion and nonpublic posts" `Quick
        (with_eio test_vote_stream_rechecks_visibility);
      Alcotest.test_case "a later authorship transfer cannot retarget the vote" `Quick
        (with_eio test_vote_before_author_transfer);
      Alcotest.test_case "board signal vote_cast on post" `Quick
        (with_eio test_board_signal_vote_cast_on_post);
      Alcotest.test_case "board signal vote_cast on comment names comment author" `Quick
        (with_eio test_board_signal_vote_cast_on_comment_names_comment_author);
      Alcotest.test_case "unsupported emoji rejected" `Quick
        (with_eio test_reaction_rejects_unsupported_emoji);
    ];
    "misc", [
      Alcotest.test_case "vote returns total score, not change" `Quick
        (with_eio test_vote_returns_total_score_not_change);
      Alcotest.test_case "stats" `Quick (with_eio test_stats);
      Alcotest.test_case "search" `Quick (with_eio test_search);
      Alcotest.test_case "hearths" `Quick (with_eio test_hearths);
      Alcotest.test_case "whitespace-only hearth becomes None" `Quick
        (with_eio test_whitespace_hearth_becomes_none);
      Alcotest.test_case "set_thread_id" `Quick (with_eio test_set_thread_id);
      Alcotest.test_case "comment and vote advance cursor index" `Quick
        (with_eio test_comment_and_vote_advance_cursor_index);
      Alcotest.test_case "set_pinned toggle + restart" `Quick (with_eio test_set_pinned);
      Alcotest.test_case "set_pinned missing post" `Quick (with_eio test_set_pinned_missing_post);
      Alcotest.test_case "set_pinned append failure rolls back" `Quick
        (with_eio test_set_pinned_persistence_failure_rolls_back);
      Alcotest.test_case "set_closed + reopen round trip" `Quick
        (with_eio test_set_closed_and_reopen_round_trip);
      Alcotest.test_case "set_closed missing post" `Quick
        (with_eio test_set_closed_missing_post);
      Alcotest.test_case "set_closed refuses self successor" `Quick
        (with_eio test_set_closed_refuses_self_successor);
      Alcotest.test_case "set_closed refuses missing successor" `Quick
        (with_eio test_set_closed_refuses_missing_successor);
      Alcotest.test_case "reopen missing post" `Quick
        (with_eio test_reopen_missing_post);
    ];
    "validation", [
      Alcotest.test_case "empty content" `Quick (with_eio test_empty_content);
      Alcotest.test_case "invalid author" `Quick (with_eio test_invalid_author);
      Alcotest.test_case "Direct requires exact targets" `Quick
        (with_eio test_direct_post_requires_exact_targets);
      Alcotest.test_case "malformed target is read as prose" `Quick
        (with_eio test_malformed_target_is_read_as_prose);
      Alcotest.test_case "prose reads preserve validation diagnostics" `Quick
        (with_eio test_prose_mentions_do_not_record_validation_rejections);
      Alcotest.test_case "unlisted post is not discoverable" `Quick
        (with_eio test_unlisted_post_is_not_discoverable);
      Alcotest.test_case "write emits typed audience" `Quick
        (with_eio test_write_boundary_emits_typed_audience);
      Alcotest.test_case "system post text is not an address" `Quick
        (with_eio test_system_post_text_is_not_an_address);
      Alcotest.test_case "system post with address text is written unaddressed" `Quick
        (with_eio test_system_post_with_address_text_is_written_unaddressed);
      Alcotest.test_case "fusion creation emits the recorded audience" `Quick
        (with_eio test_fusion_creation_emits_the_recorded_audience);
      Alcotest.test_case "post audience survives edit and restart" `Quick
        (with_eio test_post_audience_survives_edit_and_restart);
      Alcotest.test_case "comment audience survives restart" `Quick
        (with_eio test_comment_audience_survives_restart);
    ];
    "sub_boards", [
      Alcotest.test_case "create and get" `Quick (with_eio test_sub_board_create_and_get);
      Alcotest.test_case "list" `Quick (with_eio test_sub_board_list);
      Alcotest.test_case "slug conflict" `Quick (with_eio test_sub_board_slug_conflict);
      Alcotest.test_case "delete" `Quick (with_eio test_sub_board_delete);
      Alcotest.test_case "persisted create/delete snapshot" `Quick
        (with_eio test_sub_board_create_delete_persisted_snapshot);
      Alcotest.test_case "default access open" `Quick (with_eio test_sub_board_access_default_open);
      Alcotest.test_case "members include owner" `Quick (with_eio test_sub_board_members_include_owner);
      Alcotest.test_case "members-only post policy" `Quick (with_eio test_sub_board_members_only_post_policy);
      Alcotest.test_case "owner-only post policy" `Quick (with_eio test_sub_board_owner_only_post_policy);
      Alcotest.test_case "members-only comment policy" `Quick (with_eio test_sub_board_members_only_comment_policy);
      Alcotest.test_case "owner-only comment policy" `Quick (with_eio test_sub_board_owner_only_comment_policy);
      Alcotest.test_case "open sub-board allows non-member comment" `Quick (with_eio test_sub_board_open_comment_policy_allows_anyone);
      Alcotest.test_case "derived post count" `Quick (with_eio test_sub_board_post_count_projection);
      Alcotest.test_case "update" `Quick (with_eio test_sub_board_update);
      Alcotest.test_case "delete clears orphan hearth" `Quick (with_eio test_sub_board_delete_clears_orphan_hearth);
    ];
  ]
