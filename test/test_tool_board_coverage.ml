module Types = Masc_domain

open Masc
(** {1 Test helpers} *)

(** Temp directory for test isolation — set before any Board.global call *)
let _test_base_path =
  let dir = Filename.concat (Filename.get_temp_dir_name ()) "masc-test-tool-board" in
  Unix.putenv "MASC_BASE_PATH" dir;
  dir

(** Clear all Board global state for test isolation.
    Must call inside [with_eio] since Board.store contains Eio.Mutex. *)
let rng_initialized = ref false
let current_eio_env = ref None

let with_eio f =
  match !current_eio_env with
  | Some env -> f env
  | None -> Eio_main.run f

let rec remove_path path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun entry -> remove_path (Filename.concat path entry));
      Unix.rmdir path
    end else
      Sys.remove path

let cleanup () =
  if not !rng_initialized then begin
    Mirage_crypto_rng_unix.use_default ();
    rng_initialized := true
  end;
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Board_curation.reset_for_test ();
  Fs_compat.reset_fd_cache_for_testing ();
  remove_path (Filename.concat _test_base_path Common.masc_dirname);
  Fs_compat.mkdir_p _test_base_path;
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ())

(* The MCP route: MASC hands the result over whole. *)
let dispatch name args =
  let result = Board_tool.handle_tool ~reader:Masc_board_handlers.Board_access.Operator ~result_boundary:Tool_output.Sent_to_client name args in
  ((Tool_result.is_success result), (Tool_result.message result))

let dispatch_result name args =
  Board_tool.handle_tool ~reader:Masc_board_handlers.Board_access.Operator ~result_boundary:Tool_output.Sent_to_client name args

let check_failure_class name expected result =
  let actual =
    (Tool_result.failure_class result)
    |> Option.map Tool_result.tool_failure_class_to_string
  in
  Alcotest.(check (option string)) name expected actual

let make_args pairs = `Assoc pairs

let parse_create_response_json body =
  let trimmed = String.trim body in
  if String.length trimmed > 0 && Char.equal trimmed.[0] '{' then
    Yojson.Safe.from_string trimmed
  else
    match String.index_opt body '\n' with
    | Some idx ->
        Yojson.Safe.from_string
          (String.sub body (idx + 1) (String.length body - idx - 1))
    | None ->
        Alcotest.failf "expected JSON payload in create response: %s" body

(* A post write answers without the text and the meta it was sent
   ([Board_tool_post.post_acknowledgement]). What the board stored is read by
   the id the answer names, in the encoding the store and the dashboard use. *)
let stored_post_json answer =
  match Yojson.Safe.Util.member "id" answer with
  | `String post_id ->
    (match Board_dispatch.read_post_unchecked ~post_id with
     | Ok post -> Board.post_to_yojson post
     | Error _ -> Alcotest.failf "the answer names %s, which is not stored" post_id)
  | _ ->
    Alcotest.failf "the write answer names no post: %s" (Yojson.Safe.to_string answer)

let make_keeper_meta ?(name = "judge-keeper") () : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [
           ("name", `String name);
           (* The decoder requires the derived form, not the raw name
              (keeper_meta_json_parse.ml:367). Passing [name] here made every
              fixture in this file fail construction, which is why five of its
              assertions have never run. *)
           ("trace_id", `String "test-trace-board");
         ])
  with
  | Ok meta -> meta
  | Error e -> failwith (Printf.sprintf "make_keeper_meta failed: %s" e)

(** {2 Group 1: Helper / Formatting Functions} *)

let test_visibility_of_string () =
  Alcotest.(check string) "public" "public"
    (match Board_tool.visibility_of_string "public" with
     | Some Board.Public -> "public" | _ -> "other");
  Alcotest.(check string) "unlisted" "unlisted"
    (match Board_tool.visibility_of_string "unlisted" with
     | Some Board.Unlisted -> "unlisted" | _ -> "other");
  Alcotest.(check string) "internal" "internal"
    (match Board_tool.visibility_of_string "internal" with
     | Some Board.Internal -> "internal" | _ -> "other");
  Alcotest.(check string) "direct" "direct"
    (match Board_tool.visibility_of_string "direct" with
     | Some Board.Direct -> "direct" | _ -> "other");
  Alcotest.(check string) "unknown returns None" "none"
    (match Board_tool.visibility_of_string "garbage" with
     | None -> "none" | _ -> "other")

let test_invalid_visibility_rejected_in_post_and_list () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  List.iter
    (fun value ->
       Alcotest.(check bool)
         (Printf.sprintf "parse_visibility rejects %S" value)
         true
         (Result.is_error (Board_tool.parse_visibility value)))
    [ "private"; "Direct"; "INTERNAL"; " internal "; "" ];
  List.iter
    (fun (label, bad_vis) ->
       let res =
         dispatch_result
           "masc_board_post"
           (make_args
              [ "author", `String "tester"
              ; "body", `String "should not persist"
              ; "visibility", bad_vis
              ])
       in
       Alcotest.(check bool)
         ("masc_board_post rejects invalid visibility: " ^ label)
         false
         (Tool_result.is_success res);
       Alcotest.(check bool)
         ("masc_board_post returns Workflow_rejection: " ^ label)
         true
         (Tool_result.failure_class res = Some Tool_result.Workflow_rejection))
    [ "private", `String "private"
    ; "Direct", `String "Direct"
    ; "padded", `String " internal "
    ; "empty", `String ""
    ; "int", `Int 1
    ];
  Alcotest.(check int)
    "rejected visibility posts wrote nothing"
    0
    (List.length
       (Board_dispatch.list_posts
          ~reader:Masc_board_handlers.Board_access.Operator
          ~limit:10
          ()));
  let ok_omitted =
    dispatch_result
      "masc_board_post"
      (make_args [ "author", `String "tester"; "body", `String "default vis" ])
  in
  Alcotest.(check bool) "omitted visibility succeeds" true (Tool_result.is_success ok_omitted);
  let ok_null =
    dispatch_result
      "masc_board_post"
      (make_args
         [ "author", `String "tester"
         ; "body", `String "null vis"
         ; "visibility", `Null
         ])
  in
  Alcotest.(check bool) "null visibility defaults cleanly" true (Tool_result.is_success ok_null);
  List.iter
    (fun (label, bad_vis) ->
       let res =
         dispatch_result "masc_board_list" (make_args [ "visibility", bad_vis ])
       in
       Alcotest.(check bool)
         ("masc_board_list rejects invalid visibility: " ^ label)
         false
         (Tool_result.is_success res);
       Alcotest.(check bool)
         ("masc_board_list returns Workflow_rejection: " ^ label)
         true
         (Tool_result.failure_class res = Some Tool_result.Workflow_rejection))
    [ "private", `String "private"
    ; "Direct", `String "Direct"
    ; "empty", `String ""
    ; "int", `Int 1
    ];
  let list_ok =
    dispatch_result
      "masc_board_list"
      (make_args [ "visibility", `String "internal" ])
  in
  Alcotest.(check bool) "valid visibility filter succeeds" true (Tool_result.is_success list_ok);
  let list_null =
    dispatch_result "masc_board_list" (make_args [ "visibility", `Null ])
  in
  Alcotest.(check bool) "null visibility filter succeeds" true (Tool_result.is_success list_null)

(* Issue #8449 PR B: [Board_tool.sort_order_of_string] removed —
   replaced by [parse_sort_order] (Result-returning) which delegates to
   [Board_dispatch.sort_order_of_string_opt]. The previous silent
   "unknown defaults to Hot" behavior is now an explicit Error so
   garbage input is surfaced instead of swallowed. *)
let test_sort_order_of_string () =
  let sort_order =
    Alcotest.testable
      (fun fmt order -> Format.pp_print_string fmt (Board_dispatch.sort_order_to_string order))
      ( = )
  in
  let check input expected =
    Alcotest.(check (result sort_order string)) input (Ok expected)
      (Board_tool.parse_sort_order input)
  in
  check "hot" Board_tool.Hot;
  check "trending" Board_tool.Trending;
  check "recent" Board_tool.Recent;
  check "updated" Board_tool.Updated;
  check "discussed" Board_tool.Discussed;
  Alcotest.(check bool) "garbage rejected" true
    (Result.is_error (Board_tool.parse_sort_order "xyz"))

let test_board_error_to_string () =
  (* Whole-string compares, because every arm of [board_error_to_string]
     echoes its payload: "has text" held for all eight, and 'b' was satisfied
     by the payload "bad" rather than by the label — "Validation error" has no
     'b' in it, so the old check tested none of what it was named for.  Two
     arms rendered under one label would have passed both. *)
  let s = Board_tool.board_error_to_string (Board.Post_not_found "test-id") in
  Alcotest.(check string) "post_not_found renders its own label"
    "Post not found: test-id. Use an id masc_board_list or masc_board_search \
     returns; a guessed id fails here."
    s;
  (* The lookup miss is the first place a caller learns the address was made
     up, so it names the recovery the way [Comment_not_found] does (#39448). *)
  Alcotest.(check bool)
    "post_not_found names a way to find the id again" true
    (String_util.contains_substring s "masc_board_search");
  let s2 = Board_tool.board_error_to_string (Board.Validation_error "bad") in
  Alcotest.(check string) "validation_error renders its own label"
    "Validation error: bad" s2;
  (* A guessed id can carry the accepted c-hex shape (keeper:polisher voted
     c-000…0 on 2026-08-24), so the shape check lets it through and the
     lookup miss is the only reply the caller gets. It must name the two
     producers of real ids instead of only repeating the dead one. *)
  let s3 =
    Board_tool.board_error_to_string
      (Board.Comment_not_found "c-00000000000000000000000000000000")
  in
  Alcotest.(check bool)
    "comment_not_found names the post_get producer" true
    (String_util.contains_substring s3 "masc_board_post_get");
  Alcotest.(check bool)
    "comment_not_found names the comment producer" true
    (String_util.contains_substring s3 "masc_board_comment")

(* Pins the input -> output mapping exactly, in both renderers. The predecessors
   ([format_timestamp_relative] / [format_ttl_remaining]) read
   [Time_compat.now ()] inside a [float -> string] signature, so the same post
   rendered differently from one minute to the next: every board payload was
   byte-new, [Board_tool_cache] could never hit, and a keeper read the drifting
   minute counter as a board change. The exact expectations below fail if a
   clock read is reintroduced; the predecessor assertions could not catch it
   because they only checked that the output contained the letters 'd' / 'm'. *)
let test_format_timestamp_absolute () =
  Alcotest.(check string)
    "epoch renders as ISO8601 UTC"
    "1970-01-01T00:00:00Z"
    (Board_tool.format_timestamp_absolute 0.0);
  Alcotest.(check string)
    "fixed instant renders as ISO8601 UTC"
    "2023-11-14T22:13:20Z"
    (Board_tool.format_timestamp_absolute 1_700_000_000.0);
  (* [0.0] is the stored no-expiry sentinel, so "permanent" is derived from the
     data rather than from a clock comparison. *)
  Alcotest.(check string)
    "no-expiry sentinel"
    "permanent"
    (Board_tool_format.format_expiry 0.0);
  Alcotest.(check string)
    "expiry instant renders as ISO8601 UTC"
    "2023-11-14T22:13:20Z"
    (Board_tool_format.format_expiry 1_700_000_000.0)

(* The rendering of a search that shows the first hits in full and the rest as one
   line. Each hit's full text is a run of its own letter, so a letter run names the
   hit it came from and no run is part of another. *)
let search_hits_for_join =
  List.init 5 (fun i ->
    { Board_tool_format.full = String.make (90 + (10 * i)) (Char.chr (Char.code 'a' + i))
    ; one_line = Printf.sprintf "row-%d" i
    })

let search_join_header = "H:\n\n"

let occurrences haystack needle =
  let rec count from found =
    match Str.search_forward (Str.regexp_string needle) haystack from with
    | position -> count (position + String.length needle) (found + 1)
    | exception Not_found -> found
  in
  count 0 0

let full_hits_shown text =
  List.length
    (List.filter
       (fun (hit : Board_tool_format.search_hit) -> String_util.contains_substring text hit.full)
       search_hits_for_join)

let test_join_search_hits_keeps_every_full_hit_when_they_fit () =
  let text =
    Board_tool_format.join_search_hits ~max_bytes:max_int ~header:search_join_header
      search_hits_for_join
  in
  Alcotest.(check string)
    "header, then every full hit joined by a rule line"
    (search_join_header
     ^ String.concat "\n---\n"
         (List.map (fun (hit : Board_tool_format.search_hit) -> hit.full) search_hits_for_join))
    text;
  Alcotest.(check int) "no hit was shortened" 0 (occurrences text "row-");
  Alcotest.(check string) "no hits is just the header" search_join_header
    (Board_tool_format.join_search_hits ~max_bytes:0 ~header:search_join_header [])

(* For every ceiling from 0 to the size of the all-full text: the text is under the
   ceiling unless not even one full hit fits, the count of full hits never falls as
   the ceiling grows, it grows only when the text reaches the ceiling to the byte,
   and each hit is in the text exactly once, in the order it was given. *)
let test_join_search_hits_takes_the_most_full_hits_that_fit () =
  let all_full_size =
    String.length
      (Board_tool_format.join_search_hits ~max_bytes:max_int ~header:search_join_header
         search_hits_for_join)
  in
  let previous = ref 0 in
  for max_bytes = 0 to all_full_size + 4 do
    let text =
      Board_tool_format.join_search_hits ~max_bytes ~header:search_join_header search_hits_for_join
    in
    let shown = full_hits_shown text in
    let at = Printf.sprintf "ceiling %d" max_bytes in
    if shown > 0 then
      Alcotest.(check bool) (at ^ ": the text fits") true (String.length text <= max_bytes);
    Alcotest.(check bool) (at ^ ": full hits never fall as the ceiling grows") true
      (shown >= !previous);
    if shown > !previous then
      Alcotest.(check int) (at ^ ": a new full hit fits to the byte") max_bytes (String.length text);
    List.iteri
      (fun i (hit : Board_tool_format.search_hit) ->
        let full = occurrences text hit.full and row = occurrences text hit.one_line in
        let expected_full = if i < shown then 1 else 0 in
        Alcotest.(check (pair int int))
          (Printf.sprintf "%s: hit %d is full once or one line once" at i)
          (expected_full, 1 - expected_full)
          (full, row))
      search_hits_for_join;
    previous := shown
  done;
  Alcotest.(check int) "the last ceiling shows every hit in full"
    (List.length search_hits_for_join) !previous

let test_join_search_hits_says_how_many_were_shortened () =
  let text =
    Board_tool_format.join_search_hits ~max_bytes:500 ~header:search_join_header
      search_hits_for_join
  in
  let shown = full_hits_shown text in
  let total = List.length search_hits_for_join in
  Alcotest.(check bool) "some hits are full and some are rows" true (shown > 0 && shown < total);
  Alcotest.(check int) "the note counts the full hits and the rows" 1
    (occurrences text
       (Printf.sprintf "앞의 %d개만 실었어요. 나머지 %d개는" shown (total - shown)));
  Alcotest.(check bool) "the note names masc_board_post_get" true
    (String_util.contains_substring text "masc_board_post_get");
  let position needle = Str.search_forward (Str.regexp_string needle) text 0 in
  let last_full =
    List.fold_left
      (fun acc (hit : Board_tool_format.search_hit) ->
        match position hit.full with
        | at -> max acc at
        | exception Not_found -> acc)
      (-1) search_hits_for_join
  in
  Alcotest.(check bool) "the rows come after every full hit" true (position "row-" > last_full)

let json_member_string json key =
  match Yojson.Safe.Util.member key json with
  | `String value -> value
  | _ -> Alcotest.failf "expected string field %s" key

let json_member_int json key =
  match Yojson.Safe.Util.member key json with
  | `Int value -> value
  | _ -> Alcotest.failf "expected int field %s" key

let json_member_bool json key =
  match Yojson.Safe.Util.member key json with
  | `Bool value -> value
  | _ -> Alcotest.failf "expected bool field %s" key

let json_member_list json key =
  match Yojson.Safe.Util.member key json with
  | `List values -> values
  | _ -> Alcotest.failf "expected list field %s" key

let json_lacks_field json key =
  match json with
  | `Assoc fields -> not (List.mem_assoc key fields)
  | _ -> false

(* keeper-ness is a registry lookup, not a name shape. With no
   registered keeper, the old wrapper spelling is an ordinary agent name —
   nothing is recovered from the string. *)
let test_board_actor_identity_is_registry_backed () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let json = Server_utils.board_actor_identity_json "keeper-delta-agent" in
  Alcotest.(check string) "kind" "agent" (json_member_string json "kind");
  Alcotest.(check string) "id" "keeper-delta-agent" (json_member_string json "id");
  Alcotest.(check string) "key" "agent:keeper-delta-agent"
    (json_member_string json "key");
  Alcotest.(check string) "source" "raw_agent" (json_member_string json "source")

let test_board_actor_identity_keeps_non_keeper_agent () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let json = Server_utils.board_actor_identity_json "codex" in
  Alcotest.(check string) "kind" "agent" (json_member_string json "kind");
  Alcotest.(check string) "id" "codex" (json_member_string json "id");
  Alcotest.(check string) "key" "agent:codex" (json_member_string json "key");
  Alcotest.(check string) "source" "raw_agent"
    (json_member_string json "source")

let test_board_dashboard_json_embeds_reaction_summaries () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post =
    match
      Board_dispatch.create_post ~author:"reaction-author"
        ~content:"reactable post" ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  (match
     Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
       ~target_id:post_id ~user_id:"reactor" ~emoji:"🚀"
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let comment =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"commenter"
        ~content:"reactable comment" ()
    with
    | Ok comment -> comment
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let comment_id = Board.Comment_id.to_string comment.id in
  (match
     Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_comment
       ~target_id:comment_id ~user_id:"reactor" ~emoji:"👏"
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let post_reactions =
    Server_utils.board_reactions_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:(Some "reactor") ~post_id
  in
  let post_json =
    Server_utils.board_post_dashboard_json ?reactions:post_reactions
      ~author_karma:0 post
  in
  let post_summary =
    match json_member_list post_json "reactions" with
    | summary :: _ -> summary
    | [] -> Alcotest.fail "expected post reaction summary"
  in
  Alcotest.(check string) "post reaction emoji" "🚀"
    (json_member_string post_summary "emoji");
  Alcotest.(check int) "post reaction count" 1
    (json_member_int post_summary "count");
  Alcotest.(check bool) "post reaction selected" true
    (json_member_bool post_summary "reacted");
  Alcotest.(check bool) "post reaction has one selection field" true
    (json_lacks_field post_summary "has_reacted");
  let comment_reactions =
    Server_utils.board_reactions_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:(Some "reactor") ~comment_id
  in
  let comment_json =
    Server_utils.board_comment_dashboard_json ?reactions:comment_reactions comment
  in
  let comment_summary =
    match json_member_list comment_json "reactions" with
    | summary :: _ -> summary
    | [] -> Alcotest.fail "expected comment reaction summary"
  in
  Alcotest.(check string) "comment reaction emoji" "👏"
    (json_member_string comment_summary "emoji");
  Alcotest.(check bool) "comment reaction selected" true
    (json_member_bool comment_summary "reacted");
  Alcotest.(check bool) "comment reaction has one selection field" true
    (json_lacks_field comment_summary "has_reacted")

(* task-1758/#39356 completion criterion 4: the dashboard/TUI-facing post
   JSON must show closed state and successor. board_post_dashboard_json
   goes through Board_dispatch.post_to_yojson_with_karma, a hand-rolled
   encoder that does NOT derive from the same record as post_to_yojson, so
   adding the field to Board.post alone does not put it on this wire shape
   -- this test would have caught that gap directly. *)
let test_board_dashboard_json_shows_closed_state_and_successor () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post =
    match
      Board_dispatch.create_post ~author:"dashboard-close-author"
        ~content:"closeable dashboard post" ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  let open_json =
    Server_utils.board_post_dashboard_json ~author_karma:0 post
  in
  Alcotest.(check bool) "open post has no closed key" true
    (json_lacks_field open_json "closed");
  let successor =
    match
      Board_dispatch.create_post ~author:"dashboard-close-author"
        ~content:"successor post" ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let successor_id = Board.Post_id.to_string successor.id in
  (match
     Board_votes.set_closed (Board.global ()) ~post_id
       ~closed_by:"dashboard-close-author"
       ~successor:(Board.Successor successor_id)
       ~summary:"wrapped up on the dashboard" ()
   with
   | Ok () -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let closed_post =
    match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Ok p -> p
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let closed_json =
    Server_utils.board_post_dashboard_json ~author_karma:0 closed_post
  in
  let closed_field = Yojson.Safe.Util.member "closed" closed_json in
  (match closed_field with
   | `Assoc _ -> ()
   | _ -> Alcotest.fail "expected a closed object on the dashboard JSON");
  Alcotest.(check string) "dashboard closed_by" "dashboard-close-author"
    (json_member_string closed_field "closed_by");
  Alcotest.(check string) "dashboard successor_id" successor_id
    (json_member_string closed_field "successor_id");
  Alcotest.(check string) "dashboard summary" "wrapped up on the dashboard"
    (json_member_string closed_field "summary")

let test_inline_board_post_author_rewrites_caller_claim () =
  let args =
    make_args
      [
        ("content", `String "ctx-owned post");
        ("author", `String "delta");
        ("meta", `Assoc [ ("trace", `String "probe-10297") ]);
      ]
  in
  let normalized =
    Mcp_tool_runtime_board.enforce_caller_identity ~tool:"masc_board_post"
      ~field:"author" ~agent_name:"xi-hammer" args
  in
  Alcotest.(check string) "author from ctx" "xi-hammer"
    Yojson.Safe.Util.(normalized |> member "author" |> to_string);
  Alcotest.(check string) "caller claim preserved" "delta"
    Yojson.Safe.Util.(
      normalized |> member "meta" |> member "author_caller_claim" |> to_string);
  Alcotest.(check string) "existing meta preserved" "probe-10297"
    Yojson.Safe.Util.(normalized |> member "meta" |> member "trace" |> to_string)

(** {2 Group 2: JSON helper functions} *)

let test_get_string () =
  let args = make_args [("key", `String "value")] in
  Alcotest.(check string) "get existing" "value"
    (Tool_args.get_string args "key" "default");
  Alcotest.(check string) "get missing" "default"
    (Tool_args.get_string args "missing" "default")

let test_get_string_opt () =
  let args = make_args [("key", `String "value")] in
  Alcotest.(check (option string)) "get existing" (Some "value")
    (Tool_args.get_string_opt args "key");
  Alcotest.(check (option string)) "get missing" None
    (Tool_args.get_string_opt args "missing")

let test_get_int () =
  let args = make_args [("n", `Int 42)] in
  Alcotest.(check int) "get existing" 42
    (Tool_args.get_int args "n" 0);
  Alcotest.(check int) "get missing" 0
    (Tool_args.get_int args "missing" 0)

let test_get_bool () =
  let args = make_args [("flag", `Bool true)] in
  Alcotest.(check bool) "get existing" true
    (Tool_args.get_bool args "flag" false);
  Alcotest.(check bool) "get missing" false
    (Tool_args.get_bool args "missing" false)

(** {2 Group 3: Post Create / List / Get} *)

let test_post_create_success () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args [("content", `String "Hello board"); ("author", `String "tester")]) in
  Alcotest.(check bool) "create ok" true ok;
  Alcotest.(check bool) "body has post" true (String.length body > 0)

let test_post_create_metadata_payload () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args
       [
         ("title", `String "Why");
         ("content", `String "Visible answer\n\nSupporting detail");
         ("author", `String "alpha");
         ("meta", `Assoc [ ("source", `String "keeper_autonomy") ]);
       ])
  in
  Alcotest.(check bool) "create ok" true ok;
  let answer = parse_create_response_json body in
  Alcotest.(check string) "the answer names the title" "Why"
    Yojson.Safe.Util.(answer |> member "title" |> to_string);
  Alcotest.(check bool) "the answer leaves out the text it was sent" true
    Yojson.Safe.Util.(answer |> member "body" = `Null);
  Alcotest.(check bool) "the answer leaves out the meta it was sent" true
    Yojson.Safe.Util.(answer |> member "meta" = `Null);
  Alcotest.(check bool) "the answer still lists the unresolved names" true
    Yojson.Safe.Util.(answer |> member "unresolved" = `List []);
  let json = stored_post_json answer in
  Alcotest.(check string) "title kept" "Why"
    Yojson.Safe.Util.(json |> member "title" |> to_string);
  Alcotest.(check string) "body kept" "Visible answer\n\nSupporting detail"
    Yojson.Safe.Util.(json |> member "body" |> to_string);
  Alcotest.(check string) "public posts stay direct" "direct"
    Yojson.Safe.Util.(json |> member "post_kind" |> to_string);
  Alcotest.(check string) "source meta kept" "keeper_autonomy"
    Yojson.Safe.Util.(json |> member "meta" |> member "source" |> to_string)

let test_post_create_typed_attachments () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let base =
    [ "content", `String "Typed attachments"
    ; "author", `String "tester"
    ]
  in
  let post attachments =
    dispatch_result "masc_board_post"
      (make_args (base @ [ "attachments", `List attachments ]))
  in
  let image =
    `Assoc
      [ "kind", `String "image"
      ; "url", `String "https://cdn.example.test/image.png"
      ]
  in
  let result = post [ image ] in
  Alcotest.(check bool) "HTTPS image accepted" true (Tool_result.is_success result);
  let stored =
    Yojson.Safe.Util.
      (stored_post_json (Tool_result.data result) |> member "meta" |> member "attachments")
  in
  Alcotest.(check bool)
    "typed image stored and read"
    true
    (Yojson.Safe.equal stored (`List [ image ]));
  let blob =
    match
      Tool_blob_store.put
        (Tool_blob_store.create ~base_path:_test_base_path)
        ~bytes:"attachment bytes"
        ~mime:"application/octet-stream"
    with
    | Tool_output.Stored reference -> reference
  in
  let artifact =
    `Assoc
      [ "kind", `String "external_link"
      ; "sha256", `String blob.sha256
      ; "name", `String "report.pdf"
      ]
  in
  let artifact_result = post [ artifact ] in
  Alcotest.(check bool)
    "existing artifact accepted"
    true
    (Tool_result.is_success artifact_result);
  let stored_artifact =
    Yojson.Safe.Util.
      (stored_post_json (Tool_result.data artifact_result)
       |> member "meta"
       |> member "attachments")
  in
  (match stored_artifact with
   | `List [ `Assoc fields ] ->
     (match List.assoc_opt "artifact" fields with
      | Some json ->
        (match Tool_output.normalized_artifact_ref_of_json json with
         | Tool_output.Decoded_normalized_artifact_ref reference ->
           Alcotest.(check string) "stored artifact hash" blob.sha256 reference.sha256
         | _ -> Alcotest.fail "stored artifact lacks canonical reference")
      | None -> Alcotest.fail "stored artifact missing")
   | _ -> Alcotest.fail "stored attachment list malformed");
  let get_post_text result =
    let post_id = Yojson.Safe.Util.(Tool_result.data result |> member "id" |> to_string) in
    let response =
      dispatch_result "masc_board_post_get" (make_args [ "post_id", `String post_id ])
    in
    Alcotest.(check bool) "post detail succeeds" true (Tool_result.is_success response);
    Yojson.Safe.Util.to_string (Tool_result.data response)
  in
  let combined = post [ image; artifact ] in
  let detail = get_post_text combined in
  Alcotest.(check bool) "post detail returns the saved URL" true
    (String_util.contains_substring detail "- image · url=https://cdn.example.test/image.png");
  Alcotest.(check bool) "post detail returns the artifact name, hash and byte count" true
    (String_util.contains_substring
       detail
       (Printf.sprintf {|- external_link "report.pdf" · sha256=%s (%d bytes)|} blob.sha256 blob.bytes));
  Alcotest.(check bool) "an unattached post has no attachment section" false
    (String_util.contains_substring (get_post_text (post [])) "**Attachments**");
  let store = Tool_blob_store.create ~base_path:_test_base_path in
  let child =
    Tool_blob_store.put_durable store ~bytes:"manifest child" ~mime:"text/plain"
  in
  let structured_content =
    `Assoc [ "output_artifact", Tool_output.normalized_artifact_ref_to_json child ]
  in
  let manifest =
    Tool_blob_store.put_durable store
      ~bytes:
        (Tool_output.artifact_manifest_to_json
           ~content:"manifest child" ~structured_content
         |> Yojson.Safe.to_string)
      ~mime:Tool_output.artifact_manifest_mime
  in
  let manifest_result =
    post
      [ `Assoc
          [ "kind", `String "external_link"
          ; "sha256", `String manifest.sha256
          ]
      ]
  in
  Alcotest.(check bool) "canonical manifest accepted" true
    (Tool_result.is_success manifest_result);
  let stored_manifest =
    Yojson.Safe.Util.
      (stored_post_json (Tool_result.data manifest_result)
       |> member "meta"
       |> member "attachments")
  in
  (match stored_manifest with
   | `List [ `Assoc fields ] ->
     (match List.assoc_opt "artifact" fields with
      | Some json ->
        (match Tool_output.normalized_artifact_ref_of_json json with
         | Tool_output.Decoded_normalized_artifact_ref reference ->
           Alcotest.(check string) "manifest MIME survives Board post"
             Tool_output.artifact_manifest_mime reference.mime
         | _ -> Alcotest.fail "manifest reference is malformed")
      | None -> Alcotest.fail "manifest attachment missing")
   | _ -> Alcotest.fail "manifest attachment list malformed");
  List.iter
    (fun url ->
      let unsafe =
        post
          [ `Assoc
              [ "kind", `String "image"
              ; "url", `String url
              ]
          ]
      in
      Alcotest.(check bool) ("unsafe URL rejected: " ^ url) false
        (Tool_result.is_success unsafe);
      check_failure_class
        "unsafe URL is workflow rejection"
        (Some "workflow_rejection")
        unsafe)
    [ "javascript:alert(1)"; "data:image/png;base64,AAA"; "http://example.test/a.png" ];
  let missing =
    post
      [ `Assoc
          [ "kind", `String "image"
          ; "sha256", `String (String.make 64 'f')
          ]
      ]
  in
  Alcotest.(check bool) "missing artifact rejected" false
    (Tool_result.is_success missing);
  Alcotest.(check bool) "missing artifact named" true
    (String_util.contains_substring
       (Tool_result.message missing)
       "artifact not found");
  let youtube_artifact =
    post
      [ `Assoc
          [ "kind", `String "youtube"
          ; "sha256", `String blob.sha256
          ]
      ]
  in
  Alcotest.(check bool) "youtube artifact rejected" false
    (Tool_result.is_success youtube_artifact);
  Alcotest.(check bool) "youtube rejection asks for url" true
    (String_util.contains_substring
       (Tool_result.message youtube_artifact)
       "kind youtube needs url");
  (* The same missing artifact as above, on a post that fails its own title
     check: the title is reported, so no blob was looked up for it. Before the
     reorder this said "artifact not found". *)
  let blank_title =
    dispatch_result "masc_board_post"
      (make_args
         (base
          @ [ "title", `String "   "
            ; "attachments",
              `List
                [ `Assoc
                    [ "kind", `String "image"
                    ; "sha256", `String (String.make 64 'f')
                    ]
                ]
            ]))
  in
  Alcotest.(check bool) "blank title rejected" false
    (Tool_result.is_success blank_title);
  Alcotest.(check bool) "title checked before artifact lookup" true
    (String_util.contains_substring
       (Tool_result.message blank_title)
       "Title must not be empty");
  let raw =
    dispatch_result "masc_board_post"
      (make_args
         (base @
          [ "meta", `Assoc [ "attachments", `List [ image ] ] ]))
  in
  Alcotest.(check bool) "raw meta attachments rejected" false
    (Tool_result.is_success raw)

(* The bound is inclusive: an artifact exactly [max_artifact_bytes] long is
   read and recorded, one byte over is refused with its size. Production
   passes Tool_blob_store.max_served_bytes, the HTTP route's limit. *)
let test_attachment_artifact_read_bound () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let payload = "twelve bytes" in
  let blob =
    match
      Tool_blob_store.put
        (Tool_blob_store.create ~base_path:_test_base_path)
        ~bytes:payload
        ~mime:"application/octet-stream"
    with
    | Tool_output.Stored reference -> reference
  in
  let entries =
    [ { Board_tool_attachment.kind = Board_tool_attachment.Image
      ; source = Board_tool_attachment.Artifact_sha256 blob.sha256
      ; name = None
      }
    ]
  in
  let resolve max_artifact_bytes =
    Board_tool_attachment.resolve
      ~base_path:_test_base_path
      ~max_artifact_bytes
      entries
  in
  let size = String.length payload in
  (match resolve (size - 1) with
   | Error (Board_tool_attachment.Artifact_too_large { index; bytes; maximum }) ->
     Alcotest.(check int) "refused entry index" 0 index;
     Alcotest.(check int) "refused size" size bytes;
     Alcotest.(check int) "refused bound" (size - 1) maximum
   | Error error ->
     Alcotest.failf "one byte over: unexpected error %s"
       (Board_tool_attachment.error_to_string error)
   | Ok _ -> Alcotest.fail "one byte over the bound was accepted");
  match resolve size with
  | Ok [ Board_tool_attachment.Artifact { kind = Board_tool_attachment.Image; reference; name = _ } ] ->
    Alcotest.(check int) "recorded size" size reference.Tool_output.bytes;
    Alcotest.(check string) "recorded hash" blob.sha256 reference.Tool_output.sha256
  | Ok _ -> Alcotest.fail "exact bound resolved to an unexpected shape"
  | Error error ->
    Alcotest.failf "exact bound refused: %s"
      (Board_tool_attachment.error_to_string error)

(* A post with an attachment named by digest stores a normalized artifact
   reference in its meta. The answer used to carry that meta, a Keeper's
   projection found the reference without a result manifest, and the Keeper
   read "tool output artifact storage failed" for a post the board had
   stored. *)
let test_post_with_an_artifact_attachment_reaches_a_keeper_as_written () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* Bytes no other case of this binary stores: the blob store remembers the
     addresses it wrote in this process and does not write one twice, and
     [cleanup] removes the files under it. *)
  let blob =
    match
      Tool_blob_store.put
        (Tool_blob_store.create ~base_path:_test_base_path)
        ~bytes:"bytes of the file a Keeper attached to its post"
        ~mime:"application/octet-stream"
    with
    | Tool_output.Stored reference -> reference
  in
  let result =
    dispatch_result "masc_board_post"
      (make_args
         [ "content", `String "A post with a file"
         ; "author", `String "tester"
         ; ( "attachments"
           , `List [ `Assoc [ "kind", `String "file"; "sha256", `String blob.sha256 ] ] )
         ])
  in
  Alcotest.(check bool) "the board stored the post" true (Tool_result.is_success result);
  Alcotest.(check int) "the answer carries no artifact reference" 0
    (List.length (Tool_output.normalized_artifact_refs_in_json (Tool_result.data result)));
  (match Tool_bridge.to_agent_core_typed_result ~base_path:_test_base_path result with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf "the Keeper reads a failure for a stored post: %s"
       error.Agent_core.Types.message);
  let attachments =
    Yojson.Safe.Util.(
      stored_post_json (Tool_result.data result) |> member "meta" |> member "attachments")
  in
  Alcotest.(check int) "the board row keeps the reference" 1
    (List.length (Tool_output.normalized_artifact_refs_in_json attachments))

(* The edit path gave the same failure: one of the eight in 2026-11 was an
   edit that sent no attachment, of a post whose stored meta held one. The
   edit answer carried the whole stored post, meta included. *)
let test_edit_of_a_post_with_an_artifact_attachment_reaches_a_keeper_as_written () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* Bytes no other case of this binary stores, for the reason given above. *)
  let blob =
    match
      Tool_blob_store.put
        (Tool_blob_store.create ~base_path:_test_base_path)
        ~bytes:"bytes of the file on a post its author edits afterwards"
        ~mime:"application/octet-stream"
    with
    | Tool_output.Stored reference -> reference
  in
  let created =
    dispatch_result "masc_board_post"
      (make_args
         [ "content", `String "A post with a file"
         ; "author", `String "tester"
         ; ( "attachments"
           , `List [ `Assoc [ "kind", `String "file"; "sha256", `String blob.sha256 ] ] )
         ])
  in
  Alcotest.(check bool) "the board stored the post" true (Tool_result.is_success created);
  let post_id = Yojson.Safe.Util.(Tool_result.data created |> member "id" |> to_string) in
  let edited =
    dispatch_result "masc_board_post_update"
      (make_args
         [ "post_id", `String post_id
         ; "author", `String "tester"
         ; "content", `String "The same post, edited"
         ])
  in
  Alcotest.(check bool) "the board stored the edit" true (Tool_result.is_success edited);
  Alcotest.(check int) "the edit answer carries no artifact reference" 0
    (List.length (Tool_output.normalized_artifact_refs_in_json (Tool_result.data edited)));
  (match Tool_bridge.to_agent_core_typed_result ~base_path:_test_base_path edited with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf "the Keeper reads a failure for a stored edit: %s"
       error.Agent_core.Types.message);
  let attachments =
    Yojson.Safe.Util.(
      stored_post_json (Tool_result.data edited) |> member "meta" |> member "attachments")
  in
  Alcotest.(check int) "the edited row still keeps the reference" 1
    (List.length (Tool_output.normalized_artifact_refs_in_json attachments))

(* Regression guard: board_post must return STRUCTURED [data] (`Assoc), not a
   `String that embeds stringified JSON. The `String form double-encodes the
   payload — a consumer that re-serializes the result (e.g. the dashboard's
   JSON.stringify) escapes the inner newlines back to literal "\n". Unlike
   [test_post_create_metadata_payload], which parses [message] (and passes for
   either shape via parse_create_response_json's `\n`-suffix branch), this test
   inspects [Tool_result.data] directly and fails on the `String shape. Guards
   against reverting to [make_ok ~data:(`String "Post created:\n...")]. *)
let test_post_create_data_is_structured () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let result =
    dispatch_result "masc_board_post"
      (make_args
         [ ("content", `String "Structured body"); ("author", `String "tester") ])
  in
  Alcotest.(check bool) "create ok" true (Tool_result.is_success result);
  (match Tool_result.data result with
   | `Assoc fields ->
     Alcotest.(check bool) "structured data carries post id" true
       (List.mem_assoc "id" fields)
   | `String _ ->
       Alcotest.fail
       "board_post data is a raw `String (double-encoded JSON); expected structured `Assoc"
   | other ->
     Alcotest.failf "unexpected board_post data shape: %s"
       (Yojson.Safe.to_string other))

let test_activity_projection_failure_preserves_primary_effect () =
  let primary_result =
    Tool_result.make_ok
      ~tool_name:"masc_board_post"
      ~start_time:(Tool_timing.start ())
      ~data:(`Assoc [ ("id", `String "post-1") ])
      ~metadata:(`Assoc ["primary_observation", `String "retained"])
      ()
  in
  let result =
    Mcp_tool_runtime_board.For_testing.result_after_activity_projection
      ~primary_result
      ~operation:Event_kind.Board.Posted
      (fun () -> Error "activity graph unavailable")
  in
  Alcotest.(check bool) "committed Board operation stays completed" true
    (Tool_result.is_success result);
  Alcotest.(check (option string)) "projection failure does not become a tool failure"
    None
    (Tool_result.failure_class result
     |> Option.map Tool_result.tool_failure_class_to_string);
  let metadata = Option.get (Tool_result.metadata result) in
  Alcotest.(check string) "primary metadata is retained" "retained"
    Yojson.Safe.Util.(metadata |> member "primary_observation" |> to_string);
  let projection = Yojson.Safe.Util.member "activity_projection" metadata in
  Alcotest.(check string) "projection failed separately" "failed"
    Yojson.Safe.Util.(projection |> member "status" |> to_string);
  Alcotest.(check string) "operation is explicit" (Event_kind.Board.to_string Posted)
    Yojson.Safe.Util.(projection |> member "operation" |> to_string);
  Alcotest.(check string) "projection failure remains visible" "activity graph unavailable"
    Yojson.Safe.Util.(projection |> member "error" |> to_string);
  Alcotest.(check string) "primary result is preserved" "post-1"
    Yojson.Safe.Util.(Tool_result.data result |> member "id" |> to_string);
  let not_completed =
    [ Tool_result.make_err ~tool_name:"masc_board_post" ~start_time:(Tool_timing.start ())
        ~class_:Tool_result.Workflow_rejection "not committed"
    ; Tool_result.make_deferred ~tool_name:"masc_board_post" ~start_time:(Tool_timing.start ()) () ] in
  List.iter (fun primary_result ->
    let result = Mcp_tool_runtime_board.For_testing.result_after_activity_projection
      ~primary_result ~operation:Event_kind.Board.Posted
      (fun () -> Alcotest.fail "uncommitted operation attempted activity projection") in
    Alcotest.(check bool) "uncommitted disposition is unchanged" true (result = primary_result))
    not_completed

let test_post_create_judgment_roundtrip () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let summary =
    "LLM judged this as a direct post because it is a user-authored explanation rather than automation output."
  in
  let ok, body =
    dispatch "masc_board_post"
      (make_args
         [
           ("content", `String "Judged board post");
           ("author", `String "tester");
           ( "judgment",
             `Assoc
               [
                 ("summary", `String summary);
                 ("confidence", `Float 0.77);
               ] );
         ])
  in
  Alcotest.(check bool) "create ok" true ok;
  let json = stored_post_json (parse_create_response_json body) in
  Alcotest.(check string) "judgment summary kept in meta" summary
    Yojson.Safe.Util.(json |> member "meta" |> member "judgment" |> member "summary" |> to_string)

(** Judgment as JSON List (e.g. [{summary: "...", confidence: 0.9}])
    was silently dropped before the fix. Issue #16300. *)
let test_post_create_judgment_list_roundtrip () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body =
    dispatch "masc_board_post"
      (make_args
         [
           ("content", `String "List-judged board post");
           ("author", `String "tester");
           ( "judgment",
             `List [ `Assoc [ ("summary", `String "list-judged"); ("score", `Float 0.85) ] ] );
         ])
  in
  Alcotest.(check bool) "create ok" true ok;
  let json = stored_post_json (parse_create_response_json body) in
  let judgment_json = Yojson.Safe.Util.(json |> member "meta" |> member "judgment") in
  (* The List judgment must be preserved, not silently dropped. *)
  Alcotest.(check bool) "list judgment is a non-null value" true
    (judgment_json <> `Null);
  let summary = Yojson.Safe.Util.(judgment_json |> index 0 |> member "summary" |> to_string) in
  Alcotest.(check string) "list judgment summary preserved" "list-judged" summary

(** Scalar JSON types (Bool, Int, Float, Intlit) for judgment must not
    silently produce a valid post with judgment absent. They are coerced
    to strings so the data is preserved. Issue #16300. *)
let test_post_create_judgment_scalar_types_ignored () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let scalars =
    [
      ("Bool", `Bool true);
      ("Int", `Int 42);
      ("Float", `Float 3.14);
      ("Intlit", `Intlit "999999999999999999999999");
    ]
  in
  List.iter
    (fun (label, scalar_value) ->
       cleanup ();
       let ok, body =
         dispatch "masc_board_post"
           (make_args
              [
                ("content", `String ("scalar-judgment-" ^ label));
                ("author", `String "tester");
                ("judgment", scalar_value);
              ])
       in
       Alcotest.(check bool) (label ^ ": create ok") true ok;
       let json = stored_post_json (parse_create_response_json body) in
       let judgment_json =
         try Yojson.Safe.Util.(json |> member "meta" |> member "judgment")
         with _ -> `Null
       in
       Alcotest.(check (option string))
         (label ^ ": scalar judgment coerced to string")
         (Some (Yojson.Safe.to_string scalar_value))
         Yojson.Safe.Util.(to_string_option judgment_json))
    scalars

let test_post_create_sources_footer_and_meta () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body =
    dispatch "masc_board_post"
      (make_args
         [
           ("content", `String "External claim: prompt contracts need evidence.");
           ("author", `String "tester");
           ( "sources",
             `List
               [
                 `Assoc
                   [
                     ("url", `String "https://example.com/docs");
                     ("quote", `String "evidence beats assertion");
                   ];
               ] );
         ])
  in
  Alcotest.(check bool) "create ok" true ok;
  let json = stored_post_json (parse_create_response_json body) in
  let content = Yojson.Safe.Util.(json |> member "body" |> to_string) in
  Alcotest.(check bool) "sources footer appended" true
    (String_util.contains_substring content "## Sources");
  Alcotest.(check bool) "source url rendered" true
    (String_util.contains_substring content "<https://example.com/docs>");
  Alcotest.(check string) "source url persisted" "https://example.com/docs"
    Yojson.Safe.Util.(
      json |> member "meta" |> member "sources" |> index 0 |> member "url"
      |> to_string);
  Alcotest.(check bool) "external source flag" true
    Yojson.Safe.Util.(json |> member "meta" |> member "has_external_sources" |> to_bool)

let test_masc_board_post_preserves_meta_reason () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let keeper_meta = make_keeper_meta ~name:"judge-keeper" () in
  let reason =
    "LLM judged this as automation because it broadcasts a keeper-owned status update."
  in
  let body =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_post"
      ~args:
        (make_args
           [
             ("content", `String "keeper authored update");
             ( "meta",
               `Assoc
                 [
                   ("classification_reason", `String reason);
                   ("trace", `String "probe-1");
                 ] );
           ])
  in
  let json = stored_post_json (parse_create_response_json body) in
  Alcotest.(check string) "classification reason kept" reason
    Yojson.Safe.Util.(json |> member "meta" |> member "classification_reason" |> to_string);
  Alcotest.(check string) "keeper source injected" "masc_board_post"
    Yojson.Safe.Util.(json |> member "meta" |> member "source" |> to_string);
  Alcotest.(check string) "existing meta preserved" "probe-1"
    Yojson.Safe.Util.(json |> member "meta" |> member "trace" |> to_string);
  Alcotest.(check string) "author forced from keeper meta" "judge-keeper"
    Yojson.Safe.Util.(json |> member "author" |> to_string);
  Alcotest.(check string) "keeper provenance remains automation" "automation"
    Yojson.Safe.Util.(json |> member "post_kind" |> to_string)

let test_board_post_records_only_the_admitted_turn_origin () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let meta = make_keeper_meta ~name:"board-origin-keeper" () in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"board-origin-trace" ~absolute_turn:19 in
  let args = make_args [
    "author", `String "operator";
    "content", `String "Board origin coverage";
    "origin", `Assoc [ "turn_ref", `String "invented#99" ];
  ] in
  let result = Keeper_tool_board_runtime.handle_board_tool_with_outcome
      ~meta ~turn_ref:(Some turn_ref) ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_post" ~args in
  let persisted = stored_post_json (parse_create_response_json result.raw_output) in
  Alcotest.(check string) "post carries the admitted turn" (Ids.Turn_ref.to_string turn_ref)
    Yojson.Safe.Util.(persisted |> member "origin" |> member "turn_ref" |> to_string);
  let without_turn = Keeper_tool_board_runtime.handle_board_tool_with_outcome
      ~meta ~turn_ref:None ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_post" ~args in
  let keeper_post = stored_post_json (parse_create_response_json without_turn.raw_output) in
  let keeper_origin = Yojson.Safe.Util.member "origin" keeper_post in
  Alcotest.(check string) "keeper provenance survives without an admitted turn" "masc_board_post"
    Yojson.Safe.Util.(keeper_origin |> member "source" |> to_string);
  Alcotest.(check bool) "no turn is invented" true
    Yojson.Safe.Util.(keeper_origin |> member "turn_ref" = `Null);
  let unbound = dispatch_result "masc_board_post"
      (make_args [
        "author", `String "operator";
        "content", `String "Unbound origin coverage";
        "origin", `Assoc [ "turn_ref", `String "invented#99"; "source", `String "masc_board_post" ];
      ]) in
  let unbound_post = stored_post_json (Tool_result.data unbound) in
  Alcotest.(check bool) "caller-supplied origin does not enter the post" true
    Yojson.Safe.Util.(unbound_post |> member "origin" = `Null)

let test_keeper_board_sub_board_owner_is_runtime_bound () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let keeper_meta = make_keeper_meta ~name:"sub-board-keeper" () in
  let slug = "typed-owner-boundary" in
  let created =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_sub_board_create"
      ~args:
        (make_args
           [ "slug", `String slug
           ; "name", `String "Typed owner boundary"
           ; "description", `String "owner comes from keeper identity"
           ; "owner", `String "spoofed-owner"
           ])
  in
  Alcotest.(check bool) "sub-board create succeeds" false
    (String_util.contains_substring created "error");
  let fetched =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_sub_board_get"
      ~args:(make_args [ "sub_board_id", `String slug ])
  in
  Alcotest.(check bool) "owner is keeper identity" true
    (String_util.contains_substring fetched "Owner: sub-board-keeper");
  Alcotest.(check bool) "spoofed owner is absent" false
    (String_util.contains_substring fetched "spoofed-owner")

(* An access value the handler cannot read is refused with the accepted
   values named; it never becomes [Open] on create or a no-op on update. *)
let test_sub_board_unknown_access_is_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, message =
    dispatch
      "masc_board_sub_board_create"
      (make_args
         [ "slug", `String "wrong-case-access"
         ; "name", `String "Wrong case"
         ; "owner", `String "access-owner"
         ; "access", `String "Members_only"
         ])
  in
  Alcotest.(check bool) "create with unknown access fails" false ok;
  Alcotest.(check bool) "create error names members_only" true
    (String_util.contains_substring message "members_only");
  Alcotest.(check bool) "no sub-board was created" true
    (Result.is_error
       (Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"wrong-case-access"));
  let ok, _ =
    dispatch
      "masc_board_sub_board_create"
      (make_args
         [ "slug", `String "guarded-access"
         ; "name", `String "Guarded"
         ; "owner", `String "access-owner"
         ; "access", `String "owner_only"
         ])
  in
  Alcotest.(check bool) "create with owner_only succeeds" true ok;
  let ok, message =
    dispatch
      "masc_board_sub_board_update"
      (make_args
         [ "sub_board_id", `String "guarded-access"
         ; "owner", `String "access-owner"
         ; "access", `String "private"
         ])
  in
  Alcotest.(check bool) "update with unknown access fails" false ok;
  Alcotest.(check bool) "update error names owner_only" true
    (String_util.contains_substring message "owner_only");
  match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"guarded-access" with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok sb ->
    Alcotest.(check bool) "stored access unchanged" true
      (sb.Board.access = Board.Owner_only)

let test_sub_board_update_empty_members_clears_non_owners () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, _ =
    dispatch
      "masc_board_sub_board_create"
      (make_args
         [ "slug", `String "team-room"
         ; "name", `String "Team Room"
         ; "owner", `String "bob"
         ; "access", `String "members_only"
         ; "members", `List [ `String "carol" ]
         ])
  in
  Alcotest.(check bool) "create members_only sub-board succeeds" true ok;
  let ok, created_post_body =
    dispatch
      "masc_board_post"
      (make_args
         [ "author", `String "carol"
         ; "content", `String "carol member post"
         ; "hearth", `String "team-room"
         ])
  in
  Alcotest.(check bool) "carol can post while listed as member" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created_post_body |> member "id" |> to_string)
  in
  let ok, _ =
    dispatch
      "masc_board_sub_board_update"
      (make_args
         [ "sub_board_id", `String "team-room"
         ; "owner", `String "bob"
         ; "name", `String "Team Room Renamed"
         ])
  in
  Alcotest.(check bool) "update omitting members succeeds" true ok;
  (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"team-room" with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok sb ->
     Alcotest.(check (list string)) "omitting members preserves carol"
       [ "bob"; "carol" ]
       (List.map Board.Agent_id.to_string sb.Board.members |> List.sort String.compare));
  let ok, _ =
    dispatch
      "masc_board_sub_board_update"
      (make_args
         [ "sub_board_id", `String "team-room"
         ; "owner", `String "bob"
         ; "members", `List []
         ])
  in
  Alcotest.(check bool) "update with explicit empty members succeeds" true ok;
  (match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"team-room" with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok sb ->
     Alcotest.(check (list string)) "explicit empty members leaves owner only"
       [ "bob" ]
       (List.map Board.Agent_id.to_string sb.Board.members));
  let ok, _ =
    dispatch
      "masc_board_post"
      (make_args
         [ "author", `String "carol"
         ; "content", `String "carol rejected post"
         ; "hearth", `String "team-room"
         ])
  in
  Alcotest.(check bool) "carol cannot post after members cleared" false ok;
  let ok, _ =
    dispatch
      "masc_board_comment"
      (make_args
         [ "post_id", `String post_id
         ; "author", `String "carol"
         ; "content", `String "carol rejected comment"
         ])
  in
  Alcotest.(check bool) "carol cannot comment after members cleared" false ok;
  let ok, _ =
    dispatch
      "masc_board_post"
      (make_args
         [ "author", `String "bob"
         ; "content", `String "bob owner post"
         ; "hearth", `String "team-room"
         ])
  in
  Alcotest.(check bool) "owner bob can still post" true ok;
  let ok, _ =
    dispatch
      "masc_board_sub_board_update"
      (make_args
         [ "sub_board_id", `String "team-room"
         ; "owner", `String "bob"
         ; "members", `String "carol"
         ])
  in
  Alcotest.(check bool) "string members update rejected" false ok;
  let ok, _ =
    dispatch
      "masc_board_sub_board_update"
      (make_args
         [ "sub_board_id", `String "team-room"
         ; "owner", `String "bob"
         ; "members", `List [ `Int 123 ]
         ])
  in
  Alcotest.(check bool) "non-string members element rejected" false ok;
  match Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"team-room" with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok sb ->
    Alcotest.(check (list string)) "rejected updates leave owner-only members"
      [ "bob" ]
      (List.map Board.Agent_id.to_string sb.Board.members)

(* An update without [description] keeps it, a string replaces it, and a
   blank string clears it. The empty string used to read as "not given". *)
let test_sub_board_update_description_keep_set_clear () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let stored_description () =
    match
      Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator
        ~sub_board_id:"described-room"
    with
    | Error e -> Alcotest.fail (Board.show_board_error e)
    | Ok sb -> sb.Board.description
  in
  let update fields =
    dispatch
      "masc_board_sub_board_update"
      (make_args
         ([ "sub_board_id", `String "described-room"; "owner", `String "dana" ] @ fields))
  in
  let ok, _ =
    dispatch
      "masc_board_sub_board_create"
      (make_args
         [ "slug", `String "described-room"
         ; "name", `String "Described Room"
         ; "description", `String "original text"
         ; "owner", `String "dana"
         ])
  in
  Alcotest.(check bool) "create with description succeeds" true ok;
  let ok, _ = update [ "name", `String "Described Room Renamed" ] in
  Alcotest.(check bool) "update without description succeeds" true ok;
  Alcotest.(check string) "omitted description is kept" "original text"
    (stored_description ());
  let ok, _ = update [ "description", `Null ] in
  Alcotest.(check bool) "update with null description succeeds" true ok;
  Alcotest.(check string) "null description is kept" "original text"
    (stored_description ());
  let ok, _ = update [ "description", `String "replacement text" ] in
  Alcotest.(check bool) "update with new description succeeds" true ok;
  Alcotest.(check string) "new description replaces the old one" "replacement text"
    (stored_description ());
  let ok, _ = update [ "description", `String "" ] in
  Alcotest.(check bool) "update with empty description succeeds" true ok;
  Alcotest.(check string) "empty description clears it" "" (stored_description ());
  let ok, _ = update [ "description", `String "again" ] in
  Alcotest.(check bool) "update sets description again" true ok;
  let ok, _ = update [ "description", `String "   " ] in
  Alcotest.(check bool) "update with blank description succeeds" true ok;
  Alcotest.(check string) "blank description clears it" "" (stored_description ());
  let ok, _ = update [ "description", `String "kept after rejection" ] in
  Alcotest.(check bool) "update sets description before rejection" true ok;
  let ok, message = update [ "description", `Int 5 ] in
  Alcotest.(check bool) "non-string description rejected" false ok;
  Alcotest.(check bool) "rejection names the description field" true
    (String_util.contains_substring message "description");
  Alcotest.(check string) "rejected update leaves description" "kept after rejection"
    (stored_description ())

let test_direct_board_reaction_binds_keeper_identity () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String "reaction identity target"
         ; "author", `String "post-author"
         ])
  in
  Alcotest.(check bool) "target post created" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created |> member "id" |> to_string)
  in
  let keeper_meta = make_keeper_meta ~name:"reaction-keeper" () in
  let reacted =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_reaction"
      ~args:
        (make_args
           [ "target_type", `String "post"
           ; "target_id", `String post_id
           ; "user_id", `String "spoofed-user"
           ; "emoji", `String "👍"
           ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check string) "reaction identity is runtime-owned" "reaction-keeper"
    Yojson.Safe.Util.(reacted |> member "user_id" |> to_string)

let test_model_visible_board_maintenance_dispatches_in_process () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let model_names = Keeper_tool_policy.keeper_model_tool_names () in
  (* Cleanup removes other authors' posts and is CanAdmin, so it stays on the
     operator surface; delete checks the author in its handler. *)
  Alcotest.(check bool) "cleanup descriptor is operator-only" false
    (List.mem "masc_board_cleanup" model_names);
  Alcotest.(check bool) "delete descriptor is model-visible" true
    (List.mem "masc_board_delete" model_names);
  let keeper_meta = make_keeper_meta ~name:"maintenance-keeper" () in
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String "in-process delete target"
         ; "author", `String keeper_meta.name
         ])
  in
  Alcotest.(check bool) "delete target created" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created |> member "id" |> to_string)
  in
  let delete_result =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_delete"
      ~args:
        (make_args
           [ "post_id", `String post_id; "author", `String "spoofed-author" ])
  in
  Alcotest.(check bool) "delete reaches its Board handler" true
    (String_util.contains_substring delete_result post_id);
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok _ -> Alcotest.fail "model-visible in-process delete left the post behind"
  | Error _ -> ()

(* task-1758/#39356: close/reopen admit the post author and configured
   Board moderators. Exercised through direct [Board_tool.handle_tool ~reader:Masc_board_handlers.Board_access.Operator]
   (no identity rewriting), so a mismatched actor tests the handler gate
   independently of the MCP/Keeper identity binding. *)
let test_masc_board_close_requires_the_post_author () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String "close-permission target"
         ; "author", `String "post-author"
         ])
  in
  Alcotest.(check bool) "close target created" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created |> member "id" |> to_string)
  in
  let denied =
    dispatch_result
      "masc_board_close"
      (make_args
         [ "post_id", `String post_id; "closed_by", `String "impostor" ])
  in
  Alcotest.(check bool) "close by a non-author fails" false
    (Tool_result.is_success denied);
  Alcotest.(check bool) "denial names Unauthorized" true
    (String_util.contains_substring (Tool_result.message denied) "Unauthorized");
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok post -> Alcotest.(check bool) "post stayed open after denied close" true
       (Option.is_none post.closed)
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let ok, closed_msg =
    dispatch
      "masc_board_close"
      (make_args
         [ "post_id", `String post_id
         ; "closed_by", `String "post-author"
         ; "summary", `String "closing this thread"
         ])
  in
  Alcotest.(check bool) "close by the real author succeeds" true ok;
  Alcotest.(check bool) "success message names the post" true
    (String_util.contains_substring closed_msg post_id);
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok post -> Alcotest.(check bool) "post is closed in memory" true
      (Option.is_some post.closed)
  | Error e -> Alcotest.fail (Board.show_board_error e)

let test_masc_board_configured_moderator_can_close_and_reopen () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post =
    match Board_dispatch.create_post ~author:"post-author"
            ~content:"moderated thread" ~post_kind:Board.Human_post () with
    | Ok post -> post
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
  in
  let post_id = Board.Post_id.to_string post.id in
  let close actor =
    dispatch_result "masc_board_close"
      (make_args
         [ "post_id", `String post_id
         ; "closed_by", `String actor
         ; "summary", `String "move discussion"
         ])
  in
  let reopen actor =
    dispatch_result "masc_board_reopen"
      (make_args [ "post_id", `String post_id; "reopened_by", `String actor ])
  in
  let write_config contents =
    let path =
      Config_dir_resolver.runtime_toml_path_for_base_path
        ~base_path:_test_base_path
    in
    Fs_compat.mkdir_p (Filename.dirname path);
    let channel = open_out path in
    Fun.protect ~finally:(fun () -> close_out channel)
      (fun () -> output_string channel contents)
  in
  Alcotest.(check bool) "default moderator can close" true
    (Tool_result.is_success (close "e-masc-the-leader"));
  Alcotest.(check bool) "default moderator can reopen" true
    (Tool_result.is_success (reopen "e-masc-the-leader"));
  write_config "[board]\nmoderators = [\" chosen-mod \"]\n";
  let former_default = close "e-masc-the-leader" in
  Alcotest.(check bool) "explicit config replaces default" false
    (Tool_result.is_success former_default);
  Alcotest.(check bool) "configured moderator can close" true
    (Tool_result.is_success (close "chosen-mod"));
  Alcotest.(check bool) "configured moderator can reopen" true
    (Tool_result.is_success (reopen "chosen-mod"));
  let stranger = close "stranger" in
  Alcotest.(check bool) "unconfigured keeper is refused" false
    (Tool_result.is_success stranger);
  Alcotest.(check bool) "refusal names the permission" true
    (String_util.contains_substring (Tool_result.message stranger)
       "not author or configured Board moderator");
  write_config "[board]\nmoderators = []\n";
  Alcotest.(check bool) "empty list disables moderator tier" false
    (Tool_result.is_success (close "e-masc-the-leader"));
  write_config "[board]\nmoderators = \"chosen-mod\"\n";
  let invalid = close "chosen-mod" in
  Alcotest.(check bool) "invalid config cannot grant moderator access" false
    (Tool_result.is_success invalid);
  Alcotest.(check bool) "invalid config is named" true
    (String_util.contains_substring (Tool_result.message invalid)
       "board.moderators configuration");
  Alcotest.(check bool) "invalid config is a runtime failure" true
    (match invalid with
     | Tool_result.Failed { Tool_result.class_ = Tool_result.Runtime_failure; _ }
       -> true
     | _ -> false);
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok post -> Alcotest.(check bool) "refused closes leave post open" true
      (Option.is_none post.closed)
  | Error error -> Alcotest.fail (Board.show_board_error error)

(* task-1758/#39356: a close must carry a non-empty summary. The tool
   boundary refuses a blank summary, and the storage boundary refuses it on
   its own, so the dashboard route shares the rule. A close without
   successor_id records that no post continues the thread. *)
let test_masc_board_close_requires_summary () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String "close-summary target"
         ; "author", `String "post-author"
         ])
  in
  Alcotest.(check bool) "close-summary target created" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created |> member "id" |> to_string)
  in
  let blank_ok, blank =
    dispatch "masc_board_close"
      (make_args
         [ "post_id", `String post_id
         ; "closed_by", `String "post-author"
         ; "summary", `String "   "
         ])
  in
  Alcotest.(check bool) "close with a blank summary is refused" false blank_ok;
  Alcotest.(check bool) "blank-summary message names the summary" true
    (String_util.contains_substring blank "summary");
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok post -> Alcotest.(check bool) "post stayed open after the refused close" true
       (Option.is_none post.closed)
   | Error e -> Alcotest.fail (Board.show_board_error e));
  (* The storage boundary refuses a blank summary on its own, so the
     dashboard route cannot bypass the rule. *)
  (match
     Board_votes.set_closed (Board.global ()) ~post_id ~closed_by:"post-author"
       ~successor:Board.No_successor ~summary:"  " ()
   with
   | Ok () -> Alcotest.fail "storage boundary must refuse a blank summary"
   | Error (Board.Validation_error _) -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  List.iter
    (fun (label, successor_id) ->
      let ok, _ =
        dispatch
          "masc_board_close"
          (make_args
             [ "post_id", `String post_id
             ; "closed_by", `String "post-author"
             ; "summary", `String "done"
             ; "successor_id", successor_id
             ])
      in
      Alcotest.(check bool) ("close rejects " ^ label) false ok;
      match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
      | Ok post -> Alcotest.(check bool) "post remains open" true (Option.is_none post.closed)
      | Error e -> Alcotest.fail (Board.show_board_error e))
    [ "an empty successor_id", `String ""
    ; "a null successor_id", `Null
    ; "a numeric successor_id", `Int 42
    ];
  let ok, _ =
    dispatch
      "masc_board_close"
      (make_args
         [ "post_id", `String post_id
         ; "closed_by", `String "post-author"
         ; "summary", `String "done, no successor"
         ])
  in
  Alcotest.(check bool) "close without successor_id succeeds" true ok;
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok post ->
    (match post.closed with
     | None -> Alcotest.fail "close without successor_id must close the post"
     | Some c ->
       Alcotest.(check bool) "close without successor_id names no successor" true
         (Option.is_none c.successor_id))
  | Error e -> Alcotest.fail (Board.show_board_error e)

let test_masc_board_reopen_requires_the_post_author () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String "reopen-permission target"
         ; "author", `String "post-author"
         ])
  in
  Alcotest.(check bool) "reopen target created" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created |> member "id" |> to_string)
  in
  (match
     Board_votes.set_closed (Board.global ()) ~post_id ~closed_by:"post-author"
       ~successor:Board.No_successor ~summary:"closing to test reopen" ()
   with
   | Ok () -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let denied =
    dispatch_result
      "masc_board_reopen"
      (make_args
         [ "post_id", `String post_id; "reopened_by", `String "impostor" ])
  in
  Alcotest.(check bool) "reopen by a non-author fails" false
    (Tool_result.is_success denied);
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok post -> Alcotest.(check bool) "post stayed closed after denied reopen" true
       (Option.is_some post.closed)
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let ok, reopened_msg =
    dispatch
      "masc_board_reopen"
      (make_args
         [ "post_id", `String post_id; "reopened_by", `String "post-author" ])
  in
  Alcotest.(check bool) "reopen by the real author succeeds" true ok;
  Alcotest.(check bool) "success message names the post" true
    (String_util.contains_substring reopened_msg post_id);
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok post -> Alcotest.(check bool) "post is open again in memory" true
      (Option.is_none post.closed)
  | Error e -> Alcotest.fail (Board.show_board_error e)

let test_keeper_board_dispatch_uses_typed_tool_names () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let keeper_meta = make_keeper_meta ~name:"typed-keeper" () in
  let fake =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_fake"
      ~args:(make_args [])
  in
  Alcotest.(check bool) "fake board name rejected" true
    (String_util.contains_substring fake "unknown_board_tool");
  let comment_vote =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_comment_vote"
      ~args:(make_args [ ("comment_id", `String ""); ("direction", `String "up") ])
  in
  Alcotest.(check bool) "typed comment vote reaches board handler" true
    (String_util.contains_substring comment_vote "comment_id required");
  Alcotest.(check bool) "typed comment vote is not unknown" false
    (String_util.contains_substring comment_vote "unknown_board_tool");
  let curation =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_curation_read"
      ~args:(make_args [])
  in
  let curation_error body =
    Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "error_code" |> to_string)
  in
  Alcotest.(check string) "Keeper curation read is refused before submission"
    "permission_denied" (curation_error curation);
  let curation_submit =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_curation_submit"
      ~args:
        (make_args
           [
             ("summary", `String "Two active threads need routing.");
             ("ordering", `List [ `String "p-1"; `String "p-2" ]);
             ("highlights", `List [ `String "p-1" ]);
             ("tag_suggestions",
              `List
                [
                  `Assoc
                    [
                      ("post_id", `String "p-1");
                      ("tags", `List [ `String "ops" ]);
                      ("rationale", `String "Operational thread");
                    ];
                ]);
             ("answer_matches",
              `List
                [
                  `Assoc
                    [
                      ("question_post_id", `String "p-1");
                      ("answer_post_id", `String "p-2");
                      ("score", `Float 0.8);
                      ("rationale", `String "Same issue");
                    ];
                ]);
             ("rationale", `String "Summarize active board activity");
             ("provenance", `Assoc [ ("source", `String "test") ]);
           ])
  in
  Alcotest.(check bool) "typed curation submit is not unknown" false
    (String_util.contains_substring curation_submit "unknown_board_tool");
  let submit_json = Yojson.Safe.from_string curation_submit in
  Alcotest.(check string) "keeper source injected for curation" "typed-keeper"
    Yojson.Safe.Util.(submit_json |> member "submitted_by" |> to_string);
  Alcotest.(check string) "curation summary persisted"
    "Two active threads need routing."
    Yojson.Safe.Util.(submit_json |> member "summary" |> to_string);
  let after_submission =
    Keeper_tool_board_runtime.handle_board_tool
      ~meta:keeper_meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_curation_read"
      ~args:(make_args [])
  in
  Alcotest.(check string) "Keeper gets the same refusal after its own submission"
    curation after_submission

let test_board_curation_read_empty_returns_json_null () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_curation_read" (make_args []) in
  Alcotest.(check bool) "curation read ok" true ok;
  Alcotest.(check string) "empty curation snapshot is JSON null" "null" body

let test_board_curation_submit_roundtrips_to_read () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let missing_ok, missing_body =
    dispatch "masc_board_curation_submit"
      (make_args [ ("rationale", `String "missing submitted_by") ])
  in
  Alcotest.(check bool) "raw submit requires submitted_by" false missing_ok;
  Alcotest.(check string) "missing submitted_by error" "submitted_by required"
    missing_body;
  let invalid_provenance_ok, invalid_provenance_body =
    dispatch "masc_board_curation_submit"
      (make_args
         [
           ("submitted_by", `String "curator");
           ("rationale", `String "provenance shape");
           ("provenance", `String "not-an-object");
         ])
  in
  Alcotest.(check bool) "raw submit rejects non-object provenance" false
    invalid_provenance_ok;
  Alcotest.(check bool) "invalid provenance error mentions object" true
    (String_util.contains_substring invalid_provenance_body "object");
  let ok, body =
    dispatch "masc_board_curation_submit"
      (make_args
         [
           ("submitted_by", `String "curator");
           ("model", `String " test-model ");
           ("summary", `String " Board has one high-priority routing item. ");
           ("ordering", `List [ `String " p-7 "; `String " "; `String "" ]);
           ("highlights", `List [ `String " p-7 "; `String " " ]);
           ("tag_suggestions",
            `List
              [
                `Assoc
                  [
                    ("post_id", `String "p-7");
                    ("tags", `List [ `String "routing"; `String "ops" ]);
                    ("rationale", `String "Needs owner routing");
                  ];
              ]);
           ("answer_matches",
            `List
              [
                `Assoc
                  [
                    ("question_post_id", `String "p-7");
                    ("answer_post_id", `String "p-8");
                    ("score", `String " 0.9 ");
                    ("rationale", `String "Direct answer candidate");
                  ];
              ]);
           ("rationale", `String "Useful routing snapshot");
           ("provenance", `Assoc [ ("source", `String "unit-test") ]);
         ])
  in
  Alcotest.(check bool) "curation submit ok" true ok;
  let submitted = Yojson.Safe.from_string body in
  Alcotest.(check string) "submitted_by persisted" "curator"
    Yojson.Safe.Util.(submitted |> member "submitted_by" |> to_string);
  Alcotest.(check bool) "model omitted from board curation contract" true
    Yojson.Safe.Util.(submitted |> member "model" = `Null);
  Alcotest.(check string) "summary persisted"
    "Board has one high-priority routing item."
    Yojson.Safe.Util.(submitted |> member "summary" |> to_string);
  Alcotest.(check (list string)) "ordering trims and drops blanks" [ "p-7" ]
    Yojson.Safe.Util.(submitted |> member "ordering" |> to_list |> List.map to_string);
  Alcotest.(check (list string)) "highlights trim and drop blanks" [ "p-7" ]
    Yojson.Safe.Util.(submitted |> member "highlights" |> to_list |> List.map to_string);
  Alcotest.(check bool) "health score omitted from board curation contract" true
    Yojson.Safe.Util.(submitted |> member "health_score" = `Null);
  Alcotest.(check bool) "health components omitted from board curation contract" true
    Yojson.Safe.Util.(submitted |> member "health_components" = `Null);
  let answer_match =
    Yojson.Safe.Util.(submitted |> member "answer_matches" |> to_list |> List.hd)
  in
  Alcotest.(check (float 0.0001)) "string answer score parsed" 0.9
    Yojson.Safe.Util.(answer_match |> member "score" |> to_float);
  let read_ok, read_body = dispatch "masc_board_curation_read" (make_args []) in
  Alcotest.(check bool) "curation read after submit ok" true read_ok;
  let read_json = Yojson.Safe.from_string read_body in
  Alcotest.(check string) "read returns latest id"
    Yojson.Safe.Util.(submitted |> member "id" |> to_string)
    Yojson.Safe.Util.(read_json |> member "id" |> to_string);
  Alcotest.(check string) "read returns latest summary"
    "Board has one high-priority routing item."
    Yojson.Safe.Util.(read_json |> member "summary" |> to_string)

(* A fake terminal-notifier, the only program on PATH for the length of [f]:
   it appends each argument it was started with to [argv_file], one per line. *)
let with_recording_notifier f =
  let dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-board-notifier-%d" (Unix.getpid ()))
  in
  remove_path dir;
  Unix.mkdir dir 0o700;
  let argv_file = Filename.concat dir "argv" in
  let notifier = Filename.concat dir "terminal-notifier" in
  Out_channel.with_open_bin notifier (fun channel ->
    Printf.fprintf channel
      "#!/bin/sh\nfor a in \"$@\"; do printf '%%s\\n' \"$a\"; done >> '%s'\nexit 0\n"
      argv_file);
  Unix.chmod notifier 0o700;
  let previous = Sys.getenv "PATH" in
  Unix.putenv "PATH" dir;
  Fun.protect
    ~finally:(fun () -> Unix.putenv "PATH" previous; remove_path dir)
    (fun () ->
      f (fun () ->
        if Sys.file_exists argv_file
        then In_channel.with_open_bin argv_file In_channel.input_all
             |> String.split_on_char '\n'
        else []))

(* A post or comment sent in [body] is stored, and the SSE notification, the
   activity record and the mention that follow the write carry the stored
   text. They used to read the request's [content] by themselves, so a [body]
   write was announced with an empty text and its mention reached nobody. *)
let test_body_text_reaches_notification_activity_and_mention () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.fs env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing @@ fun () ->
  with_recording_notifier @@ fun notified_argv ->
  let state = Mcp_server.For_testing.create_state ~base_path:_test_base_path in
  let config = Mcp_server.workspace_config state in
  let agent_name = "body-writer" in
  let broadcasts = ref [] in
  Mcp_server.set_sse_callback state (fun ~about:_ json -> broadcasts := json :: !broadcasts);
  let runtime name arguments =
    match Mcp_tool_runtime_board.dispatch
        ~reader:Masc_board_handlers.Board_access.Operator ~config ~agent_name
        ~arguments ~state ~name with
    | Some result ->
      Alcotest.(check bool) name true (Tool_result.is_success result);
      result
    | None -> Alcotest.failf "%s was not routed" name
  in
  let open Yojson.Safe.Util in
  let broadcast_content ~type_ =
    match List.filter (fun json -> String.equal (json |> member "type" |> to_string) type_)
            !broadcasts with
    | [ json ] -> json |> member "content" |> to_string
    | found -> Alcotest.failf "%d %s notifications" (List.length found) type_
  in
  let activity_content operation =
    let kind = Event_kind.Board.to_string operation in
    match Activity_graph.list_events config ~after_seq:0 ~limit:10 ~kinds:[ kind ]
            ~keep:(fun (event : Activity_graph.event) ->
              event.actor = Some (Server_utils.board_actor_entity agent_name)) () with
    | [ event ] -> event.payload |> member "content" |> to_string
    | found -> Alcotest.failf "%d %s activity records" (List.length found) kind
  in
  let post_text = "@body-reader the post text travels in body" in
  let posted = runtime "masc_board_post"
    (make_args [ "body", `String post_text; "visibility", `String "public" ]) in
  let post_id = Tool_result.data posted |> member "id" |> to_string in
  Alcotest.(check string) "the board stores the body" post_text
    (Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id
     |> Result.get_ok).body;
  Alcotest.(check string) "the post notification carries the stored text" post_text
    (broadcast_content ~type_:"masc/board_post");
  Alcotest.(check string) "the post activity record carries the stored text" post_text
    (activity_content Event_kind.Board.Posted);
  Alcotest.(check bool) "the post's mention is notified with the stored text" true
    (List.mem post_text (notified_argv ()));
  let comment_text = "@body-reader the comment text travels in body" in
  ignore (runtime "masc_board_comment"
    (make_args [ "post_id", `String post_id; "body", `String comment_text ]));
  Alcotest.(check string) "the comment notification carries the stored text" comment_text
    (broadcast_content ~type_:"board_comment");
  Alcotest.(check string) "the comment activity record carries the stored text" comment_text
    (activity_content Event_kind.Board.Commented);
  Alcotest.(check bool) "the comment's mention is notified with the stored text" true
    (List.mem comment_text (notified_argv ()))

let mcp_runtime_board_dispatch name args =
  let state = Mcp_server.For_testing.create_state ~base_path:_test_base_path in
  Mcp_tool_runtime_board.dispatch ~reader:Masc_board_handlers.Board_access.Operator ~config:(Mcp_server.workspace_config state)
    ~agent_name:"mcp-runtime-curator" ~arguments:args ~state ~name

let require_mcp_runtime_result name args =
  match mcp_runtime_board_dispatch name args with
  | Some result -> ((Tool_result.is_success result), (Tool_result.message result))
  | None -> Alcotest.failf "%s not routed by MCP runtime board dispatch" name

let test_committed_board_projection_failure_reaches_callers_as_completed () =
  with_eio @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let state = Mcp_server.For_testing.create_state ~base_path:_test_base_path in
  let config = Mcp_server.workspace_config state in
  (* A real storage fault, isolated from Board persistence: the activity store
     root is a regular file, so the projection cannot acquire its stream lock. *)
  let activity_path = Filename.concat (Workspace.masc_dir config) Activity_graph.store_dirname in
  Out_channel.with_open_bin activity_path (fun channel -> output_string channel "blocked activity store");
  let name = Tool_name.Board_name.to_string Tool_name.Board_name.Board_post in
  (* Posting defaults to internal, and only a Public post reaches the activity
     graph (mcp_tool_runtime_board.ml, public_created_post). This test needs the
     projection attempt to happen and fail, so the post asks to be Public. *)
  let arguments =
    `Assoc
      [ ("content", `String "A committed post survives projection failure")
      ; ("visibility", `String "public")
      ]
  in
  let request = Mcp_server_eio_call_request.decode
      (Some (`Assoc ["name", `String name; "arguments", arguments])) |> Result.get_ok in
  let observed = ref None and dispatches = ref 0 in
  let response = Mcp_server_eio_call_tool.handle_call_tool_eio
    ~execute_tool_eio:(fun ~sw:_ ~clock:_ ~workspace_scope:_ ?profile:_
      ?mcp_session_id:_ ?invocation_ref:_ ~bearer:_
      ?on_caller_resolved:_ state ~name ~arguments ->
      incr dispatches;
      let result = match Mcp_tool_runtime_board.dispatch ~reader:Masc_board_handlers.Board_access.Operator ~config ~state ~name ~arguments
          ~agent_name:"projection-caller" with
        | Some result -> result | None -> Alcotest.fail "Board route missing" in
      observed := Some result;
      result)
    ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
    ~broadcast_tools_list_changed:(fun () -> ()) ~bearer:Masc_test_deps.operator_principal
    ~sw ~clock:(Eio.Stdenv.clock env) state (`Int 1) request in
  let open Yojson.Safe.Util in
  let wire = member "result" response in
  Alcotest.(check bool) "actual MCP response does not invite a failed-tool retry" false
    (wire |> member "isError" |> to_bool);
  Alcotest.(check int) "MCP executes the committed mutation once" 1 !dispatches;
  let post_id = wire |> member "structuredContent" |> member "id" |> to_string in
  let post = Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id |> Result.get_ok in
  Alcotest.(check string) "authoritative Board reread retains the committed body"
    "A committed post survives projection failure" post.body;
  Alcotest.(check int) "the failed projection does not duplicate the Board post" 1
    (List.length (Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~author_filter:"projection-caller" ()));
  let metadata = wire |> member "_meta" |> member Mcp_server.tool_call_meta_key
      |> member "metadata" in
  let check_projection metadata =
    let projection = metadata |> member "activity_projection" in
    Alcotest.(check string) "caller receives the failed projection" "failed"
      (projection |> member "status" |> to_string);
    Alcotest.(check bool) "caller retains the actual storage error" true
      (String.length (projection |> member "error" |> to_string) > 0) in
  check_projection metadata;
  let result = Option.get !observed in
  match Tool_bridge.to_agent_core_typed_result result with
  | Error error -> Alcotest.fail error.Agent_core.Llm_provider.Types.message
  | Ok output ->
    Alcotest.(check string) "Agent-Core receives the unchanged committed result"
      (Tool_result.message result) output.Agent_core.Llm_provider.Types.content;
    check_projection (Option.get output.Agent_core.Llm_provider.Types._meta)

let test_board_activity_does_not_complete_tasks () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let state = Mcp_server.For_testing.create_state ~base_path:_test_base_path in
  let config = Mcp_server.workspace_config state in
  (* Metrics bind beneath an initialized workspace ownership root. *)
  ignore (Workspace.init config ~agent_name:None);
  let agent_name = "mcp-runtime-curator" in
  let metric = Metrics_store_eio.create_metric ~agent_id:agent_name ~task_id:"actual-task" ()
    |> fun metric -> Metrics_store_eio.complete_metric metric ~success:true () in
  (match Metrics_store_eio.record config metric with
   | Ok Metrics_store_eio.Written -> ()
   | Ok Enqueued -> Metrics_store_eio.flush_pending ()
   | Error error -> Alcotest.fail (Metrics_store_eio.record_error_to_string error));
  let check_task_records () =
    match Metrics_store_eio.get_recent config ~agent_id:agent_name ~days:1 with
    | Error error -> Alcotest.fail (Metrics_store_eio.read_error_to_string error)
    | Ok rows ->
        Alcotest.(check (list string)) "only the actual Task contributes"
          ["actual-task"] (List.map (fun (row : Metrics_store_eio.task_metric) -> row.task_id) rows)
  in
  let runtime name args =
    let result = match Mcp_tool_runtime_board.dispatch ~reader:Masc_board_handlers.Board_access.Operator ~config ~agent_name ~arguments:args
      ~state ~name with
      | Some result -> result
      | None -> Alcotest.failf "%s was not routed" name in
    Alcotest.(check bool) name true (Tool_result.is_success result);
    check_task_records ();
    result
  in
  let id result = Yojson.Safe.Util.(Tool_result.data result |> member "id" |> to_string) in
  (* Only a Public post reaches the activity graph (mcp_tool_runtime_board.ml
     public_created_post / public_post). Posting defaults to internal, so this
     test asks for Public where it counts Board actions as observable. *)
  let posted = runtime "masc_board_post"
    (make_args ["content", `String "A Board post is not a Task";
                "visibility", `String "public"]) |> id in
  let other_post = dispatch_result "masc_board_post"
    (make_args ["author", `String "other-author"; "content", `String "Discussion target";
                "visibility", `String "public"]) in
  Alcotest.(check bool) "other author's post created" true (Tool_result.is_success other_post);
  let post_id = id other_post in
  ignore (runtime "masc_board_comment"
    (make_args ["post_id", `String post_id; "content", `String "Discussion is Board activity"]));
  ignore (runtime "masc_board_vote"
    (make_args ["post_id", `String post_id; "direction", `String "up"]));
  let other_comment = dispatch_result "masc_board_comment"
    (make_args ["post_id", `String post_id; "author", `String "other-author";
      "content", `String "Another comment"]) in
  Alcotest.(check bool) "other author's comment created" true (Tool_result.is_success other_comment);
  let comment_id = id other_comment in
  ignore (runtime "masc_board_comment_vote"
    (make_args ["comment_id", `String comment_id; "direction", `String "up"]));
  let board = Event_kind.Board.to_string in
  let expected = [board Event_kind.Board.Posted, "post", posted;
    board Event_kind.Board.Commented, "post", post_id;
    board Event_kind.Board.Voted, "post", post_id;
    board Event_kind.Board.Voted, "comment", comment_id] in
  let events = Activity_graph.list_events config ~after_seq:0 ~limit:(List.length expected)
    ~kinds:(List.sort_uniq String.compare (List.map (fun (kind, _, _) -> kind) expected))
    ~keep:(fun (event : Activity_graph.event) ->
      event.actor = Some (Server_utils.board_actor_entity agent_name)) () in
  Alcotest.(check int) "all four Board actions remain observable" (List.length expected) (List.length events);
  List.iter (fun (kind, subject_kind, subject_id) ->
    Alcotest.(check bool) "actual Board subject and kind retained" true
      (List.exists (fun (event : Activity_graph.event) -> event.kind = kind
        && event.subject = Some (Activity_graph.entity ~kind:subject_kind subject_id)) events)) expected

let test_board_curation_mcp_runtime_routes_read_and_submit () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* The switch stays: [with_eio] scopes the fibers this test runs under. The
     clock binding existed only to reach [dispatch], which never read it. *)
  Eio.Switch.run @@ fun _sw ->
  let read_ok, read_body =
    require_mcp_runtime_result "masc_board_curation_read" (make_args [])
  in
  Alcotest.(check bool) "MCP runtime curation read ok" true read_ok;
  Alcotest.(check string) "MCP runtime curation read empty" "null" read_body;
  let submit_ok, submit_body =
    require_mcp_runtime_result "masc_board_curation_submit"
      (make_args
         [
           ("submitted_by", `String "mcp-runtime-curator");
           ("summary", `String "MCP runtime curation route works.");
           ("rationale", `String "Pin schema-to-dispatch curation routing");
         ])
  in
  Alcotest.(check bool) "MCP runtime curation submit ok" true submit_ok;
  let submitted = Yojson.Safe.from_string submit_body in
  (* #23489 routes curation_submit through [enforce_caller_identity]; the
     caller's name is stored verbatim — nothing is recovered from its shape. *)
  Alcotest.(check string) "MCP runtime submitted_by persisted"
    "mcp-runtime-curator"
    Yojson.Safe.Util.(submitted |> member "submitted_by" |> to_string);
  let read2_ok, read2_body =
    require_mcp_runtime_result "masc_board_curation_read" (make_args [])
  in
  Alcotest.(check bool) "MCP runtime curation read after submit ok" true read2_ok;
  Alcotest.(check string) "MCP runtime curation read after submit summary"
    "MCP runtime curation route works."
    Yojson.Safe.Util.(
      Yojson.Safe.from_string read2_body |> member "summary" |> to_string)

let test_post_create_accepts_automation_rejects_system () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok_auto, body_auto = dispatch "masc_board_post"
    (make_args
       [
         ("content", `String "automation attempt");
         ("author", `String "tester");
         ("post_kind", `String "automation");
       ])
  in
  Alcotest.(check bool) "automation accepted" true ok_auto;
  let receipt = parse_create_response_json body_auto in
  let stored = stored_post_json receipt in
  Alcotest.(check string) "post receipt gives the stored UTC creation time"
    (Board_tool_format.format_timestamp_absolute
       Yojson.Safe.Util.(stored |> member "created_at" |> to_number))
    Yojson.Safe.Util.(receipt |> member "created_at_iso" |> to_string);
  let ok_sys, body_sys = dispatch "masc_board_post"
    (make_args
       [
         ("content", `String "system attempt");
         ("author", `String "tester");
         ("post_kind", `String "system");
       ])
  in
  Alcotest.(check bool) "system rejected" false ok_sys;
  Alcotest.(check bool) "error mentions reserved" true
    (String_util.contains_substring body_sys "reserved")

let test_post_create_empty_content () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args [("content", `String ""); ("author", `String "tester")]) in
  (* Empty content: either rejected (ok=false) or accepted (ok=true) — verify consistent response *)
  Alcotest.(check bool) "response has body" true (String.length body > 0);
  if not ok then
    Alcotest.(check bool) "error mentions reason" true
      (String.length body > 0)

let test_post_create_empty_title_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args
       [ ("title", `String "   "); ("content", `String "Hello board");
         ("author", `String "tester") ]) in
  Alcotest.(check bool) "empty title rejected" false ok;
  Alcotest.(check bool) "error mentions title" true
    (String_util.contains_substring body "title" || String_util.contains_substring body "Title")

let test_post_create_missing_author_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args [("content", `String "Hello board")]) in
  Alcotest.(check bool) "missing author rejected" false ok;
  Alcotest.(check bool) "error mentions author" true
    (String_util.contains_substring body "author")

let test_post_create_anonymous_author_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args [("content", `String "Hello board"); ("author", `String "anonymous")]) in
  Alcotest.(check bool) "anonymous author rejected" false ok;
  Alcotest.(check bool) "error mentions author" true
    (String_util.contains_substring body "author")

let test_post_list_empty () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_list" (make_args []) in
  Alcotest.(check bool) "list ok" true ok;
  Alcotest.(check bool) "no posts msg" true
    (String.length body > 0)

let test_cleanup_clears_persisted_jsonl () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok1, _ =
    dispatch "masc_board_post"
      (make_args [ ("content", `String "persist me"); ("author", `String "tester") ])
  in
  Alcotest.(check bool) "create ok" true ok1;
  cleanup ();
  let ok2, body = dispatch "masc_board_list" (make_args []) in
  Alcotest.(check bool) "list ok after cleanup" true ok2;
  Alcotest.(check bool) "persisted content removed" false
    (String_util.contains_substring body "persist me")

let test_post_list_with_posts () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok1, _ = dispatch "masc_board_post"
    (make_args [("content", `String "Post 1"); ("author", `String "a")]) in
  Alcotest.(check bool) "create 1" true ok1;
  let ok2, _ = dispatch "masc_board_post"
    (make_args [("content", `String "Post 2"); ("author", `String "b")]) in
  Alcotest.(check bool) "create 2" true ok2;
  let ok, body = dispatch "masc_board_list"
    (make_args [("limit", `Int 10)]) in
  Alcotest.(check bool) "list ok" true ok;
  Alcotest.(check bool) "body has content" true
    (String.length body > 20)

let test_post_list_limit_clamping () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* Create 3 posts *)
  for _ = 1 to 3 do
    ignore (dispatch "masc_board_post"
      (make_args [("content", `String "x"); ("author", `String "a")]))
  done;
  let ok, body = dispatch "masc_board_list"
    (make_args [("limit", `Int 1)]) in
  Alcotest.(check bool) "list ok" true ok;
  (* With limit=1, should show only 1 post *)
  Alcotest.(check bool) "body has posts" true (String.length body > 0)

let test_post_list_sort_orders () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  ignore (dispatch "masc_board_post"
    (make_args [("content", `String "sort test"); ("author", `String "a")]));
  let sorts = ["hot"; "trending"; "recent"; "updated"; "discussed"] in
  List.iter (fun s ->
    let ok, body = dispatch "masc_board_list"
      (make_args [("sort_by", `String s)]) in
    Alcotest.(check bool) (Printf.sprintf "sort %s ok" s) true ok;
    Alcotest.(check bool) (Printf.sprintf "sort %s has content" s) true (String.length body > 0)
  ) sorts

let test_post_list_invalid_sort_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  ignore (dispatch "masc_board_post"
    (make_args [("content", `String "sort test"); ("author", `String "a")]));
  let ok, body = dispatch "masc_board_list"
    (make_args [("sort", `String "invalid_xyz")]) in
  Alcotest.(check bool) "invalid sort rejected" false ok;
  Alcotest.(check bool) "error mentions valid sorts" true
    (String_util.contains_substring body "invalid sort. Valid: hot, trending, recent, updated, discussed")

let test_post_list_filter_combinations () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  ignore (dispatch "masc_board_post"
    (make_args [("content", `String "human"); ("author", `String "human-author")]));
  ignore (Board_dispatch.create_post ~author:"dashboard-harness-bot"
            ~content:"automation" ~visibility:Board.Internal ~ttl_hours:1
            ~hearth:"dashboard-harness" ~post_kind:Board.Automation_post ());
  ignore (Board_dispatch.create_post ~author:"dm-keeper" ~content:"keeper"
            ~post_kind:Board.Automation_post
            ~meta_json:(`Assoc [ ("source", `String "masc_board_post") ]) ());
  ignore (Board_dispatch.create_post ~author:"keeper-alert-bot" ~content:"system"
            ~post_kind:Board.System_post ());
  let ok1, body1 = dispatch "masc_board_list"
    (make_args [("exclude_system", `Bool true)]) in
  let ok2, body2 = dispatch "masc_board_list"
    (make_args [("exclude_automation", `Bool true)]) in
  let ok3, body3 = dispatch "masc_board_list"
    (make_args [("exclude_system", `Bool true); ("exclude_automation", `Bool true)]) in
  Alcotest.(check bool) "exclude_system ok" true ok1;
  Alcotest.(check bool) "exclude_automation ok" true ok2;
  Alcotest.(check bool) "exclude both ok" true ok3;
  Alcotest.(check bool) "exclude_system hides system" false
    (String_util.contains_substring body1 "keeper-alert-bot");
  Alcotest.(check bool) "exclude_system keeps keeper" true
    (String_util.contains_substring body1 "dm-keeper");
  Alcotest.(check bool) "exclude_automation keeps system" true
    (String_util.contains_substring body2 "keeper-alert-bot");
  Alcotest.(check bool) "exclude_automation hides keeper" false
    (String_util.contains_substring body2 "dm-keeper");
  Alcotest.(check bool) "exclude_automation hides harness" false
    (String_util.contains_substring body2 "dashboard-harness-bot");
  Alcotest.(check bool) "exclude both keeps human" true
    (String_util.contains_substring body3 "human-author");
  Alcotest.(check bool) "exclude both hides keeper" false
    (String_util.contains_substring body3 "dm-keeper");
  Alcotest.(check bool) "exclude both hides harness" false
    (String_util.contains_substring body3 "dashboard-harness-bot")

let test_dispatch_delete_success () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let _ok, body = dispatch "masc_board_post"
    (make_args [("content", `String "to be deleted"); ("author", `String "tester")]) in
  let post_id =
    parse_create_response_json body
    |> Yojson.Safe.Util.member "id"
    |> Yojson.Safe.Util.to_string
  in
  let ok_del, msg_del =
    dispatch
      "masc_board_delete"
      (make_args [ ("post_id", `String post_id); ("author", `String "tester") ])
  in
  Alcotest.(check bool) "delete ok" true ok_del;
  Alcotest.(check bool) "delete msg contains id" true
    (String_util.contains_substring msg_del post_id)

let test_dispatch_delete_not_found () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body =
    dispatch
      "masc_board_delete"
      (make_args [ ("post_id", `String "nonexistent-id"); ("author", `String "tester") ])
  in
  Alcotest.(check bool) "delete not found" false ok;
  Alcotest.(check bool) "error message present" true
    (String_util.contains_substring body "Post not found" || String_util.contains_substring body "nonexistent-id")

let test_dispatch_delete_empty_id () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_delete"
    (make_args [("post_id", `String "")]) in
  Alcotest.(check bool) "empty id rejected" false ok;
  Alcotest.(check bool) "error mentions required" true
    (String_util.contains_substring body "required")

let test_dispatch_post_update_success () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let _ok, body =
    dispatch "masc_board_post"
      (make_args
         [ ("content", `String "original tool body")
         ; ("author", `String "edit-tool-author")
         ])
  in
  let post_id =
    parse_create_response_json body
    |> Yojson.Safe.Util.member "id"
    |> Yojson.Safe.Util.to_string
  in
  let ok_edit, msg_edit =
    dispatch "masc_board_post_update"
      (make_args
         [ ("post_id", `String post_id)
         ; ("author", `String "edit-tool-author")
         ; ("content", `String "edited tool body")
         ])
  in
  Alcotest.(check bool) "edit ok" true ok_edit;
  (* The title is re-derived from the first line of the new text, so the text
     is looked for as the [body] field and not as a substring. *)
  let edited = parse_create_response_json msg_edit in
  Alcotest.(check bool) "the edit answer leaves out the text it was sent" true
    Yojson.Safe.Util.(edited |> member "body" = `Null);
  Alcotest.(check bool) "the edit answer leaves out the meta" true
    Yojson.Safe.Util.(edited |> member "meta" = `Null);
  Alcotest.(check string) "the edit answer names the post" post_id
    Yojson.Safe.Util.(edited |> member "id" |> to_string);
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok post -> Alcotest.(check string) "edit persisted" "edited tool body" post.body)

let test_dispatch_post_update_rejects_non_owner () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let _ok, body =
    dispatch "masc_board_post"
      (make_args
         [ ("content", `String "owned tool body"); ("author", `String "tool-owner") ])
  in
  let post_id =
    parse_create_response_json body
    |> Yojson.Safe.Util.member "id"
    |> Yojson.Safe.Util.to_string
  in
  let ok_edit, _msg =
    dispatch "masc_board_post_update"
      (make_args
         [ ("post_id", `String post_id)
         ; ("author", `String "tool-intruder")
         ; ("content", `String "hijacked tool body")
         ])
  in
  Alcotest.(check bool) "non-owner edit rejected" false ok_edit;
  (* the rejected edit must not touch the stored content *)
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error e -> Alcotest.fail (Board.show_board_error e)
   | Ok post ->
     Alcotest.(check string) "original preserved on rejected edit" "owned tool body"
       post.body)

let test_dispatch_post_update_transfers_author () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let _ok, body =
    dispatch "masc_board_post"
      (make_args
         [ ("content", `String "transfer tool body")
         ; ("author", `String "tool-transfer-owner")
         ])
  in
  let post_id =
    parse_create_response_json body
    |> Yojson.Safe.Util.member "id"
    |> Yojson.Safe.Util.to_string
  in
  let ok_edit, msg_edit =
    dispatch "masc_board_post_update"
      (make_args
         [ ("post_id", `String post_id)
         ; ("author", `String "tool-transfer-owner")
         ; ("content", `String "transferred tool body")
         ; ("new_author", `String "tool-transfer-next")
         ])
  in
  Alcotest.(check bool) "transfer edit ok" true ok_edit;
  Alcotest.(check bool) "edit msg contains new author" true
    (String_util.contains_substring msg_edit "tool-transfer-next");
  match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Error e -> Alcotest.fail (Board.show_board_error e)
  | Ok post ->
      Alcotest.(check string) "tool transfer author persisted"
        "tool-transfer-next"
        (Board.Agent_id.to_string post.author);
      Alcotest.(check string) "tool transfer content persisted"
        "transferred tool body" post.body

let test_dispatch_post_update_missing_id () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body =
    dispatch "masc_board_post_update"
      (make_args [ ("author", `String "x"); ("content", `String "y") ])
  in
  Alcotest.(check bool) "missing post_id rejected" false ok;
  Alcotest.(check bool) "error mentions required" true (String_util.contains_substring body "required")

let test_post_get_success () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_post"
    (make_args [("content", `String "Get me"); ("author", `String "tester")]) in
  Alcotest.(check bool) "create ok" true ok;
  let post_id =
    parse_create_response_json body
    |> Yojson.Safe.Util.member "id"
    |> Yojson.Safe.Util.to_string
  in
  Alcotest.(check bool) "post_id not empty" true (String.length post_id > 0);
  let ok2, body2 = dispatch "masc_board_post_get"
    (make_args [("post_id", `String post_id)]) in
  Alcotest.(check bool) "get ok" true ok2;
  Alcotest.(check bool) "get has content" true (String.length body2 > 0)

(* task-1758/#39356 completion criterion 4 (context-reviewer c-f8aa304f):
   masc_board_post_get's actual return path is Board_tool_format.format_post
   / format_post_compact, a text formatter -- not Board.post_to_yojson.
   Fixing the JSON encoder alone left this reader blind to closed state. *)
let test_post_get_shows_closed_state_and_successor () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post =
    match
      Board_dispatch.create_post ~author:"post-get-closer" ~content:"wrapping up"
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  let successor =
    match
      Board_dispatch.create_post ~author:"post-get-closer" ~content:"continues here"
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let successor_id = Board.Post_id.to_string successor.id in
  (match
     Board_votes.set_closed (Board.global ()) ~post_id ~closed_by:"post-get-closer"
       ~successor:(Board.Successor successor_id) ~summary:"moved to the successor" ()
   with
   | Ok () -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let ok, body = dispatch "masc_board_post_get" (make_args [ "post_id", `String post_id ]) in
  Alcotest.(check bool) "get ok on a closed post" true ok;
  Alcotest.(check bool) "get body names the closer" true
    (String_util.contains_substring body "closed by post-get-closer");
  Alcotest.(check bool) "get body names the successor" true
    (String_util.contains_substring body successor_id)

(* context-reviewer (c-794f38eba98997ee679167b4007a73fd): the first-page
   assertion above only exercises format_post (Comment_page.Latest /
   From_offset 0). A continued read (comment_offset > 0) takes the other
   formatter, format_post_compact, entirely -- confirm the closed marker
   survives that branch too, not just the one the first test happened to
   hit. *)
let test_post_get_continued_read_shows_closed_state () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post =
    match
      Board_dispatch.create_post ~author:"post-get-closer" ~content:"wrapping up"
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  for i = 1 to 3 do
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"commenter"
        ~content:(Printf.sprintf "comment %d" i) ()
    with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Board.show_board_error e)
  done;
  (match
     Board_votes.set_closed (Board.global ()) ~post_id ~closed_by:"post-get-closer"
       ~successor:Board.No_successor ~summary:"closing this thread" ()
   with
   | Ok () -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  let ok, body =
    dispatch "masc_board_post_get"
      (make_args [ "post_id", `String post_id; "comment_offset", `Int 1 ])
  in
  Alcotest.(check bool) "continued read ok on a closed post" true ok;
  Alcotest.(check bool) "continued-read compact header names the closer" true
    (String_util.contains_substring body "closed by post-get-closer")

let test_comment_intake_markers_differ () =
  let id_exn = function
    | Ok id -> id
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let closed =
    Board_tool_format.comment_intake_marker
      (Board.Closed_to_comments
         { closed_by = id_exn (Board.Agent_id.of_string "marker-closer")
         ; closed_at = 0.0
         ; successor_id = None
         ; summary = None
         })
  in
  let full =
    Board_tool_format.comment_intake_marker
      (Board.Comment_cap_reached { cap = Board.Limits.comment_count_cap })
  in
  Alcotest.(check string)
    "an open post carries no marker"
    ""
    (Board_tool_format.comment_intake_marker Board.Takes_comments);
  Alcotest.(check bool) "a closed post carries one" false (String.equal closed "");
  Alcotest.(check bool) "a full post carries one" false (String.equal full "");
  Alcotest.(check bool) "the two differ" false (String.equal closed full)

(* A full post is not closed, so nothing on the stored row says it refuses the
   next comment. Each read a Keeper takes before writing carries the marker the
   formatter gives the store's answer, in both header shapes, and none of them
   does one comment under the cap. *)
let test_board_reads_mark_a_post_at_the_comment_cap () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let query = "intake-marker-probe" in
  let post =
    match
      Board_dispatch.create_post ~author:"intake-reader" ~content:query
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  let add n =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        ~post_id ~author:"commenter" ~content:(Printf.sprintf "comment %d" n) ()
    with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let cap = Board.Limits.comment_count_cap in
  for n = 1 to cap - 1 do
    add n
  done;
  let marker =
    Board_tool_format.comment_intake_marker (Board.Comment_cap_reached { cap })
  in
  let reads =
    [ "get, newest page", "masc_board_post_get", [ "post_id", `String post_id ]
    ; ( "get, continued page"
      , "masc_board_post_get"
      , [ "post_id", `String post_id; "comment_offset", `Int 1 ] )
    ; "list, compact", "masc_board_list", [ "compact", `Bool true ]
    ; "list, full", "masc_board_list", [ "compact", `Bool false ]
    ; ( "search, compact"
      , "masc_board_search"
      , [ "query", `String query; "compact", `Bool true ] )
    ; ( "search, full"
      , "masc_board_search"
      , [ "query", `String query; "compact", `Bool false ] )
    ]
  in
  let check_reads ~marked =
    List.iter
      (fun (label, name, args) ->
         let ok, body = dispatch name (make_args args) in
         Alcotest.(check bool) (label ^ " ok") true ok;
         Alcotest.(check bool) (label ^ " lists the post") true
           (String_util.contains_substring body post_id);
         Alcotest.(check bool) (label ^ " carries the cap marker") marked
           (String_util.contains_substring body marker))
      reads
  in
  check_reads ~marked:false;
  add cap;
  check_reads ~marked:true

let create_post_with_comments ~count =
  let ok, body =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String (Printf.sprintf "Get comments %d" count)
         ; "author", `String (Printf.sprintf "tester-%d" count)
         ])
  in
  Alcotest.(check bool) "create ok" true ok;
  let post_id =
    parse_create_response_json body
    |> Yojson.Safe.Util.member "id"
    |> Yojson.Safe.Util.to_string
  in
  for i = 1 to count do
    let ok, _body =
      dispatch
        "masc_board_comment"
        (make_args
           [ "post_id", `String post_id
           ; "content", `String (Printf.sprintf "comment-%03d" i)
           ; "author", `String (Printf.sprintf "commenter-%03d" i)
           ])
    in
    Alcotest.(check bool) (Printf.sprintf "comment %d ok" i) true ok
  done;
  post_id

let post_get_args post_id args = make_args (("post_id", `String post_id) :: args)

let contains haystack needle = String_util.contains_substring haystack needle

(* A Keeper call on each lane: the official-client lane stores a result above
   the wire ceiling as a blob, the agent-core lane only above its own. *)
let official_client_lane =
  Tool_output.Projected_for_model Tool_output.default_model_projection

let agent_core_lane =
  Tool_output.Projected_for_model Tool_output.agent_core_model_projection

(* A page as its reader gets it: [body] is the text the model reads, which is
   what a boundary measures, and the rest is the position the result carries
   beside it -- read back through its decoder, never parsed out of the text. *)
type page_view =
  { body : string
  ; thread : string
  ; offset : int
  ; returned : int
  ; total : int
  ; next_offset : int option
  }

let page_view_of ~body ~metadata =
  let position =
    match Board.Comment_page.Position.of_metadata metadata with
    | Some position -> position
    | None -> Alcotest.failf "the page carries no position: %s" body
  in
  let first_line =
    match String.index_opt body '\n' with
    | Some index -> String.sub body 0 index
    | None -> body
  in
  Alcotest.(check string)
    "the page's first line is the position, from the one printer"
    (Board.Comment_page.Position.line position)
    first_line;
  { body
  ; thread = body
  ; offset = position.Board.Comment_page.Position.offset
  ; returned = position.Board.Comment_page.Position.returned
  ; total = position.Board.Comment_page.Position.total
  ; next_offset = position.Board.Comment_page.Position.next_offset
  }

let read_page ~result_boundary ~label post_id args =
  let result =
    Board_tool.handle_tool ~reader:Masc_board_handlers.Board_access.Operator
      ~result_boundary
      "masc_board_post_get"
      (post_get_args post_id args)
  in
  Alcotest.(check bool) (label ^ " get ok") true (Tool_result.is_success result);
  page_view_of ~body:(Tool_result.message result) ~metadata:(Tool_result.metadata result)

let check_page ~label page ~offset ~returned ~total ~next_offset =
  Alcotest.(check int) (label ^ ": offset") offset page.offset;
  Alcotest.(check int) (label ^ ": returned") returned page.returned;
  Alcotest.(check int) (label ^ ": total") total page.total;
  Alcotest.(check (option int)) (label ^ ": next_offset") next_offset page.next_offset

(* Read the navigation the model actually sees, rather than deriving an
   earlier page from [offset] in the test. *)
let earlier_page_from_line body =
  let line = match String.index_opt body '\n' with
    | Some index -> String.sub body 0 index
    | None -> body in
  let needle = "Read earlier with comment_offset=" in
  let n = String.length needle in
  let rec find i =
    if i + n > String.length line
    then Alcotest.fail "the page gives no earlier-page instruction"
    else if String.equal (String.sub line i n) needle
    then i + n
    else find (i + 1)
  in
  let start = find 0 in
  let remaining = String.sub line start (String.length line - start) in
  try Scanf.sscanf remaining "%d and comment_limit=%d." (fun offset limit -> offset, limit)
  with Scanf.Scan_failure detail -> Alcotest.fail ("unreadable earlier-page instruction: " ^ detail)

let check_get_rejected ~label post_id args expected =
  let result = dispatch_result "masc_board_post_get" (post_get_args post_id args) in
  Alcotest.(check bool) (label ^ " is not a successful read") false
    (Tool_result.is_success result);
  check_failure_class (label ^ " needs a corrected call") (Some "workflow_rejection") result;
  Alcotest.(check bool)
    (label ^ ": " ^ expected)
    true
    (contains (Tool_result.message result) expected)

let add_comment_id ~post_id ?parent_id content =
  let parent_arg =
    match parent_id with
    | Some parent -> [ "parent_id", `String parent ]
    | None -> []
  in
  let ok, body =
    dispatch
      "masc_board_comment"
      (make_args
         ([ "post_id", `String post_id
          ; "content", `String content
          ; "author", `String "thread-reader"
          ]
          @ parent_arg))
  in
  Alcotest.(check bool) (content ^ " comment ok") true ok;
  parse_create_response_json body |> Yojson.Safe.Util.member "id" |> Yojson.Safe.Util.to_string

(* Every page from offset 0 until one names no next page, the way a caller
   continues. *)
let walk_thread ~result_boundary post_id =
  let rec walk offset pages =
    let label = Printf.sprintf "page at %d" offset in
    let page = read_page ~result_boundary ~label post_id [ "comment_offset", `Int offset ] in
    Alcotest.(check int) (label ^ " starts where it was asked") offset page.offset;
    Alcotest.(check bool) (label ^ " makes progress") true (page.returned > 0);
    let pages = pages @ [ page ] in
    match page.next_offset with
    | Some next ->
      Alcotest.(check int) (label ^ ": next_offset follows it") (offset + page.returned) next;
      walk next pages
    | None -> pages
  in
  walk 0 []

let long_comment_bytes = 1_500

let create_thread_of_long_comments ~count =
  let post_id = create_post_with_comments ~count:0 in
  let ids =
    List.init count (fun index ->
      add_comment_id
        ~post_id
        (Printf.sprintf "long-%03d %s" index (String.make long_comment_bytes 'x')))
  in
  post_id, ids

let test_post_get_comment_pages_carry_their_range () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* 99, not 105: task-1758/#39356 scope extension caps a post at
     [Board.Limits.comment_count_cap] (100) live comments, so this fixture
     stays one comment under the cap while keeping the same shape -- two
     full 50-item pages would overrun it, a small tail page past them,
     and an explicit end-of-thread read past the last comment. *)
  let post_id = create_post_with_comments ~count:99 in
  let read ~label args =
    read_page ~result_boundary:Tool_output.Sent_to_client ~label post_id args
  in
  let default_page = read ~label:"default page" [] in
  check_page
    ~label:"default page"
    default_page
    ~offset:79
    ~returned:20
    ~total:99
    ~next_offset:None;
  Alcotest.(check bool)
    "header counts the thread it pages"
    true
    (contains default_page.thread "[99 replies]");
  let rec read_older page seen =
    let indices = List.init page.returned (fun index -> page.offset + index + 1) in
    List.iter
      (fun index ->
         Alcotest.(check bool)
           (Printf.sprintf "page carries comment %03d" index)
           true
           (contains page.body (Printf.sprintf "comment-%03d" index)))
      indices;
    let seen = indices @ seen in
    if page.offset = 0
    then seen
    else
      let offset, limit = earlier_page_from_line page.body in
      Alcotest.(check int) "older page ends before current page" page.offset
        (offset + limit);
      Alcotest.(check bool) "older navigation makes progress" true
        (offset < page.offset && limit > 0);
      let older =
        read ~label:"earlier page"
          [ "comment_offset", `Int offset; "comment_limit", `Int limit ]
      in
      Alcotest.(check int) "earlier hint selects its page" offset older.offset;
      Alcotest.(check int) "earlier hint does not overlap" limit older.returned;
      read_older older seen
  in
  Alcotest.(check (list int)) "latest-to-oldest navigation covers each comment once"
    (List.init 99 (fun index -> index + 1))
    (List.sort Int.compare (read_older default_page []));
  check_page
    ~label:"normal page advances"
    (read ~label:"normal page" [ "comment_offset", `Int 2; "comment_limit", `Int 2 ])
    ~offset:2
    ~returned:2
    ~total:99
    ~next_offset:(Some 4);
  check_page
    ~label:"final page"
    (read ~label:"final page" [ "comment_offset", `Int 94; "comment_limit", `Int 100 ])
    ~offset:94
    ~returned:5
    ~total:99
    ~next_offset:None;
  (* A reader that finished the thread asks at its end to learn whether
     anything new arrived. That is a page, not a failure: it names the
     thread's size, so it cannot read as a thread without comments. Past the
     end is still refused. *)
  let end_page = read ~label:"end of the thread" [ "comment_offset", `Int 99 ] in
  check_page
    ~label:"the end of the thread"
    end_page
    ~offset:99
    ~returned:0
    ~total:99
    ~next_offset:None;
  Alcotest.(check bool) "the end page names the thread's size" true
    (contains end_page.body "[no comments from offset 99: the thread has 99 now.]");
  Alcotest.(check bool) "the end page does not say the thread has no comments" false
    (contains end_page.body "No comments.");
  check_get_rejected
    ~label:"offset past the end"
    post_id
    [ "comment_offset", `Int 100 ]
    "the thread now has 99 comments, at offsets 0-98";
  check_get_rejected
    ~label:"negative offset"
    post_id
    [ "comment_offset", `Int (-1) ]
    "comment_offset must be 0 or greater";
  check_get_rejected
    ~label:"limit over max"
    post_id
    [ "comment_limit", `Int 999 ]
    "comment_limit must be between 1 and 100";
  check_get_rejected
    ~label:"zero limit"
    post_id
    [ "comment_limit", `Int 0 ]
    "comment_limit must be between 1 and 100";
  let small_post_id = create_post_with_comments ~count:2 in
  check_page
    ~label:"small thread in one page"
    (read_page ~result_boundary:Tool_output.Sent_to_client ~label:"small" small_post_id [])
    ~offset:0
    ~returned:2
    ~total:2
    ~next_offset:None;
  let empty_post_id = create_post_with_comments ~count:0 in
  let empty_page =
    read_page ~result_boundary:Tool_output.Sent_to_client ~label:"empty" empty_post_id []
  in
  check_page ~label:"empty thread" empty_page ~offset:0 ~returned:0 ~total:0 ~next_offset:None;
  Alcotest.(check bool) "empty thread says so" true (contains empty_page.thread "No comments.");
  check_get_rejected
    ~label:"offset into an empty thread"
    empty_post_id
    [ "comment_offset", `Int 1 ]
    "the thread has no comments"

(* The thread in the order a page reads it, oldest first. Comments made in the
   same instant are ordered by id, so the order is read back, not assumed. *)
let thread_comment_ids post_id =
  match Board_dispatch.get_post_and_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok (_post, comments) ->
    List.map (fun (comment : Board.comment) -> Board.Comment_id.to_string comment.id) comments
  | Error error -> Alcotest.failf "thread %s: %s" post_id (Board_tool.board_error_to_string error)

(* A reader that has seen a comment asks for what came after it, without
   knowing where it sits. 33% of the live reads returned only comments the
   same Keeper had already read (#39075). *)
let test_post_get_reads_after_a_seen_comment () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:12 in
  let ids = thread_comment_ids post_id in
  let id_at index = List.nth ids index in
  let read ~label args =
    read_page ~result_boundary:Tool_output.Sent_to_client ~label post_id args
  in
  let after_fifth = read ~label:"after the fifth" [ "after_comment_id", `String (id_at 4) ] in
  check_page
    ~label:"after the fifth"
    after_fifth
    ~offset:5
    ~returned:7
    ~total:12
    ~next_offset:None;
  Alcotest.(check bool) "the anchor is not read again" false
    (contains after_fifth.body (id_at 4));
  Alcotest.(check bool) "the comment after it is read" true
    (contains after_fifth.body (id_at 5));
  Alcotest.(check bool) "a read that continues names the post in one line" false
    (contains after_fifth.body "[12 replies]");
  check_page
    ~label:"after the fifth, three at a time"
    (read
       ~label:"after the fifth, limited"
       [ "after_comment_id", `String (id_at 4); "comment_limit", `Int 3 ])
    ~offset:5
    ~returned:3
    ~total:12
    ~next_offset:(Some 8);
  let nothing_new = read ~label:"after the newest" [ "after_comment_id", `String (id_at 11) ] in
  check_page
    ~label:"after the newest"
    nothing_new
    ~offset:12
    ~returned:0
    ~total:12
    ~next_offset:None;
  Alcotest.(check bool) "nothing new is the end page, which names the thread's size" true
    (contains nothing_new.body "[no comments from offset 12: the thread has 12 now.]");
  (* The same anchor on the next read returns only what arrived since. *)
  let newer = add_comment_id ~post_id "comment-013" in
  Alcotest.(check (option string)) "the new comment is the newest in the thread"
    (Some newer)
    (List.nth_opt (thread_comment_ids post_id) 12);
  let one_new = read ~label:"one new" [ "after_comment_id", `String (id_at 11) ] in
  check_page ~label:"one new comment" one_new ~offset:12 ~returned:1 ~total:13 ~next_offset:None;
  Alcotest.(check bool) "the new comment is the one read" true (contains one_new.body newer);
  check_get_rejected
    ~label:"an id this thread never had"
    post_id
    [ "after_comment_id", `String ("c-" ^ String.make 32 'a') ]
    "names no comment of";
  List.iter
    (fun (label, args, expected) -> check_get_rejected ~label post_id args expected)
    [ ( "an id no comment could have"
      , [ "after_comment_id", `String "c-placeholder" ]
      , "after_comment_id \"c-placeholder\" is not a comment id" )
    ; ( "an id that is not a string"
      , [ "after_comment_id", `Int 5 ]
      , "after_comment_id must be a string (got int)" )
    ; ( "an id beside an offset"
      , [ "after_comment_id", `String (id_at 4); "comment_offset", `Int 0 ]
      , "after_comment_id cannot be sent with comment_offset" )
    ]

(* A reader asks for its newest comments without first reading the count. The
   live ledger had 503 same-turn pairs of an offset-0 read followed by a read
   of the end (#39075); post_id alone opens the post with the body and the
   newest comments, so the first read is not needed. A comment_tail of 1 or
   more names where in the thread the read starts, so it returns the one-line
   post header and the comments; comment_tail=0 returns the body alone. *)
let test_post_get_reads_the_newest_comments () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:12 in
  let ids = thread_comment_ids post_id in
  let id_at index = List.nth ids index in
  let read ~label args =
    read_page ~result_boundary:Tool_output.Sent_to_client ~label post_id args
  in
  let newest = read ~label:"newest three" [ "comment_tail", `Int 3 ] in
  check_page ~label:"newest three" newest ~offset:9 ~returned:3 ~total:12 ~next_offset:None;
  Alcotest.(check bool) "the last three are read" true
    (List.for_all (contains newest.body) [ id_at 9; id_at 10; id_at 11 ]);
  Alcotest.(check bool) "the one before them is not" false (contains newest.body (id_at 8));
  Alcotest.(check bool) "a comment_tail read names the post in one line" false
    (contains newest.body "[12 replies]");
  Alcotest.(check bool) "the one line counts the thread" true
    (contains newest.body "12 replies)");
  let opened = read ~label:"post_id alone" [] in
  check_page ~label:"post_id alone" opened ~offset:0 ~returned:12 ~total:12 ~next_offset:None;
  Alcotest.(check bool) "post_id alone carries the post body" true
    (contains opened.body "[12 replies]");
  let from_start = read ~label:"offset zero" [ "comment_offset", `Int 0 ] in
  Alcotest.(check bool) "comment_offset=0 carries the post body" true
    (contains from_start.body "[12 replies]");
  check_page
    ~label:"a tail longer than the thread"
    (read ~label:"newest fifty" [ "comment_tail", `Int 50 ])
    ~offset:0
    ~returned:12
    ~total:12
    ~next_offset:None;
  (* comment_tail=0 reads the post body alone: 21 of 43 rejected
     masc_board_post_get calls on 2026-09-28 sent it (task-1820). *)
  let body_only = read ~label:"body only" [ "comment_tail", `Int 0 ] in
  check_page ~label:"body only" body_only ~offset:12 ~returned:0 ~total:12 ~next_offset:None;
  Alcotest.(check bool) "body only carries the post body" true
    (contains body_only.body "[12 replies]");
  Alcotest.(check bool) "body only carries no comment" false
    (List.exists (contains body_only.body) ids);
  let empty_post_id = create_post_with_comments ~count:0 in
  let empty =
    read_page
      ~result_boundary:Tool_output.Sent_to_client
      ~label:"newest of an empty thread"
      empty_post_id
      [ "comment_tail", `Int 5 ]
  in
  check_page ~label:"newest of an empty thread" empty ~offset:0 ~returned:0 ~total:0 ~next_offset:None;
  Alcotest.(check bool) "an empty thread says so" true (contains empty.body "No comments.");
  List.iter
    (fun (label, args, expected) -> check_get_rejected ~label post_id args expected)
    [ "negative", [ "comment_tail", `Int (-1) ], "comment_tail must be between 0 and 100 (got -1)"
    ; "over the page cap", [ "comment_tail", `Int 101 ], "comment_tail must be between 0 and 100 (got 101)"
    ; ( "beside a default offset"
      , [ "comment_tail", `Int 3; "comment_offset", `Int 0 ]
      , "comment_tail cannot be sent with comment_offset" )
    ; ( "beside a limit"
      , [ "comment_tail", `Int 3; "comment_limit", `Int 3 ]
      , "comment_tail cannot be sent with comment_limit: comment_tail is already the number" )
    ; ( "beside an anchor"
      , [ "comment_tail", `Int 3; "after_comment_id", `String (id_at 4) ]
      , "comment_tail cannot be sent with after_comment_id" )
    ]

(* The newest comments end at the thread's end. When the lane's budget cuts
   the page, the oldest of them are left out, and the position line names
   where the page starts so the rest stays reachable by offset. *)
let test_post_get_newest_comments_cut_by_the_budget_keep_the_newest () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let comment_count = 30 in
  let post_id, _ids = create_thread_of_long_comments ~count:comment_count in
  let ids = thread_comment_ids post_id in
  let page =
    read_page
      ~result_boundary:official_client_lane
      ~label:"newest on the official-client lane"
      post_id
      [ "comment_tail", `Int comment_count ]
  in
  Alcotest.(check bool) "the budget cut the page" true
    (page.returned > 0 && page.returned < comment_count);
  check_page
    ~label:"a cut page of the newest"
    page
    ~offset:(comment_count - page.returned)
    ~returned:page.returned
    ~total:comment_count
    ~next_offset:None;
  Alcotest.(check bool) "the newest comment is on it" true
    (contains page.body (List.nth ids (comment_count - 1)));
  Alcotest.(check bool) "the oldest comment is not" false (contains page.body (List.nth ids 0));
  Alcotest.(check bool) "the page fits the lane" true
    (String.length page.body <= Tool_output.result_ceiling_bytes official_client_lane);
  (* A read that names no start carries the post body, which takes part of the
     same budget. Its page still ends at the newest comment and fits. *)
  let opened =
    read_page
      ~result_boundary:official_client_lane
      ~label:"opened on the official-client lane"
      post_id
      [ "comment_limit", `Int comment_count ]
  in
  Alcotest.(check bool) "the budget cut the opening page" true
    (opened.returned > 0 && opened.returned < comment_count);
  check_page
    ~label:"a cut opening page"
    opened
    ~offset:(comment_count - opened.returned)
    ~returned:opened.returned
    ~total:comment_count
    ~next_offset:None;
  Alcotest.(check bool) "the opening page carries the post body" true
    (contains opened.body (Printf.sprintf "[%d replies]" comment_count));
  Alcotest.(check bool) "the newest comment is on the opening page" true
    (contains opened.body (List.nth ids (comment_count - 1)));
  Alcotest.(check bool) "the opening page fits the lane" true
    (String.length opened.body <= Tool_output.result_ceiling_bytes official_client_lane)

(* A value that is present but is not a JSON integer is refused by name. It
   used to fall back to the default page, so a caller that sent null or 2.9
   read a page it had not asked for. *)
let test_post_get_refuses_page_arguments_that_are_not_integers () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:2 in
  List.iter
    (fun (label, args, expected) -> check_get_rejected ~label post_id args expected)
    [ "null limit", [ "comment_limit", `Null ], "comment_limit must be an integer (got null)"
    ; ( "string offset"
      , [ "comment_offset", `String "abc" ]
      , "comment_offset must be an integer (got string)" )
    ; ( "boolean offset"
      , [ "comment_offset", `Bool true ]
      , "comment_offset must be an integer (got bool)" )
    ; ( "fractional limit"
      , [ "comment_limit", `Float 2.9 ]
      , "comment_limit must be an integer (got float)" )
    ; ( "literal past the int range"
      , [ "comment_offset", `Intlit "99999999999999999999999" ]
      , "comment_offset must be an integer this server can hold" )
    ; ( "float past the int range"
      , [ "comment_offset", `Float 1e30 ]
      , "comment_offset must be an integer this server can hold" )
    ]

(* What the model reads is the thread. A page whose data was a JSON object
   reached the model as that object on one line, thread text and all, which is
   the escaped wrapper this tool exists to avoid. The bridge is the path a
   Keeper's result takes, so the check runs through it. *)
let test_post_get_reaches_the_model_as_text () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:3 in
  let result =
    Board_tool.handle_tool ~reader:Masc_board_handlers.Board_access.Operator
      ~result_boundary:official_client_lane
      "masc_board_post_get"
      (post_get_args post_id [])
  in
  match
    Tool_bridge.to_agent_core_typed_result
      ~model_projection:Tool_output.default_model_projection
      result
  with
  | Error error ->
    Alcotest.failf "the bridge refused the page: %s" error.Agent_core.Llm_provider.Types.message
  | Ok output ->
    let content = output.Agent_core.Llm_provider.Types.content in
    Alcotest.(check bool)
      "the position is the first line the model reads"
      true
      (String.starts_with ~prefix:"[comments 0-2 of 3" content);
    Alcotest.(check bool) "the thread is drawn in lines" true (String.contains content '\n');
    Alcotest.(check bool)
      "no line arrives escaped"
      false
      (contains content "\\n");
    Alcotest.(check bool)
      "the model is not handed a JSON object"
      false
      (match Yojson.Safe.from_string content with
       | `Assoc _ -> true
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
       | exception Yojson.Json_error _ -> false);
    (match
       Board.Comment_page.Position.of_metadata
         output.Agent_core.Llm_provider.Types._meta
     with
     | Some position ->
       Alcotest.(check int)
         "the position rides beside the text"
         3
         position.Board.Comment_page.Position.total
     | None -> Alcotest.fail "the bridged result carries no page position")

(* A JSON number with no fractional part is an integer, and the tool-call
   validator lets it through, so the handler must read it the same way. *)
let test_post_get_accepts_an_integer_valued_float () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:4 in
  check_page
    ~label:"integer-valued float page"
    (read_page
       ~result_boundary:Tool_output.Sent_to_client
       ~label:"integer-valued float page"
       post_id
       [ "comment_offset", `Float 2.0; "comment_limit", `Float 2.0 ])
    ~offset:2
    ~returned:2
    ~total:4
    ~next_offset:None

(* On the official-client lane a thread whose comments do not fit one inline
   result arrives as pages that each do, chained by next_offset, and every
   comment is read exactly once. *)
let test_post_get_long_thread_pages_fit_inline_and_chain () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id, ids = create_thread_of_long_comments ~count:40 in
  let pages = walk_thread ~result_boundary:official_client_lane post_id in
  List.iter
    (fun page ->
       Alcotest.(check bool)
         (Printf.sprintf "page at %d fits the wire ceiling" page.offset)
         true
         (String.length page.body <= Common.max_tool_result_wire_bytes))
    pages;
  let seen =
    List.concat_map (fun page -> List.filter (contains page.thread) ids) pages
  in
  Alcotest.(check bool) "the thread took more than one page" true (List.length pages > 1);
  Alcotest.(check int) "no comment is read twice" (List.length ids) (List.length seen);
  Alcotest.(check (list string))
    "every comment is read"
    (List.sort String.compare ids)
    (List.sort String.compare seen)

(* The same thread is one page only where the reader carries it inline
   without crossing a wire: MASC owns the process boundary on the agent-core
   lane, so nothing spills below its own ceiling and cutting the thread at
   the official-client ceiling would only cost the Keeper extra calls. An MCP
   caller crosses the same wire as the official-client lane, and
   [Tool_output.Sent_to_client] resolves to the same ceiling as
   [default_model_projection] (#36556), so both page a large thread the same
   way instead of the MCP caller taking it whole. *)
let test_post_get_page_follows_the_lane_ceiling () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let comment_count = 30 in
  let post_id, _ids = create_thread_of_long_comments ~count:comment_count in
  let agent_core =
    read_page
      ~result_boundary:agent_core_lane
      ~label:"agent-core lane"
      post_id
      [ "comment_offset", `Int 0
      ; "comment_limit", `Int Board.Limits.max_comment_page_limit
      ]
  in
  check_page
    ~label:"agent-core lane"
    agent_core
    ~offset:0
    ~returned:comment_count
    ~total:comment_count
    ~next_offset:None;
  Alcotest.(check bool)
    "the agent-core page is larger than the wire ceiling"
    true
    (String.length agent_core.body > Common.max_tool_result_wire_bytes);
  Alcotest.(check bool)
    "and still inside the agent-core ceiling"
    true
    (String.length agent_core.body <= Common.max_agent_core_inline_result_bytes);
  let mcp_caller =
    read_page
      ~result_boundary:Tool_output.Sent_to_client
      ~label:"MCP caller"
      post_id
      [ "comment_offset", `Int 0
      ; "comment_limit", `Int Board.Limits.max_comment_page_limit
      ]
  in
  Alcotest.(check int) "MCP caller: offset" 0 mcp_caller.offset;
  Alcotest.(check int) "MCP caller: total" comment_count mcp_caller.total;
  Alcotest.(check bool)
    "the MCP caller's page fits the wire ceiling, like the official-client lane"
    true
    (String.length mcp_caller.body <= Common.max_tool_result_wire_bytes);
  Alcotest.(check bool)
    "the MCP caller needs more than one page for a thread this large, same ceiling as the \
     official-client lane"
    true
    (mcp_caller.returned < comment_count && Option.is_some mcp_caller.next_offset);
  Alcotest.(check bool)
    "the official-client lane needs more than one page"
    true
    (List.length (walk_thread ~result_boundary:official_client_lane post_id) > 1)

(* The Keeper board runtime pages by the projection it is handed, which is
   the one the bundle resolved for the lane running the call. *)
let test_keeper_board_read_pages_by_the_projection_it_is_given () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let comment_count = 30 in
  let post_id, _ids = create_thread_of_long_comments ~count:comment_count in
  let keeper_meta = make_keeper_meta ~name:"thread-reader-keeper" () in
  let read result_projection =
    let execution =
      Keeper_tool_board_runtime.handle_board_tool_with_outcome ~turn_ref:None
        ~meta:keeper_meta
        ~result_projection
        ~name:"masc_board_post_get"
        ~args:
          (post_get_args
             post_id
             [ "comment_offset", `Int 0
             ; "comment_limit", `Int Board.Limits.max_comment_page_limit
             ])
    in
    page_view_of
      ~body:execution.Keeper_tool_execution.raw_output
      ~metadata:execution.Keeper_tool_execution.metadata
  in
  check_page
    ~label:"agent-core projection"
    (read Tool_output.agent_core_model_projection)
    ~offset:0
    ~returned:comment_count
    ~total:comment_count
    ~next_offset:None;
  let official = read Tool_output.default_model_projection in
  Alcotest.(check bool)
    "the default projection stops the page early"
    true
    (Option.is_some official.next_offset);
  Alcotest.(check bool)
    "inside the wire ceiling"
    true
    (String.length official.body <= Common.max_tool_result_wire_bytes)

(* A comment larger than a page travels alone and whole; the projection then
   decides how it reaches the reader. The pages around it still fit. *)
let test_post_get_a_comment_larger_than_the_page_arrives_alone () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:0 in
  let before = add_comment_id ~post_id "before the large comment" in
  let large =
    add_comment_id
      ~post_id
      ("large " ^ String.make (Common.max_tool_result_wire_bytes + 1) 'y')
  in
  let after = add_comment_id ~post_id "after the large comment" in
  match walk_thread ~result_boundary:official_client_lane post_id with
  | [ first; middle; last ] ->
    Alcotest.(check bool) "the first page holds the comment before" true (contains first.thread before);
    Alcotest.(check int) "and only that one" 1 first.returned;
    Alcotest.(check bool) "the large comment is on its own page" true (contains middle.thread large);
    Alcotest.(check int) "alone" 1 middle.returned;
    Alcotest.(check bool)
      "whole, past the ceiling"
      true
      (String.length middle.body > Common.max_tool_result_wire_bytes);
    Alcotest.(check bool) "the last page holds the comment after" true (contains last.thread after)
  | pages -> Alcotest.failf "expected three pages, got %d" (List.length pages)

(* The body travels on the first page. When it alone passes the ceiling the
   page still carries one comment, so the read moves forward, and the pages
   after it name the post in one line and fit. *)
let test_post_get_a_body_larger_than_the_page_still_advances () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let body = String.make (Common.max_tool_result_wire_bytes + 1) 'b' in
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "title", `String "large body"; "content", `String body; "author", `String "tester" ])
  in
  Alcotest.(check bool) "create ok" true ok;
  let post_id =
    parse_create_response_json created |> Yojson.Safe.Util.member "id" |> Yojson.Safe.Util.to_string
  in
  let comment_count = 3 in
  for index = 1 to comment_count do
    ignore (add_comment_id ~post_id (Printf.sprintf "after-large-body-%d" index))
  done;
  match walk_thread ~result_boundary:official_client_lane post_id with
  | first :: rest ->
    Alcotest.(check bool) "the first page carries the body" true (contains first.thread body);
    Alcotest.(check int) "and one comment" 1 first.returned;
    Alcotest.(check int)
      "the pages after it carry the rest"
      (comment_count - 1)
      (List.fold_left (fun sum page -> sum + page.returned) 0 rest);
    List.iter
      (fun page ->
         Alcotest.(check bool)
           (Printf.sprintf "page at %d fits the wire ceiling" page.offset)
           true
           (String.length page.body <= Common.max_tool_result_wire_bytes))
      rest
  | [] -> Alcotest.fail "the thread returned no page"

(* The TTL sweep is the one thing that removes a comment from a live thread.
   An offset is a position, so a sweep between two reads moves the thread under
   it; the next page counts the thread as it is now, the old last offset reads
   as the new end, one past it is refused, and the sweep schedules its removal
   for the next flush. *)
let test_post_get_a_sweep_between_pages_shows_in_the_next_page () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let comment_count = 4 in
  let page_limit = 2 in
  let post_id = create_post_with_comments ~count:comment_count in
  check_page
    ~label:"before the sweep"
    (read_page
       ~result_boundary:Tool_output.Sent_to_client
       ~label:"before the sweep"
       post_id
       [ "comment_offset", `Int 0; "comment_limit", `Int page_limit ])
    ~offset:0
    ~returned:page_limit
    ~total:comment_count
    ~next_offset:(Some page_limit);
  let store = Board_dispatch.backend () in
  let oldest =
    match Board_dispatch.get_post_and_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Ok (_, oldest :: _) -> oldest
    | Ok (_, []) | Error _ -> Alcotest.fail "the thread has no comment to expire"
  in
  let comment_key = Board.Comment_id.to_string oldest.Board.id in
  (* Expired at epoch + 1s, then swept, the way the sweeper finds it. *)
  Hashtbl.replace store.Board.comments comment_key { oldest with Board.expires_at = 1.0 };
  store.Board.dirty_posts <- false;
  store.Board.dirty_comments <- false;
  Hashtbl.reset store.Board.dirty_post_ids;
  Hashtbl.reset store.Board.dirty_comment_ids;
  let _ : int * int = Board.sweep store in
  Alcotest.(check bool)
    "the sweep schedules the post for the next flush"
    true
    (store.Board.dirty_posts && Hashtbl.mem store.Board.dirty_post_ids post_id);
  Alcotest.(check bool)
    "and the removed comment"
    true
    (store.Board.dirty_comments && Hashtbl.mem store.Board.dirty_comment_ids comment_key);
  let remaining = comment_count - 1 in
  let next =
    read_page
      ~result_boundary:Tool_output.Sent_to_client
      ~label:"after the sweep"
      post_id
      [ "comment_offset", `Int page_limit; "comment_limit", `Int page_limit ]
  in
  Alcotest.(check int) "the next page counts the thread as it is now" remaining next.total;
  (* The old last offset is the new end: an empty page that counts the
     thread as it is now. One past it is refused. *)
  check_page
    ~label:"the old last offset"
    (read_page
       ~result_boundary:Tool_output.Sent_to_client
       ~label:"the old last offset"
       post_id
       [ "comment_offset", `Int remaining ])
    ~offset:remaining
    ~returned:0
    ~total:remaining
    ~next_offset:None;
  check_get_rejected
    ~label:"past the new end"
    post_id
    [ "comment_offset", `Int (remaining + 1) ]
    (Printf.sprintf
       "the thread now has %d comments, at offsets 0-%d"
       remaining
       (remaining - 1))

(* The deepest reply depth whose indentation still grows
   (Board_tool_format.max_comment_indent_depth). *)
let indent_cap_depth = 5

(* A reply chain deeper than the indentation cap is still drawn, so the page's
   count and its lines are the same set of comments. A reply whose place the
   indentation cannot show — past the cap, or with its parent on another page —
   names its parent. *)
let test_post_get_draws_replies_below_the_indent_cap () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:0 in
  let chain_depth = 8 in
  let root = add_comment_id ~post_id "depth-0" in
  let _, ids =
    List.fold_left
      (fun (parent, ids) depth ->
         let id =
           add_comment_id ~post_id ~parent_id:parent (Printf.sprintf "depth-%d" depth)
         in
         id, ids @ [ id ])
      (root, [ root ])
      (List.init chain_depth (fun index -> index + 1))
  in
  let total = chain_depth + 1 in
  let page = read_page ~result_boundary:Tool_output.Sent_to_client ~label:"deep thread" post_id [] in
  List.iter (fun id -> Alcotest.(check bool) (id ^ " is drawn") true (contains page.thread id)) ids;
  check_page ~label:"deep thread page" page ~offset:0 ~returned:total ~total ~next_offset:None;
  Alcotest.(check bool)
    "deep thread header"
    true
    (contains page.thread (Printf.sprintf "[%d replies]" total));
  (* A comment's own line opens its bracket with its id; a reply names it
     only after "reply to". *)
  let own_line_marker id = "[" ^ id in
  let line_of thread id =
    match
      List.find_opt
        (fun line -> contains line (own_line_marker id))
        (String.split_on_char '\n' thread)
    with
    | Some line -> line
    | None -> Alcotest.failf "%s has no line" id
  in
  List.iteri
    (fun depth id ->
       match depth with
       | 0 -> ()
       | _ ->
         let parent = List.nth ids (depth - 1) in
         Alcotest.(check bool)
           (Printf.sprintf "depth %d names its parent only past the indentation cap" depth)
           (depth > indent_cap_depth)
           (contains (line_of page.thread id) ("reply to " ^ parent)))
    ids;
  let continued_offset = 3 in
  let continued_limit = 2 in
  let continued =
    read_page
      ~result_boundary:Tool_output.Sent_to_client
      ~label:"page starting mid-chain"
      post_id
      [ "comment_offset", `Int continued_offset; "comment_limit", `Int continued_limit ]
  in
  let parent_of =
    List.mapi
      (fun depth id ->
         match depth with
         | 0 -> id, None
         | _ -> id, Some (List.nth ids (depth - 1)))
      ids
  in
  let drawn = List.filter (fun id -> contains continued.thread (own_line_marker id)) ids in
  Alcotest.(check int) "the continued page draws its comments" continued_limit (List.length drawn);
  let parent_off_page id =
    match List.assoc id parent_of with
    | Some parent -> not (List.mem parent drawn)
    | None -> false
  in
  Alcotest.(check bool)
    "the continued page holds a reply whose parent is on another page"
    true
    (List.exists parent_off_page drawn);
  List.iter
    (fun id ->
       match List.assoc id parent_of with
       | None -> ()
       | Some parent ->
         Alcotest.(check bool)
           (id ^ " names its parent only when the parent is not on the page")
           (parent_off_page id)
           (contains (line_of continued.thread id) ("reply to " ^ parent)))
    drawn

(* The header counts the comments the read returned, not the stored counter. *)
let test_post_get_header_counts_the_comments_it_read () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:3 in
  let store = Board_dispatch.backend () in
  let post = Hashtbl.find store.Board.posts post_id in
  let drifted_count = 999 in
  Hashtbl.replace store.Board.posts post_id { post with Board.reply_count = drifted_count };
  let page = read_page ~result_boundary:Tool_output.Sent_to_client ~label:"header" post_id [] in
  Alcotest.(check bool) "header" true (contains page.thread "[3 replies]");
  check_page ~label:"page" page ~offset:0 ~returned:3 ~total:3 ~next_offset:None

let test_post_get_not_found () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:0 in
  let last = String.length post_id - 1 in
  let wrong_id = String.sub post_id 0 last ^ (if post_id.[last] = '0' then "1" else "0") in
  let result = dispatch_result "masc_board_post_get"
    (make_args [("post_id", `String wrong_id)]) in
  Alcotest.(check bool) "lookup miss is not a successful read" false
    (Tool_result.is_success result);
  check_failure_class "wrong reference needs correction" (Some "workflow_rejection") result;
  Alcotest.(check string) "lookup miss does not invent deletion or expiry"
    ("Post not found: " ^ wrong_id
     ^ ". Use an id masc_board_list or masc_board_search returns; a guessed id \
        fails here.")
    (Tool_result.message result);
  let ok, _ = dispatch "masc_board_post_get"
    (make_args [("post_id", `String post_id)]) in
  Alcotest.(check bool) "correct source remains readable" true ok

(** {2 Group 4: Voting} *)

let test_vote_not_found () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let result =
    dispatch_result "masc_board_vote"
      (make_args
         [
           ("post_id", `String "missing");
           ("voter", `String "v");
           ("direction", `String "up");
         ])
  in
  let body = (Tool_result.message result) in
  Alcotest.(check bool) "vote on missing fails" false (Tool_result.is_success result);
  check_failure_class
    "missing post vote is workflow rejection"
    (Some "workflow_rejection")
    result;
  Alcotest.(check bool) "has error" true (String.length body > 0)

let test_vote_requires_explicit_direction () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* The direction is checked after the target exists. A missing post_id is
     refused by the access pre-check, which can say nothing about the
     direction, so the target has to be a real post and a real comment. *)
  let parent = dispatch_result "masc_board_post"
    (make_args [("author", `String "poster"); ("content", `String "vote direction")]) in
  let post_id = Yojson.Safe.Util.(Tool_result.data parent |> member "id" |> to_string) in
  let comment = dispatch_result "masc_board_comment"
    (make_args
       [ ("post_id", `String post_id); ("author", `String "poster")
       ; ("content", `String "comment for vote direction") ]) in
  let comment_id = Yojson.Safe.Util.(Tool_result.data comment |> member "id" |> to_string) in
  let empty_direction =
    dispatch_result
      "masc_board_vote"
      (make_args
         [
           ("post_id", `String post_id);
           ("voter", `String "v");
           ("direction", `String "");
         ])
  in
  Alcotest.(check bool) "empty direction rejected" false (Tool_result.is_success empty_direction);
  Alcotest.(check bool)
    "empty direction error"
    true
    (String_util.contains_substring
       ((Tool_result.message empty_direction))
       "invalid vote direction");
  let missing_direction =
    dispatch_result
      "masc_board_vote"
      (make_args [ ("post_id", `String post_id); ("voter", `String "v") ])
  in
  Alcotest.(check bool) "missing direction rejected" false (Tool_result.is_success missing_direction);
  check_failure_class
    "missing direction is workflow rejection"
    (Some "workflow_rejection")
    missing_direction;
  Alcotest.(check bool)
    "missing direction error"
    true
    (String_util.contains_substring
       ((Tool_result.message missing_direction))
       "vote direction required");
  let comment_missing_direction =
    dispatch_result
      "masc_board_comment_vote"
      (make_args [ ("comment_id", `String comment_id); ("voter", `String "v") ])
  in
  Alcotest.(check bool)
    "comment vote missing direction rejected"
    false
    (Tool_result.is_success comment_missing_direction);
  Alcotest.(check bool)
    "comment vote missing direction error"
    true
    (String_util.contains_substring
       ((Tool_result.message comment_missing_direction))
       "vote direction required")

(** {2 Group 5: Comment} *)

let test_comment_add_missing_post () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let result =
    dispatch_result "masc_board_comment"
      (make_args
         [
           ("post_id", `String "missing");
           ("content", `String "hi");
           ("author", `String "a");
         ])
  in
  let body = (Tool_result.message result) in
  Alcotest.(check bool) "comment on missing post fails" false (Tool_result.is_success result);
  check_failure_class
    "missing post comment is workflow rejection"
    (Some "workflow_rejection")
    result;
  Alcotest.(check bool) "has error" true (String.length body > 0)

let test_comment_add_missing_author_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* The post has to exist. A missing post_id is refused by the access
     pre-check before the write ever looks at the author, so it can say
     nothing about author validation. *)
  let parent = dispatch_result "masc_board_post"
    (make_args [("author", `String "poster"); ("content", `String "author check")]) in
  let post_id = Yojson.Safe.Util.(Tool_result.data parent |> member "id" |> to_string) in
  let ok, body = dispatch "masc_board_comment"
    (make_args [("post_id", `String post_id); ("content", `String "hi")]) in
  Alcotest.(check bool) "missing author rejected" false ok;
  Alcotest.(check bool) "error mentions author" true
    (String_util.contains_substring body "author")

let test_comment_add_anonymous_author_rejected () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let parent = dispatch_result "masc_board_post"
    (make_args [("author", `String "poster"); ("content", `String "anonymous check")]) in
  let post_id = Yojson.Safe.Util.(Tool_result.data parent |> member "id" |> to_string) in
  let ok, body = dispatch "masc_board_comment"
    (make_args
       [("post_id", `String post_id); ("content", `String "hi"); ("author", `String "anonymous")]) in
  Alcotest.(check bool) "anonymous author rejected" false ok;
  Alcotest.(check bool) "error mentions author" true
    (String_util.contains_substring body "author")

(* The write answers with where the comment landed. A reader that wrote a
   comment and wanted the replies after it used to count the offset itself and
   asked for the thread size plus one. The offset is the one
   [masc_board_post_get] takes, so reading at it returns the comment that was
   just written. *)
let test_comment_write_evidence_crosses_mcp_and_native_projection () =
  with_eio @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:1 in
  let parent =
    match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Ok [ comment ] -> comment
    | Ok _ -> Alcotest.fail "expected one persisted parent comment"
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  let parent_id = Board.Comment_id.to_string parent.id in
  let state = Mcp_server.For_testing.create_state ~base_path:_test_base_path in
  let config = Mcp_server.workspace_config state in
  let name = "masc_board_comment" in
  let arguments = make_args
      [ "post_id", `String post_id; "parent_id", `String parent_id
      ; "content", `String "a reply with durable Board identity"
      ; "author", `String "spoofed-author" ] in
  let request = Mcp_server_eio_call_request.decode
      (Some (`Assoc [ "name", `String name; "arguments", arguments ])) |> Result.get_ok in
  let observed = ref None in
  let response = Mcp_server_eio_call_tool.handle_call_tool_eio
      ~execute_tool_eio:(fun ~sw:_ ~clock:_ ~workspace_scope:_ ?profile:_
        ?mcp_session_id:_ ?invocation_ref:_ ~bearer:_
        ?on_caller_resolved:_ state ~name ~arguments ->
        let result = match Mcp_tool_runtime_board.dispatch
            ~reader:Masc_board_handlers.Board_access.Operator ~config ~state ~name ~arguments
            ~agent_name:"evidence-writer" with
          | Some result -> result
          | None -> Alcotest.fail "Board comment route missing" in
        observed := Some result;
        result)
      ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
      ~broadcast_tools_list_changed:(fun () -> ()) ~bearer:Masc_test_deps.operator_principal
      ~sw ~clock:(Eio.Stdenv.clock env) state (`Int 1) request in
  let result = match !observed with
    | Some result -> result
    | None -> Alcotest.fail "MCP never entered the Board writer" in
  let fact = match Board_tool_evidence.of_metadata (Tool_result.metadata result) with
    | Some (Ok fact) -> fact
    | Some (Error detail) -> Alcotest.fail detail
    | None -> Alcotest.fail "committed reply lost its producer evidence" in
  let reply_id = Yojson.Safe.Util.(Tool_result.data result |> member "id" |> to_string) in
  (match fact with
   | Board_tool_evidence.Comment_added value ->
     Alcotest.(check string) "actual post" post_id value.post_id;
     Alcotest.(check string) "actual reply" reply_id value.comment_id;
     Alcotest.(check (option string)) "actual parent" (Some parent_id) value.parent_id;
     Alcotest.(check string) "caller identity is bound before the write"
       "evidence-writer" value.author
   | Board_tool_evidence.Reaction_changed _ -> Alcotest.fail "reply became reaction evidence");
  let expected = Board_tool_evidence.to_yojson fact |> Yojson.Safe.to_string in
  let check_metadata label metadata =
    match Board_tool_evidence.of_metadata metadata with
    | Some (Ok fact) -> Alcotest.(check string) label expected
        (Board_tool_evidence.to_yojson fact |> Yojson.Safe.to_string)
    | Some (Error detail) -> Alcotest.fail detail
    | None -> Alcotest.fail (label ^ ": missing Board fact") in
  let open Yojson.Safe.Util in
  let wire = member "result" response in
  Alcotest.(check bool) "MCP reports the completed write" false
    (wire |> member "isError" |> to_bool);
  check_metadata "official-client MCP metadata retains the reply"
    (Some (wire |> member "_meta" |> member Mcp_server.tool_call_meta_key |> member "metadata"));
  (match Tool_bridge.to_agent_core_typed_result result with
   | Ok output -> check_metadata "native projection retains the same reply" output.Agent_core.Types._meta
   | Error error -> Alcotest.fail error.Agent_core.Types.message);
  match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
  | Ok comments ->
    Alcotest.(check int) "one parent and one committed reply" 2 (List.length comments);
    Alcotest.(check bool) "the evidence addresses the persisted reply" true
      (List.exists (fun (comment : Board.comment) ->
         String.equal (Board.Comment_id.to_string comment.id) reply_id
         && Option.map Board.Comment_id.to_string comment.parent_id = Some parent_id) comments)
  | Error error -> Alcotest.fail (Board.show_board_error error)

let test_native_board_evidence_survives_lost_output ~cancelled () =
  with_eio @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* [cleanup] wipes the ledger directory, but the index keeps a store handle
     per ledger directory in this process. A handle left from an earlier test
     still holds cursor rows whose continuity file is gone, and this test's
     first read then raises Continuity_unavailable instead of starting a fresh
     generation. Drop the handle so the read opens the wiped directory. *)
  Keeper_tool_call_index.forget_for_ledger
    ~ledger_dir:
      (Filename.concat
         (Workspace.masc_dir (Workspace.default_config _test_base_path))
         "tool_calls");
  let module Log = Keeper_tool_call_log in
  Keeper_registry.For_testing.clear ();
  Fun.protect ~finally:(fun () ->
    Keeper_execution_join.For_testing.clear ();
    Keeper_registry.For_testing.clear ();
    Log.reset_for_testing ()) @@ fun () ->
  Log.reset_for_testing ();
  Log.init ~base_path:_test_base_path ();
  let post_id = create_post_with_comments ~count:0 in
  let config = Workspace.default_config _test_base_path in
  let meta = make_keeper_meta ~name:"native-board-evidence" () in
  ignore (Keeper_registry.For_testing.register ~base_path:_test_base_path meta.name meta);
  Masc_test_deps.with_publication_recovery_registry
    ~sw ~fs:(Eio.Stdenv.fs env) ~registry_root:(Workspace.masc_dir config)
  @@ fun registry ->
  let publication_recovery =
    { Keeper_publication_recovery_availability.provider =
        Masc_test_deps.publication_recovery_provider registry
    ; keeper_name = meta.name } in
  let descriptor = match Keeper_tool_descriptor.all_descriptors ()
      |> List.find_opt (fun descriptor ->
        List.mem "masc_board_comment" (Keeper_tool_descriptor.keeper_model_names descriptor)) with
    | Some descriptor -> descriptor
    | None -> Alcotest.fail "Board comment descriptor missing" in
  let invocation = Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"board-lost-output" ~turn:1
      ~completion:Agent_core.Tool_contract.Continue_after_success
      ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1
                ; execution_mode = Agent_core.Tool_contract.Serial } in
  let input = make_args [ "post_id", `String post_id
                        ; "content", `String "the write completed before output was lost" ] in
  let handler = Keeper_tools_agent_core_handler.make_keeper_tool_handler_from_meta
      ~name:descriptor.internal_name ~descriptor ~model_name:"masc_board_comment"
      ~input_schema:descriptor.input_schema ~config ~meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"test")
      ~keeper_turn_id:(fun () -> Some 17) () in
  let result = handler ~agent_core_invocation:invocation input in
  Alcotest.(check bool) "the actual handler completed the Board write" true
    (Tool_result.is_success result);
  let expected = match Log.peek_board_action_evidence ~invocation () with
    | Some (Ok fact) -> Board_tool_evidence.to_yojson fact |> Yojson.Safe.to_string
    | Some (Error detail) -> Alcotest.fail detail
    | None -> Alcotest.fail "the native dispatch never retained the Board producer fact" in
  let output = Tool_bridge.to_agent_core_typed_result
      ~model_projection:(Tool_output.Inline_up_to { maximum_bytes = 1 }) result in
  (match output with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "the deliberately insufficient wire budget did not fail");
  let cell = Log.create_turn_ctx_cell () in
  Log.set_turn_context ~cell ~trace_id:"native-board-evidence-trace"
    ~keeper_turn_id:17 ~turn:1 ~turn_kind:Turn_record.Autonomous ();
  let hooks = Keeper_hooks_agent_core.make_hooks ~config ~meta_ref:(ref meta)
      ~turn_ctx_cell:cell ~trace_id:"native-board-evidence-trace" ~keeper_turn_id:17 () in
  if cancelled then
    (match hooks.Agent_core.Hooks.post_tool_use_failure with
     | None -> Alcotest.fail "native failure hook missing"
     | Some hook -> ignore (hook (Agent_core.Hooks.PostToolUseFailure
         { invocation; tool_name = "masc_board_comment"; input
         ; stage = Agent_core.Hooks.Cancelled_during_execution
         ; duration_ms = 1.; error = "cancelled after the producer returned" })))
  else
    (match hooks.Agent_core.Hooks.post_tool_use with
     | None -> Alcotest.fail "native completion hook missing"
     | Some hook -> ignore (hook (Agent_core.Hooks.PostToolUse
         { invocation; tool_name = "masc_board_comment"; input; output
         ; result_bytes = String.length (Tool_result.message result); duration_ms = 1. })));
  let row = match Log.read_recent ~keeper_name:meta.name () with
    | Ok [ row ] -> row
    | Ok _ -> Alcotest.fail "expected one exact native Board execution row"
    | Error (Log.Index_unavailable detail) -> Alcotest.fail detail in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the committed fact survives without wire metadata" expected
    (row |> member "board_action_evidence" |> Yojson.Safe.to_string);
  Alcotest.(check string) "producer completion is separate from delivery" "completed"
    (row |> member "disposition" |> to_string);
  Alcotest.(check string) "wire loss keeps its actual outcome"
    (if cancelled then "unknown" else "error") (row |> member "wire_outcome" |> to_string);
  Alcotest.(check int) "exact Keeper turn survives" 17 (row |> member "keeper_turn_id" |> to_int);
  Alcotest.(check bool) "commit acknowledgement releases the exact carrier" true
    (Option.is_none (Log.peek_board_action_evidence ~invocation ()))

let test_reaction_evidence_preserves_parent_and_removal () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:1 in
  let comment_id =
    match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Ok [ comment ] -> Board.Comment_id.to_string comment.id
    | Ok _ -> Alcotest.fail "expected one reaction target"
    | Error error -> Alcotest.fail (Board.show_board_error error) in
  let meta = make_keeper_meta ~name:"reaction-evidence-keeper" () in
  List.iter (fun expected_reacted ->
    let result = Keeper_tool_board_runtime.handle_board_tool_with_outcome ~turn_ref:None
        ~meta ~result_projection:Tool_output.default_model_projection
        ~name:"masc_board_reaction"
        ~args:(make_args [ "target_type", `String "comment"; "target_id", `String comment_id
                        ; "user_id", `String "spoofed-user"; "emoji", `String "👍" ]) in
    Alcotest.(check bool) "reaction write completed" true
      (result.disposition = Tool_result.Completed ());
    match Board_tool_evidence.of_metadata result.metadata with
    | Some (Ok (Board_tool_evidence.Reaction_changed value)) ->
      Alcotest.(check string) "parent comes from the original write" post_id value.post_id;
      Alcotest.(check bool) "target is a comment" true (value.target_type = Board.Reaction_comment);
      Alcotest.(check string) "exact target" comment_id value.target_id;
      Alcotest.(check string) "actor is runtime-bound" meta.name value.user_id;
      Alcotest.(check string) "exact reaction" "👍" value.emoji;
      Alcotest.(check bool) "add and remove remain different facts" expected_reacted value.reacted
    | Some (Ok (Board_tool_evidence.Comment_added _)) -> Alcotest.fail "reaction became comment evidence"
    | Some (Error detail) -> Alcotest.fail detail
    | None -> Alcotest.fail "reaction writer supplied no Board evidence") [ true; false ]

let test_comment_add_reports_its_position () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:2 in
  let result =
    dispatch_result
      "masc_board_comment"
      (make_args
         [ "post_id", `String post_id
         ; "content", `String "third-comment-text"
         ; "author", `String "commenter-003"
         ])
  in
  Alcotest.(check bool) "comment ok" true (Tool_result.is_success result);
  let written = parse_create_response_json (Tool_result.message result) in
  let int_field name = Yojson.Safe.Util.(written |> member name |> to_int) in
  Alcotest.(check int) "the third comment sits at offset 2" 2 (int_field "comment_offset");
  Alcotest.(check int) "the thread has three comments" 3 (int_field "comments_total");
  Alcotest.(check bool)
    "the unresolved list stays beside the position"
    true
    (Yojson.Safe.Util.member "unresolved" written <> `Null);
  let ok, page =
    dispatch
      "masc_board_post_get"
      (post_get_args post_id [ "comment_offset", `Int (int_field "comment_offset") ])
  in
  Alcotest.(check bool) "read at the reported offset ok" true ok;
  Alcotest.(check bool) "the page holds the new comment" true (contains page "third-comment-text");
  Alcotest.(check bool)
    "the page does not repeat the comment before it"
    false
    (contains page "comment-002")

(* A second writer's position counts the comment the first one wrote. *)
let test_comment_add_position_follows_the_thread () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:0 in
  let add author =
    let result =
      dispatch_result
        "masc_board_comment"
        (make_args
           [ "post_id", `String post_id
           ; "content", `String ("by " ^ author)
           ; "author", `String author
           ])
    in
    let json = parse_create_response_json (Tool_result.message result) in
    ( Yojson.Safe.Util.(json |> member "comment_offset" |> to_int)
    , Yojson.Safe.Util.(json |> member "comments_total" |> to_int) )
  in
  Alcotest.(check (pair int int)) "first writer" (0, 1) (add "writer-a");
  Alcotest.(check (pair int int)) "second writer" (1, 2) (add "writer-b")

(* #39448: masc_board_post and masc_board_post_update already take [body] as an
   alias for [content]; the comment handler took only [content], so a caller
   that sent [body] was refused (38 ledger calls, 0 successes). The comment
   handler now shares post's body/content rule. *)
let test_comment_add_accepts_body () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, created =
    dispatch
      "masc_board_post"
      (make_args
         [ "content", `String "comment body alias target"
         ; "author", `String "post-author"
         ])
  in
  Alcotest.(check bool) "target post created" true ok;
  let post_id =
    Yojson.Safe.Util.(parse_create_response_json created |> member "id" |> to_string)
  in
  let ok, body =
    dispatch
      "masc_board_comment"
      (make_args
         [ "post_id", `String post_id
         ; "body", `String "sent as body, not content"
         ; "author", `String "commenter"
         ])
  in
  Alcotest.(check bool) "comment with body accepted" true ok;
  (* The write does not repeat the text it was sent, so the thread is where the
     body shows up as the comment's content. *)
  Alcotest.(check bool)
    "the answer does not repeat the body"
    false
    (String_util.contains_substring body "sent as body, not content");
  let ok, page = dispatch "masc_board_post_get" (post_get_args post_id []) in
  Alcotest.(check bool) "thread read ok" true ok;
  Alcotest.(check bool)
    "the body is stored as the comment's content"
    true
    (String_util.contains_substring page "sent as body, not content")

(* The writer sent the text in this call, so the answer does not carry it back:
   it names the comment, its post and author, and where it landed. A text long
   enough to be cut in an answer is stored whole. *)
let test_comment_add_does_not_repeat_the_text () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let post_id = create_post_with_comments ~count:0 in
  let text = "echo-probe " ^ String.concat " " (List.init 400 (fun i -> Printf.sprintf "word%03d" i)) in
  let result =
    dispatch_result
      "masc_board_comment"
      (make_args
         [ "post_id", `String post_id; "content", `String text; "author", `String "writer-a" ])
  in
  Alcotest.(check bool) "comment ok" true (Tool_result.is_success result);
  let message = Tool_result.message result in
  Alcotest.(check bool) "the answer does not hold the probe word" false (contains message "echo-probe");
  Alcotest.(check bool) "nor any of the text" false (contains message "word200");
  let written = parse_create_response_json message in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "comment receipt gives UTC for the acknowledged timestamp"
    (Board_tool_format.format_timestamp_absolute (member "created_at" written |> to_number))
    (member "created_at_iso" written |> to_string);
  Alcotest.(check bool) "no content member" true (member "content" written = `Null);
  Alcotest.(check string) "its post" post_id (written |> member "post_id" |> to_string);
  Alcotest.(check string) "its author" "writer-a" (written |> member "author" |> to_string);
  Alcotest.(check bool)
    "it is named by a comment id"
    true
    (String.length (written |> member "id" |> to_string) > 2
     && String.equal (String.sub (written |> member "id" |> to_string) 0 2) "c-");
  Alcotest.(check int) "where it landed" 0 (written |> member "comment_offset" |> to_int);
  let ok, page = dispatch "masc_board_post_get" (post_get_args post_id []) in
  Alcotest.(check bool) "thread read ok" true ok;
  Alcotest.(check bool) "the first word is stored" true (contains page "echo-probe");
  Alcotest.(check bool) "so is the last one" true (contains page "word399")

let test_comment_vote_missing () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_comment_vote"
    (make_args [("comment_id", `String ""); ("voter", `String "v"); ("direction", `String "up")]) in
  Alcotest.(check bool) "empty comment_id fails" false ok;
  Alcotest.(check bool) "error msg" true (String.length body > 0)

let test_comment_vote_not_found () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  (* Well-formed id that no comment carries: the store lookup misses. *)
  let missing_comment_id = "c-" ^ String.make 32 '0' in
  let result =
    dispatch_result "masc_board_comment_vote"
      (make_args
         [
           ("comment_id", `String missing_comment_id);
           ("voter", `String "v");
           ("direction", `String "up");
         ])
  in
  let body = (Tool_result.message result) in
  Alcotest.(check bool) "vote on missing comment fails" false (Tool_result.is_success result);
  check_failure_class
    "missing comment vote is workflow rejection"
    (Some "workflow_rejection")
    result;
  Alcotest.(check bool) "error names the miss" true
    (String_util.contains_substring body "Comment not found")

(* #29457: 109 of 134 masc_board_comment_vote calls in August 2026 carried an
   invented id ("c-placeholder", "c-b1", "BUILDER_A_DONE"). The typed id parser
   refuses them before any store lookup, and the message names the accepted
   shape so the caller can correct itself. *)
let test_comment_vote_rejects_invented_id () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  List.iter
    (fun invented ->
      let result =
        dispatch_result "masc_board_comment_vote"
          (make_args
             [
               ("comment_id", `String invented);
               ("voter", `String "v");
               ("direction", `String "up");
             ])
      in
      let body = Tool_result.message result in
      Alcotest.(check bool) (invented ^ " is refused") false
        (Tool_result.is_success result);
      check_failure_class
        (invented ^ " is a workflow rejection")
        (Some "workflow_rejection")
        result;
      Alcotest.(check bool) (invented ^ " error names the accepted shape") true
        (String_util.contains_substring body Board.Comment_id.accepted_format))
    [ "c-placeholder"; "c-b1"; "BUILDER_A_DONE"; "C-" ^ String.make 32 '0' ]

(** {2 Group 6: Search / Stats / Profile / Hearths} *)

let test_search_empty_query () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_search"
    (make_args [("query", `String "")]) in
  Alcotest.(check bool) "empty query fails" false ok;
  Alcotest.(check bool) "has error" true (String.length body > 0)

let test_search_no_results () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_search"
    (make_args [("query", `String "nonexistent_xyz_123")]) in
  Alcotest.(check bool) "search ok" true ok;
  Alcotest.(check bool) "no results msg" true (String.length body > 0)

(* Twelve posts of about 3.2 KB each, 38 KB together: over the official-client lane's
   16,384-byte ceiling and under the agent-core lane's. *)
let search_post_count = 12

let create_search_posts () =
  for i = 0 to search_post_count - 1 do
    let ok, body =
      dispatch
        "masc_board_post"
        (make_args
           [ "title", `String (Printf.sprintf "Title-%02d" i)
           ; "content", `String (Printf.sprintf "needle BODY-%02d %s" i (String.make 3_000 'x'))
           ; "author", `String (Printf.sprintf "tester-%d" i)
           ])
    in
    Alcotest.(check bool) (Printf.sprintf "post %d created: %s" i body) true ok
  done

let search_on_lane lane args =
  let result =
    Board_tool.handle_tool
      ~reader:Masc_board_handlers.Board_access.Operator
      ~result_boundary:lane
      "masc_board_search"
      (make_args args)
  in
  Alcotest.(check bool) "search ok" true (Tool_result.is_success result);
  Tool_result.message result

let test_search_full_bodies_stop_at_the_call_ceiling () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  create_search_posts ();
  let full_args = [ "query", `String "needle"; "limit", `Int 20; "compact", `Bool false ] in
  let bodies text = occurrences text "BODY-" in
  let official = search_on_lane official_client_lane full_args in
  Alcotest.(check bool) "the official-client lane's result fits its ceiling" true
    (String.length official <= Common.max_tool_result_wire_bytes);
  Alcotest.(check bool) "it starts with full bodies" true (bodies official >= 1);
  Alcotest.(check bool) "the later posts are one line" true (bodies official < search_post_count);
  Alcotest.(check bool) "the note says some were shortened" true
    (String_util.contains_substring official "한 줄로 줄였어요");
  for i = 0 to search_post_count - 1 do
    let title = Printf.sprintf "Title-%02d" i in
    Alcotest.(check int) (title ^ " is named once") 1 (occurrences official title)
  done;
  let agent_core = search_on_lane agent_core_lane full_args in
  Alcotest.(check int) "the agent-core lane's ceiling keeps every body" search_post_count
    (bodies agent_core);
  Alcotest.(check bool) "with no note" false
    (String_util.contains_substring agent_core "한 줄로 줄였어요");
  Alcotest.(check bool) "that text is over the official-client ceiling" true
    (String.length agent_core > Common.max_tool_result_wire_bytes);
  let compact =
    search_on_lane official_client_lane [ "query", `String "needle"; "limit", `Int 20 ]
  in
  Alcotest.(check int) "a compact search carries no body" 0 (bodies compact)

(* A full search draws a hit as the compact one-line row when its whole text
   does not fit the call's ceiling. The handler builds that row apart from the
   full shape, so it needs the store's answer for the post as well. One body
   over the ceiling makes the hit a row wherever it sorts. *)
let test_full_search_row_marks_a_post_at_the_comment_cap () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let query = "intake-row-probe" in
  let body_only = "UNSHOWN-BODY" in
  let post =
    match
      Board_dispatch.create_post ~author:"intake-reader" ~title:"a long thread"
        ~content:
          (String.concat
             " "
             [ query; body_only; String.make Common.max_tool_result_wire_bytes 'x' ])
        ~post_kind:Board.Human_post ()
    with
    | Ok post -> post
    | Error e -> Alcotest.fail (Board.Post_publication_failure.to_string e)
  in
  let post_id = Board.Post_id.to_string post.id in
  let add n =
    match
      Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        ~post_id ~author:"commenter" ~content:(Printf.sprintf "comment %d" n) ()
    with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let cap = Board.Limits.comment_count_cap in
  for n = 1 to cap - 1 do
    add n
  done;
  let marker =
    Board_tool_format.comment_intake_marker (Board.Comment_cap_reached { cap })
  in
  let check_row ~marked =
    let text =
      search_on_lane
        official_client_lane
        [ "query", `String query; "compact", `Bool false ]
    in
    Alcotest.(check bool) "the body did not fit" false
      (String_util.contains_substring text body_only);
    (* A one-line row starts with the post id; the full shape does not. *)
    match
      List.filter
        (String.starts_with ~prefix:post_id)
        (String.split_on_char '\n' text)
    with
    | [ row ] ->
      Alcotest.(check bool) "the row carries the cap marker" marked
        (String_util.contains_substring row marker)
    | rows -> Alcotest.failf "expected one row for the post, got %d" (List.length rows)
  in
  check_row ~marked:false;
  add cap;
  check_row ~marked:true

let test_stats () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_stats" (make_args []) in
  Alcotest.(check bool) "stats ok" true ok;
  Alcotest.(check bool) "stats has content" true (String.length body > 0)

let test_profile_empty_agent () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_profile"
    (make_args [("agent", `String "")]) in
  Alcotest.(check bool) "empty agent fails" false ok;
  Alcotest.(check bool) "has error" true (String.length body > 0)

let test_profile_with_posts () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  ignore (dispatch "masc_board_post"
    (make_args [("content", `String "profiled"); ("author", `String "profiler")]));
  let ok, body = dispatch "masc_board_profile"
    (make_args [("agent", `String "profiler")]) in
  Alcotest.(check bool) "profile ok" true ok;
  Alcotest.(check bool) "has profiler name" true
    (try ignore (Str.search_forward (Str.regexp_string "profiler") body 0); true
     with Not_found -> false)

let test_profile_counts_beyond_feed_windows () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let operator = Masc_board_handlers.Board_access.Operator in
  let post_id = create_post_with_comments ~count:0 in
  let post = Result.get_ok (Board_dispatch.read_post_unchecked ~post_id) in
  let comment = Result.get_ok (Board_dispatch.add_comment ~reader:operator ~post_id
    ~author:"profiler" ~content:"older comment" ()) in
  let profiler = Result.get_ok (Board.Agent_id.parse "profiler") in
  let other = Result.get_ok (Board.Agent_id.parse "another-author") in
  let private_id = Result.get_ok (Board.Post_id.of_string "private-profile-fixture") in
  let store = Board_dispatch.backend () in
  Board.with_lock store (fun () ->
    let put_post = Masc_board_handlers.Board_core_persist.put_post store in
    let put_comment (comment : Board.comment) =
      Hashtbl.replace store.Board.comments (Board.Comment_id.to_string comment.id) comment
    in
    put_post { post with author = profiler; votes_up = 2; votes_down = 1 };
    put_comment { comment with votes_up = 4; votes_down = 2 };
    put_post { post with id = private_id; author = profiler; visibility = Board.Direct;
                         audience = None; votes_up = 7; votes_down = 0 };
    put_comment { comment with id = Board.Comment_id.generate (); post_id = private_id;
                               votes_up = 8; votes_down = 0 };
    for index = 1 to 1000 do
      let id = Result.get_ok (Board.Post_id.of_string (Printf.sprintf "hot-post-%04d" index)) in
      put_post { post with id; author = other; votes_up = 3; votes_down = 0 };
      put_comment { comment with id = Board.Comment_id.generate (); author = other;
                                 created_at = comment.created_at +. 1.0 }
    done);
  let check_profile reader post_line comment_line total_line =
    let result = Board_tool.handle_tool ~reader ~result_boundary:Tool_output.Sent_to_client
        "masc_board_profile" (make_args ["agent", `String " PROFiLER "])
    in
    Alcotest.(check bool) "profile succeeds" true (Tool_result.is_success result);
    let data = Yojson.Safe.Util.to_string (Tool_result.data result) in
    List.iter (fun line -> Alcotest.(check bool) line true (contains data line))
      [post_line; comment_line; total_line]
  in
  check_profile (Masc_board_handlers.Board_access.named "stranger")
    "게시물: 1개 (+1점)" "코멘트: 1개 (+2점)" "총: +3점";
  check_profile operator "게시물: 2개 (+8점)" "코멘트: 2개 (+10점)" "총: +18점"
;;

let test_hearth_list_empty () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_hearths" (make_args []) in
  Alcotest.(check bool) "hearth list ok" true ok;
  Alcotest.(check bool) "has content" true (String.length body > 0)

(** {2 Group 7: Dispatch Routing} *)

let test_dispatch_unknown_tool () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  let ok, body = dispatch "masc_board_nonexistent" (make_args []) in
  Alcotest.(check bool) "unknown tool fails" false ok;
  Alcotest.(check bool) "has unknown msg" true
    (try ignore (Str.search_forward (Str.regexp_string "Unknown") body 0); true
     with Not_found -> false)

(** {2 Group 8: Tool Schema Definitions} *)

let test_tools_count () =
  let names = List.map (fun (t : Masc_domain.tool_schema) -> t.name) Board_tool.tools in
  Alcotest.(check int) "23 tool schemas" 23 (List.length names);
  Alcotest.(check bool)
    "cleanup schema advertised"
    true
    (List.mem "masc_board_cleanup" names)

let test_tools_names_unique () =
  let names = List.map (fun (t : Masc_domain.tool_schema) -> t.name) Board_tool.tools in
  let unique = List.sort_uniq String.compare names in
  Alcotest.(check int) "all names unique" (List.length names) (List.length unique)

let test_tools_all_have_descriptions () =
  List.iter (fun (t : Masc_domain.tool_schema) ->
    Alcotest.(check bool) (Printf.sprintf "%s has description" t.name) true
      (String.length t.description > 0)
  ) Board_tool.tools

let curation_schema_properties (tool : Masc_domain.tool_schema) =
  match tool.input_schema with
  | `Assoc fields ->
    (match List.assoc_opt "properties" fields with
     | Some (`Assoc properties) -> properties
     | _ -> Alcotest.failf "%s missing properties schema" tool.name)
  | _ -> Alcotest.failf "%s input_schema is not an object" tool.name

let find_tool name tools =
  match List.find_opt (fun (tool : Masc_domain.tool_schema) -> String.equal tool.name name) tools with
  | Some tool -> tool
  | None -> Alcotest.failf "missing tool schema %s" name

let test_curation_schema_omits_health_score () =
  let check_absent label tool =
    let properties = curation_schema_properties tool in
    Alcotest.(check bool) (label ^ " omits health_score") true
      (Option.is_none (List.assoc_opt "health_score" properties));
    Alcotest.(check bool) (label ^ " omits health_components") true
      (Option.is_none (List.assoc_opt "health_components" properties))
  in
  check_absent "raw curation submit"
    (find_tool "masc_board_curation_submit" Board_tool.tools);
  let keeper_projection =
    match
      Tool_shard_types.keeper_board_schema
        Tool_name.Board_name.Board_curation_submit
    with
    | Some schema -> schema
    | None -> Alcotest.fail "missing Keeper curation projection"
  in
  check_absent "keeper curation submit" keeper_projection

let test_post_update_schema_exposes_new_author () =
  let update_properties =
    curation_schema_properties
      (find_tool "masc_board_post_update" Board_tool.tools)
  in
  let create_properties =
    curation_schema_properties (find_tool "masc_board_post" Board_tool.tools)
  in
  Alcotest.(check bool) "update exposes new_author" true
    (Option.is_some (List.assoc_opt "new_author" update_properties));
  Alcotest.(check bool) "create omits new_author" true
    (Option.is_none (List.assoc_opt "new_author" create_properties))

(** {1 Test Runner} *)

(* An [@] a keeper name could never be is prose. [Agent_id] accepts 1..64 of
   [a-zA-Z0-9._-] with one optional colon, so a bare "@", an npm scope and a
   path all fail that shape -- and used to take the whole post down with them.
   Each case below is a shape the live board log carried while the post was
   refused. *)
let every_name_declared =
  Masc.Recipient_lookup.make (fun candidate ->
    Ok (Result.to_option (Masc.Board.Agent_id.parse
      (Masc.Recipient_lookup.Candidate.to_string candidate))))

let comment_audience content =
  Masc.Board.audience_for_comment ~lookup:every_name_declared ~content
  |> Result.map fst

let post_audience content =
  Masc.Board.audience_for_post ~lookup:every_name_declared ~post_kind:Masc.Board.Human_post
    ~visibility:Masc.Board.Public ~title:"t" ~content
  |> Result.map fst

let label_of = function
  | Ok audience -> Masc.Board.audience_label audience
  | Error _ -> "error"

let test_prose_at_is_not_an_address () =
  Alcotest.(check string) "bare @ in a comment" "thread_participants"
    (label_of (comment_audience "ping @ me later"));
  Alcotest.(check string) "npm scope" "discoverable"
    (label_of (post_audience "see @internals/libs/errors/asyncErrorHandler."));
  Alcotest.(check string) "bare @@" "thread_participants"
    (label_of (comment_audience "the @@ operator"))

let test_a_named_broadcast_selector_is_still_refused () =
  (* An author who wrote @@something meant to broadcast and named a selector
     that does not exist. That is worth refusing; the empty one is not. *)
  Alcotest.(check string) "unknown selector" "error"
    (label_of (comment_audience "heads up @@everyone"))

let test_a_well_shaped_name_is_still_a_target () =
  Alcotest.(check string) "plain name" "targets"
    (label_of (comment_audience "@delta please look"));
  (* A colon cannot be in a name that becomes a file name, so a namespaced name
     is prose. *)
  Alcotest.(check string) "namespaced name is prose" "thread_participants"
    (label_of (comment_audience "@keeper:delta please look"))

let test_direct_tool_readers_cannot_be_supplied_in_arguments () =
  with_eio @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  cleanup ();
  Board_dispatch.reset_for_test ();
  let lookup = Recipient_lookup.make (fun candidate ->
    Ok (Result.to_option (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate)))) in
  Result.get_ok (Board_dispatch.init_jsonl ~base_path:_test_base_path ~recipient_lookup:lookup ());
  let created = dispatch_result "masc_board_post"
    (make_args ["author", `String "owner"; "body", `String "@direct-team private payload";
      "visibility", `String "direct"]) in
  Alcotest.(check bool) "Direct post created through the public tool" true (Tool_result.is_success created);
  let post_id = Yojson.Safe.Util.(Tool_result.data created |> member "id" |> to_string) in
  let args = make_args ["post_id", `String post_id; "viewer", `String "direct-team"] in
  let stranger = make_keeper_meta ~name:"stranger" () in
  let target = { (make_keeper_meta ~name:"recipient" ()) with mention_targets = ["DIRECT-TEAM"] } in
  let call meta name args = Keeper_tool_board_runtime.handle_board_tool_with_outcome ~turn_ref:None
    ~meta ~result_projection:Tool_output.default_model_projection ~name ~args in
  let denied = call stranger "masc_board_post_get" args in
  Alcotest.(check bool) "forged viewer cannot authorize a Keeper read" true
    (match denied.disposition with Tool_result.Failed _ -> true | Tool_result.Completed _ | Tool_result.Deferred _ -> false);
  let admitted = call target "masc_board_post_get" args in
  Alcotest.(check bool) "recipient alias shares deterministic delivery identity" true
    (match admitted.disposition with Tool_result.Completed _ -> true | Tool_result.Failed _ | Tool_result.Deferred _ -> false);
  let listed = call stranger "masc_board_list" (make_args ["viewer", `String "direct-team"]) in
  Alcotest.(check bool) "Keeper list omits private id" false
    (String_util.contains_substring listed.raw_output post_id);
  let state = Mcp_server.For_testing.create_state ~base_path:_test_base_path in
  let mcp name arguments = match Mcp_tool_runtime_board.dispatch
      ~reader:(Masc_board_handlers.Board_access.named "stranger") ~config:(Mcp_server.workspace_config state)
      ~agent_name:"stranger" ~arguments ~state ~name with
    | Some result -> result | None -> Alcotest.fail "Board tool not routed" in
  Alcotest.(check bool) "MCP-bound reader also ignores forged viewer" false
    (Tool_result.is_success (mcp "masc_board_post_get" args));
  Alcotest.(check bool) "non-reader cannot comment on a private post" false
    (Tool_result.is_success (mcp "masc_board_comment"
      (make_args ["post_id", `String post_id; "content", `String "uninvited reply"])));
  Alcotest.(check int) "denied comment made no row" 0
    (List.length (Result.get_ok (Board_dispatch.read_comments_unchecked ~post_id)))
;;

let () =
  Eio_main.run @@ fun env ->
  current_eio_env := Some env;
  Fun.protect
    ~finally:(fun () -> current_eio_env := None)
    (fun () ->
      Alcotest.run "Board_tool_coverage"
        [
      ( "Direct tools", [Alcotest.test_case "trusted readers cross Keeper and MCP tool boundaries" `Quick
          test_direct_tool_readers_cannot_be_supplied_in_arguments] );
      ( "helpers",
        [
          Alcotest.test_case "visibility_of_string" `Quick test_visibility_of_string;
          Alcotest.test_case "invalid visibility rejected in post and list" `Quick
            test_invalid_visibility_rejected_in_post_and_list;
          Alcotest.test_case "sort_order_of_string" `Quick test_sort_order_of_string;
          Alcotest.test_case "board_error_to_string" `Quick test_board_error_to_string;
          Alcotest.test_case "format_timestamp_absolute" `Quick test_format_timestamp_absolute;
          Alcotest.test_case "join_search_hits keeps every full hit that fits" `Quick
            test_join_search_hits_keeps_every_full_hit_when_they_fit;
          Alcotest.test_case "join_search_hits takes the most full hits that fit" `Quick
            test_join_search_hits_takes_the_most_full_hits_that_fit;
          Alcotest.test_case "join_search_hits says how many were shortened" `Quick
            test_join_search_hits_says_how_many_were_shortened;
          Alcotest.test_case "board actor identity is registry backed"
            `Quick test_board_actor_identity_is_registry_backed;
          Alcotest.test_case "board actor identity keeps non-keeper agent"
            `Quick test_board_actor_identity_keeps_non_keeper_agent;
          Alcotest.test_case "board dashboard json embeds reaction summaries"
            `Quick test_board_dashboard_json_embeds_reaction_summaries;
          Alcotest.test_case
            "board dashboard json shows closed state and successor"
            `Quick
            test_board_dashboard_json_shows_closed_state_and_successor;
          Alcotest.test_case "MCP runtime board post author rewrites caller claim"
            `Quick test_inline_board_post_author_rewrites_caller_claim;
        ] );
      ( "json_helpers",
        [
          Alcotest.test_case "get_string" `Quick test_get_string;
          Alcotest.test_case "get_string_opt" `Quick test_get_string_opt;
          Alcotest.test_case "get_int" `Quick test_get_int;
          Alcotest.test_case "get_bool" `Quick test_get_bool;
        ] );
      ( "post_crud",
        [
          Alcotest.test_case "create success" `Quick test_post_create_success;
          Alcotest.test_case "create structured payload" `Quick
            test_post_create_metadata_payload;
          Alcotest.test_case "create typed attachments" `Quick
            test_post_create_typed_attachments;
          Alcotest.test_case "an artifact attachment reaches a Keeper as written" `Quick
            test_post_with_an_artifact_attachment_reaches_a_keeper_as_written;
          Alcotest.test_case "an edit of a post with an artifact attachment reaches a Keeper"
            `Quick
            test_edit_of_a_post_with_an_artifact_attachment_reaches_a_keeper_as_written;
          Alcotest.test_case "attachment artifact read bound" `Quick
            test_attachment_artifact_read_bound;
          Alcotest.test_case "create data is structured not double-encoded" `Quick
            test_post_create_data_is_structured;
          Alcotest.test_case "projection failure preserves primary effect" `Quick
            test_activity_projection_failure_preserves_primary_effect;
          Alcotest.test_case "committed projection failure reaches actual callers" `Quick
            test_committed_board_projection_failure_reaches_callers_as_completed;
          Alcotest.test_case "create judgment roundtrip" `Quick
            test_post_create_judgment_roundtrip;
          Alcotest.test_case "create judgment list roundtrip (#16300)" `Quick
            test_post_create_judgment_list_roundtrip;
          Alcotest.test_case "create judgment scalar types ignored (#16300)" `Quick
            test_post_create_judgment_scalar_types_ignored;
          Alcotest.test_case "create sources footer and meta" `Quick
            test_post_create_sources_footer_and_meta;
          Alcotest.test_case "keeper board post preserves meta reason" `Quick
            test_masc_board_post_preserves_meta_reason;
          Alcotest.test_case "post origin comes from the admitted Keeper turn" `Quick
            test_board_post_records_only_the_admitted_turn_origin;
          Alcotest.test_case "keeper sub-board owner is runtime-bound" `Quick
            test_keeper_board_sub_board_owner_is_runtime_bound;
          Alcotest.test_case "sub-board unknown access is rejected" `Quick
            test_sub_board_unknown_access_is_rejected;
          Alcotest.test_case "sub-board update with empty members clears non-owners" `Quick
            test_sub_board_update_empty_members_clears_non_owners;
          Alcotest.test_case "sub-board update keeps, sets and clears the description" `Quick
            test_sub_board_update_description_keep_set_clear;
          Alcotest.test_case "direct Board reaction binds keeper identity" `Quick
            test_direct_board_reaction_binds_keeper_identity;
          Alcotest.test_case
            "model-visible Board maintenance dispatches in process"
            `Quick
            test_model_visible_board_maintenance_dispatches_in_process;
          Alcotest.test_case
            "a body write's notification, activity record and mention carry its text"
            `Quick
            test_body_text_reaches_notification_activity_and_mention;
          Alcotest.test_case "masc_board_close checks author permission" `Quick
            test_masc_board_close_requires_the_post_author;
          Alcotest.test_case "configured moderator can close and reopen" `Quick
            test_masc_board_configured_moderator_can_close_and_reopen;
          Alcotest.test_case
            "masc_board_close requires a summary and validates a supplied successor"
            `Quick
            test_masc_board_close_requires_summary;
          Alcotest.test_case "masc_board_reopen checks author permission" `Quick
            test_masc_board_reopen_requires_the_post_author;
          Alcotest.test_case "keeper board dispatch uses typed names" `Quick
            test_keeper_board_dispatch_uses_typed_tool_names;
          Alcotest.test_case "curation read empty returns JSON null" `Quick
            test_board_curation_read_empty_returns_json_null;
          Alcotest.test_case "curation submit roundtrips to read" `Quick
            test_board_curation_submit_roundtrips_to_read;
          Alcotest.test_case "curation MCP runtime routes read and submit" `Quick
            test_board_curation_mcp_runtime_routes_read_and_submit;
          Alcotest.test_case "Board activity does not complete Tasks" `Quick
            test_board_activity_does_not_complete_tasks;
          Alcotest.test_case "accept automation reject system" `Quick
            test_post_create_accepts_automation_rejects_system;
          Alcotest.test_case "create empty content" `Quick test_post_create_empty_content;
          Alcotest.test_case "create empty title rejected" `Quick
            test_post_create_empty_title_rejected;
          Alcotest.test_case "create missing author rejected" `Quick
            test_post_create_missing_author_rejected;
          Alcotest.test_case "create anonymous author rejected" `Quick
            test_post_create_anonymous_author_rejected;
          Alcotest.test_case "list empty" `Quick test_post_list_empty;
          Alcotest.test_case "cleanup clears persisted jsonl" `Quick
            test_cleanup_clears_persisted_jsonl;
          Alcotest.test_case "list with posts" `Quick test_post_list_with_posts;
          Alcotest.test_case "list limit clamping" `Quick test_post_list_limit_clamping;
          Alcotest.test_case "list sort orders" `Quick test_post_list_sort_orders;
          Alcotest.test_case "list invalid sort rejected" `Quick
            test_post_list_invalid_sort_rejected;
          Alcotest.test_case "list filter combinations" `Quick
            test_post_list_filter_combinations;
          Alcotest.test_case "get success" `Quick test_post_get_success;
          Alcotest.test_case "get shows closed state and successor" `Quick
            test_post_get_shows_closed_state_and_successor;
          Alcotest.test_case "get continued read shows closed state" `Quick
            test_post_get_continued_read_shows_closed_state;
          Alcotest.test_case "comment intake markers differ" `Quick
            test_comment_intake_markers_differ;
          Alcotest.test_case "reads mark a post at the comment cap" `Quick
            test_board_reads_mark_a_post_at_the_comment_cap;
          Alcotest.test_case
            "get comment pages carry their range"
            `Quick
            test_post_get_comment_pages_carry_their_range;
          Alcotest.test_case
            "get reads after a seen comment"
            `Quick
            test_post_get_reads_after_a_seen_comment;
          Alcotest.test_case
            "get reads the newest comments"
            `Quick
            test_post_get_reads_the_newest_comments;
          Alcotest.test_case
            "get newest comments cut by the budget keep the newest"
            `Quick
            test_post_get_newest_comments_cut_by_the_budget_keep_the_newest;
          Alcotest.test_case
            "get refuses page arguments that are not integers"
            `Quick
            test_post_get_refuses_page_arguments_that_are_not_integers;
          Alcotest.test_case
            "get accepts an integer-valued float"
            `Quick
            test_post_get_accepts_an_integer_valued_float;
          Alcotest.test_case
            "get reaches the model as text"
            `Quick
            test_post_get_reaches_the_model_as_text;
          Alcotest.test_case
            "get long thread pages fit inline and chain"
            `Quick
            test_post_get_long_thread_pages_fit_inline_and_chain;
          Alcotest.test_case
            "get page follows the lane ceiling"
            `Quick
            test_post_get_page_follows_the_lane_ceiling;
          Alcotest.test_case
            "keeper board read pages by the projection it is given"
            `Quick
            test_keeper_board_read_pages_by_the_projection_it_is_given;
          Alcotest.test_case
            "get comment larger than the page arrives alone"
            `Quick
            test_post_get_a_comment_larger_than_the_page_arrives_alone;
          Alcotest.test_case
            "get body larger than the page still advances"
            `Quick
            test_post_get_a_body_larger_than_the_page_still_advances;
          Alcotest.test_case
            "get sweep between pages shows in the next page"
            `Quick
            test_post_get_a_sweep_between_pages_shows_in_the_next_page;
          Alcotest.test_case
            "get draws replies below the indent cap"
            `Quick
            test_post_get_draws_replies_below_the_indent_cap;
          Alcotest.test_case
            "get header counts the comments it read"
            `Quick
            test_post_get_header_counts_the_comments_it_read;
          Alcotest.test_case "get not found" `Quick test_post_get_not_found;
        ] );
      ( "voting",
        [
          Alcotest.test_case "vote not found" `Quick test_vote_not_found;
          Alcotest.test_case
            "explicit direction required"
            `Quick
            test_vote_requires_explicit_direction;
        ] );
      ( "comments",
        [
          Alcotest.test_case "reply evidence crosses MCP and native projection" `Quick
            test_comment_write_evidence_crosses_mcp_and_native_projection;
          Alcotest.test_case "native Board evidence survives output projection failure" `Quick
            (test_native_board_evidence_survives_lost_output ~cancelled:false);
          Alcotest.test_case "native Board evidence survives post-producer cancellation" `Quick
            (test_native_board_evidence_survives_lost_output ~cancelled:true);
          Alcotest.test_case "reaction evidence retains parent and removal" `Quick
            test_reaction_evidence_preserves_parent_and_removal;
          Alcotest.test_case "comment missing post" `Quick test_comment_add_missing_post;
          Alcotest.test_case "comment missing author rejected" `Quick
            test_comment_add_missing_author_rejected;
          Alcotest.test_case "comment anonymous author rejected" `Quick
            test_comment_add_anonymous_author_rejected;
          Alcotest.test_case "comment accepts body alias" `Quick
            test_comment_add_accepts_body;
          Alcotest.test_case "comment write reports its position" `Quick
            test_comment_add_reports_its_position;
          Alcotest.test_case "comment write position follows the thread" `Quick
            test_comment_add_position_follows_the_thread;
          Alcotest.test_case "comment write does not repeat the text" `Quick
            test_comment_add_does_not_repeat_the_text;
          Alcotest.test_case "comment vote missing" `Quick test_comment_vote_missing;
          Alcotest.test_case "comment vote not found" `Quick
            test_comment_vote_not_found;
          Alcotest.test_case "comment vote rejects invented id" `Quick
            test_comment_vote_rejects_invented_id;
        ] );
      ( "search_stats",
        [
          Alcotest.test_case "search empty query" `Quick test_search_empty_query;
          Alcotest.test_case "search no results" `Quick test_search_no_results;
          Alcotest.test_case "search full bodies stop at the call ceiling" `Quick
            test_search_full_bodies_stop_at_the_call_ceiling;
          Alcotest.test_case "full search row marks a post at the comment cap" `Quick
            test_full_search_row_marks_a_post_at_the_comment_cap;
          Alcotest.test_case "stats" `Quick test_stats;
          Alcotest.test_case "profile empty agent" `Quick test_profile_empty_agent;
          Alcotest.test_case "profile with posts" `Quick test_profile_with_posts;
          Alcotest.test_case "profile counts beyond feed windows" `Quick
            test_profile_counts_beyond_feed_windows;
          Alcotest.test_case "hearth list empty" `Quick test_hearth_list_empty;
        ] );
      ( "dispatch",
        [
          Alcotest.test_case "unknown tool" `Quick test_dispatch_unknown_tool;
          Alcotest.test_case "delete success" `Quick test_dispatch_delete_success;
          Alcotest.test_case "delete not found" `Quick test_dispatch_delete_not_found;
          Alcotest.test_case "delete empty id" `Quick test_dispatch_delete_empty_id;
          Alcotest.test_case "post update by owner" `Quick
            test_dispatch_post_update_success;
          Alcotest.test_case "post update rejects non-owner" `Quick
            test_dispatch_post_update_rejects_non_owner;
          Alcotest.test_case "post update transfers author" `Quick
            test_dispatch_post_update_transfers_author;
          Alcotest.test_case "post update missing id" `Quick
            test_dispatch_post_update_missing_id;
        ] );
      ( "board addressing",
        [
          Alcotest.test_case "an @ in prose is not an address" `Quick
            test_prose_at_is_not_an_address;
          Alcotest.test_case "a named broadcast selector is still refused" `Quick
            test_a_named_broadcast_selector_is_still_refused;
          Alcotest.test_case "a well-shaped name is still a target" `Quick
            test_a_well_shaped_name_is_still_a_target;
        ] );
      ( "schemas",
        [
          Alcotest.test_case "tools count" `Quick test_tools_count;
          Alcotest.test_case "unique names" `Quick test_tools_names_unique;
          Alcotest.test_case "all have descriptions" `Quick test_tools_all_have_descriptions;
          Alcotest.test_case "curation schema omits health score" `Quick
            test_curation_schema_omits_health_score;
          Alcotest.test_case "post update schema exposes new_author" `Quick
            test_post_update_schema_exposes_new_author;
        ] );
        ])
