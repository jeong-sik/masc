(** Board persisted-row schemas, typed origin codec, and secondary indexes.

    Pins the board-side half of the turn-identity contract:
    - {!Board_core_json.post_to_yojson} / {!Board_votes_json.post_of_yojson}
      round-trip the typed [origin] (turn_ref / source / fusion_run_id).
    - decoding accepts only the exact current writer shape; malformed origins,
      missing current fields, legacy keys, coercions, duplicates, and unknown
      fields reject the row.
    - {!Masc_board_handlers.Board_core.find_post_by_turn_ref} / {!find_post_by_run_id} are exact
      O(1) index lookups (RFC §7.6 guard #2/#3, no meta_json scan, no window),
      and the indexes are rebuilt on load.
    - reactions and sub-boards accept only their current writer shapes. *)

open Masc

let () = Mirage_crypto_rng_unix.use_default ()

(* The store-level writers ask a recipient lookup; no name is declared here. *)
let nobody_declared = Recipient_lookup.none_declared
let () = Random.self_init ()

let set_temp_base () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-board-persistence-schema-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p dir;
  Unix.putenv "MASC_BASE_PATH" dir;
  dir
;;

(* Each test runs in its own Eio scope with a fresh persistence base path so
   the on-disk JSONL (written by [create_post], read by [load_persisted_posts])
   is isolated. Mirrors test_board_content_dedup's harness. *)
let with_eio f () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (set_temp_base ());
  f ()
;;

let make_origin ?turn_ref ?source ?fusion_run_id ?fusion_producer () : Board.post_origin =
  { turn_ref
  ; source
  ; fusion_run_id
  ; fusion_producer =
      Option.map
        (fun producer -> Result.get_ok (Board.Agent_id.of_string producer))
        fusion_producer
  }
;;

let create store ~origin ~content =
  match
    Masc_board_handlers.Board_core.create_post store ~lookup:nobody_declared ~author:"origin-test" ~content
      ~post_kind:Board.Human_post ~origin ()
  with
  | Ok post -> post
  | Error e -> Alcotest.failf "create_post failed: %s" (Board.Post_publication_failure.to_string e)
;;

let create_no_origin store ~content =
  match
    Masc_board_handlers.Board_core.create_post store ~lookup:nobody_declared ~author:"origin-test" ~content
      ~post_kind:Board.Human_post ()
  with
  | Ok post -> post
  | Error e -> Alcotest.failf "create_post failed: %s" (Board.Post_publication_failure.to_string e)
;;

let decode = Masc_board_handlers.Board_votes_json.post_of_yojson

let replace_key json key value =
  match json with
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (k, v) -> if String.equal k key then k, value else k, v)
         fields)
  | other -> other
;;

let remove_key json key =
  match json with
  | `Assoc fields ->
    `Assoc (List.filter (fun (name, _) -> not (String.equal name key)) fields)
  | other -> other
;;

let prepend_field json field =
  match json with
  | `Assoc fields -> `Assoc (field :: fields)
  | other -> other
;;

let check_rejection_count label expected decode =
  let before, _ = Validation.get_rejection_stats () in
  let value = decode () in
  let after, _ = Validation.get_rejection_stats () in
  Alcotest.(check int) label expected (after - before);
  value
;;

let load_sources store =
  List.iter (fun load ->
    match load store with
    | Ok _ -> ()
    | Error (path, cause) ->
      Alcotest.failf "board fixture load failed: %s (%s)" path (Printexc.to_string cause))
    [Masc_board_handlers.Board_votes_json.load_persisted_posts;
     Masc_board_handlers.Board_votes_json.load_persisted_comments]
;;

let test_post_decoder_retains_nested_rejections () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let canonical = Masc_board_handlers.Board_core.post_to_yojson
      (create_no_origin store ~content:"nested validation stages") in
  let row = replace_key canonical "audience"
      (`Assoc ["kind", `String "targets";
               "targets", `List [`String "bad/target"; `String "another/target"]]) in
  let row = prepend_field row ("closed",
      `Assoc ["closed_by", `String "bad/closer"; "closed_at", `Float 1.]) in
  let row = replace_key row "author" (`String "bad/author") in
  let row = replace_key row "post_kind" (`String "unknown") in
  let row = remove_key row "body" in
  let decoded = check_rejection_count
      "nested audience and close rejections survive a missing outer field" 2
      (fun () -> decode row) in
  Alcotest.(check bool) "incomplete outer row is refused" true (Option.is_none decoded);
  let row = replace_key canonical "author" (`String "bad/author") in
  let row = replace_key row "post_kind" (`String "unknown") in
  let decoded = check_rejection_count
      "invalid post kind does not skip the matched outer author boundary" 1
      (fun () -> decode row) in
  Alcotest.(check bool) "invalid kind and author are refused" true (Option.is_none decoded)
;;

let test_closed_decoder_validates_only_a_complete_close_shape () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let canonical = Masc_board_handlers.Board_core.post_to_yojson
      (create_no_origin store ~content:"closed validation stages") in
  let row = prepend_field canonical ("closed",
      `Assoc ["closed_by", `String "bad/closer"; "closed_at", `Float 1.;
               "successor_id", `Int 7]) in
  let decoded = check_rejection_count
      "a malformed close shape never reaches agent validation" 0
      (fun () -> decode row) in
  Alcotest.(check bool) "malformed close shape refuses the post" true (Option.is_none decoded)
;;

let test_comment_decoder_retains_nested_rejections () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create_no_origin store ~content:"comment validation stages" in
  let comment = match Masc_board_handlers.Board_core.add_comment ~reader:Masc_board_handlers.Board_access.Operator store ~lookup:nobody_declared
      ~post_id:(Board.Post_id.to_string post.id) ~author:"reader"
      ~content:"canonical comment" () with
    | Ok comment -> comment
    | Error error -> Alcotest.fail (Board.show_board_error error) in
  let canonical = Masc_board_handlers.Board_core.comment_to_yojson comment in
  let row = replace_key canonical "audience"
      (`Assoc ["kind", `String "targets";
               "targets", `List [`String "bad/target"; `String "another/target"]]) in
  let row = replace_key row "author" (`String "bad/author") in
  let row = remove_key row "content" in
  let decoded = check_rejection_count
      "nested comment target stops once and outer author is not reached" 1
      (fun () -> Masc_board_handlers.Board_votes_json.comment_of_yojson row) in
  Alcotest.(check bool) "incomplete comment row is refused" true (Option.is_none decoded);
  let row = replace_key canonical "author" (`String "bad/author") in
  let decoded = check_rejection_count "a complete comment validates its author once" 1
      (fun () -> Masc_board_handlers.Board_votes_json.comment_of_yojson row) in
  Alcotest.(check bool) "invalid comment author is refused" true (Option.is_none decoded)
;;

let test_audience_decoder_preserves_target_boundary () =
  let audience targets =
    `Assoc ["kind", `String "targets"; "targets", `List targets] in
  let decoded = check_rejection_count "audience stops at its first rejected target" 1
      (fun () -> Masc_board_handlers.Board_audience.of_yojson
        (audience [`String "alice"; `String "bad/target"; `String "another/target"])) in
  Alcotest.(check bool) "one invalid target refuses the whole audience" true
    (Option.is_none decoded);
  let decoded = check_rejection_count "accepted targets emit no rejection" 0
      (fun () -> Masc_board_handlers.Board_audience.of_yojson
        (audience [`String "bob"; `String "alice"; `String "bob"])) in
  (match decoded with
   | Some (Board.Targets targets) ->
     Alcotest.(check (list string)) "accepted targets remain sorted and unique"
       ["alice"; "bob"] (List.map Board.Agent_id.to_string targets)
   | Some (Board.Broadcast | Board.Thread_participants | Board.Discoverable) | None ->
     Alcotest.fail "valid target audience was not retained");
  let reversed_targets =
    `Assoc ["targets", `List [`String "carol"; `String "alice"]; "kind", `String "targets"] in
  (match Masc_board_handlers.Board_audience.of_yojson reversed_targets with
   | Some (Board.Targets targets) ->
     Alcotest.(check (list string)) "reversed targets key order is accepted"
       ["alice"; "carol"] (List.map Board.Agent_id.to_string targets)
   | Some (Board.Broadcast | Board.Thread_participants | Board.Discoverable) | None ->
     Alcotest.fail "reversed target audience key order was rejected");
  let dup_kind =
    `Assoc ["kind", `String "targets"; "kind", `String "targets";
            "targets", `List [`String "bad/target"]] in
  let decoded = check_rejection_count "duplicate audience key emits no target rejection" 0
      (fun () -> Masc_board_handlers.Board_audience.of_yojson dup_kind) in
  Alcotest.(check bool) "duplicate audience key is refused" true (Option.is_none decoded);
  let extra_key =
    `Assoc ["kind", `String "broadcast"; "extra", `Int 1] in
  Alcotest.(check bool) "broadcast with unknown key is refused" true
    (Option.is_none (Masc_board_handlers.Board_audience.of_yojson extra_key))
;;

let test_single_pass_duplicate_and_attachment_guards () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create_no_origin store ~content:"single pass guards" in
  let canonical_post = Masc_board_handlers.Board_core.post_to_yojson post in
  let bad_nested_post =
    canonical_post
    |> fun row ->
    replace_key row "audience"
      (`Assoc ["kind", `String "targets"; "targets", `List [`String "bad/target"]])
    |> fun row ->
    prepend_field row ("closed",
      `Assoc ["closed_by", `String "bad/closer"; "closed_at", `Float 1.])
    |> fun row ->
    prepend_field row ("origin",
      `Assoc ["source", `String "fusion"; "fusion_run_id", `String "r1";
              "fusion_producer", `String "bad/producer"])
  in
  let decoded = check_rejection_count
      "duplicate post key short-circuits before nested decoders" 0
      (fun () -> decode (prepend_field bad_nested_post ("id", `String "dup"))) in
  Alcotest.(check bool) "duplicate post key refuses row" true (Option.is_none decoded);
  let decoded = check_rejection_count
      "duplicate optional post key short-circuits before nested decoders" 0
      (fun () ->
         decode
           (prepend_field
              (prepend_field bad_nested_post ("hearth", `String "a"))
              ("hearth", `String "b"))) in
  Alcotest.(check bool) "duplicate optional post key refuses row" true (Option.is_none decoded);
  let decoded = check_rejection_count
      "duplicate key inside origin short-circuits before producer validation" 0
      (fun () ->
         decode
           (prepend_field canonical_post ("origin",
              `Assoc ["source", `String "fusion"; "source", `String "fusion";
                      "fusion_run_id", `String "r1";
                      "fusion_producer", `String "bad/producer"]))) in
  Alcotest.(check bool) "duplicate origin key refuses row" true (Option.is_none decoded);
  let decoded = check_rejection_count
      "duplicate key inside close state short-circuits before closer validation" 0
      (fun () ->
         decode
           (prepend_field canonical_post ("closed",
              `Assoc ["closed_by", `String "bad/closer"; "closed_at", `Float 1.;
                      "closed_at", `Float 2.]))) in
  Alcotest.(check bool) "duplicate close key refuses row" true (Option.is_none decoded);
  (match decode (prepend_field canonical_post ("attachment_ids", `List [`String " att-1 "; `String "att-2"])) with
   | Some decoded_post ->
     Alcotest.(check (list string)) "post attachment_ids trimmed in order"
       ["att-1"; "att-2"] decoded_post.attachment_ids
   | None -> Alcotest.fail "valid post attachment_ids was rejected");
  Alcotest.(check bool) "blank post attachment_id rejected" true
    (Option.is_none
       (decode (prepend_field canonical_post ("attachment_ids", `List [`String "   "]))));
  let comment = match Masc_board_handlers.Board_core.add_comment
      ~reader:Masc_board_handlers.Board_access.Operator store ~lookup:nobody_declared
      ~post_id:(Board.Post_id.to_string post.id) ~author:"reader"
      ~content:"single pass comment" () with
    | Ok comment -> comment
    | Error error -> Alcotest.fail (Board.show_board_error error) in
  let canonical_comment = Masc_board_handlers.Board_core.comment_to_yojson comment in
  let decode_comment = Masc_board_handlers.Board_votes_json.comment_of_yojson in
  let bad_audience_comment =
    replace_key canonical_comment "audience"
      (`Assoc ["kind", `String "targets"; "targets", `List [`String "bad/target"]])
  in
  let decoded = check_rejection_count
      "duplicate null parent_id short-circuits before nested audience" 0
      (fun () -> decode_comment (prepend_field bad_audience_comment ("parent_id", `Null))) in
  Alcotest.(check bool) "duplicate null parent_id refuses comment" true (Option.is_none decoded);
  (match decode_comment (prepend_field canonical_comment ("attachment_ids", `List [`String " c-att "])) with
   | Some decoded_comment ->
     Alcotest.(check (list string)) "comment attachment_ids trimmed"
       ["c-att"] decoded_comment.attachment_ids
   | None -> Alcotest.fail "valid comment attachment_ids was rejected");
  Alcotest.(check bool) "non-list comment attachment_ids rejected" true
    (Option.is_none
       (decode_comment (prepend_field canonical_comment ("attachment_ids", `String "c-att"))))
;;

let check_origin_producer_codec canonical =
  let origin producer = `Assoc
      [ "source", `String "fusion"; "fusion_run_id", `String "fus-7"
      ; "fusion_producer", producer ] in
  let accepted = canonical
      |> fun row -> replace_key row "author" (`String "transferred-owner")
      |> fun row -> replace_key row "origin" (origin (`String "  origin-test  ")) in
  let decoded = check_rejection_count "valid producer emits no rejection" 0
      (fun () -> decode accepted) in
  (match decoded with
   | Some post ->
     Alcotest.(check string) "transferred author remains independent of origin"
       "transferred-owner" (Board.Agent_id.to_string post.author);
     Alcotest.(check (option string)) "producer is canonicalized on decode"
       (Some "origin-test")
         (Option.bind post.origin (fun o ->
              Option.map Board.Agent_id.to_string o.Board.fusion_producer))
   | None -> Alcotest.fail "valid canonical producer with transferred author was rejected");
  let rejected = replace_key canonical "origin" (origin (`String "bad/producer")) in
  List.iter (fun row ->
    let decoded = check_rejection_count
        "invalid nested producer is diagnosed once despite an incomplete outer row" 1
        (fun () -> decode row) in
    Alcotest.(check bool) "invalid producer rejects the row" true (Option.is_none decoded))
    [rejected; remove_key rejected "body"];
  let malformed = replace_key canonical "origin" (origin (`Int 7)) in
  let decoded = check_rejection_count "malformed producer shape avoids agent validation" 0
      (fun () -> decode malformed) in
  Alcotest.(check bool) "malformed producer rejects the row" true (Option.is_none decoded)
;;

let test_codec_round_trip () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let tr = Ids.Turn_ref.make ~trace_id:"trace-abc" ~absolute_turn:42 in
  let origin = make_origin ~fusion_producer:"origin-test" ~turn_ref:tr ~source:"fusion" ~fusion_run_id:"fus-7" () in
  let post = create store ~origin ~content:"round trip" in
  let canonical = Masc_board_handlers.Board_core.post_to_yojson post in
  check_origin_producer_codec canonical;
  let decoded =
    match decode canonical with
    | Some p -> p
    | None -> Alcotest.fail "encode/decode dropped the post"
  in
  match decoded.origin with
  | Some (o : Board.post_origin) ->
    Alcotest.(check (option string))
      "turn_ref preserved" (Some "trace-abc#42")
      (Option.map Ids.Turn_ref.to_string o.turn_ref);
    Alcotest.(check (option string)) "source preserved" (Some "fusion") o.source;
    Alcotest.(check (option string))
      "fusion_run_id preserved" (Some "fus-7") o.fusion_run_id
  | None -> Alcotest.fail "origin lost in round trip"
;;

let test_codec_absent_origin () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create_no_origin store ~content:"no origin" in
  Alcotest.(check bool) "post created without origin" true (Option.is_none post.origin);
  let decoded =
    match decode (Masc_board_handlers.Board_core.post_to_yojson post) with
    | Some p -> p
    | None -> Alcotest.fail "round trip dropped origin-less post"
  in
  Alcotest.(check bool) "absent origin decodes to None" true (Option.is_none decoded.origin)
;;

let test_malformed_origin_rejected () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let tr = Ids.Turn_ref.make ~trace_id:"t" ~absolute_turn:1 in
  let post = create store ~origin:(make_origin ~turn_ref:tr ()) ~content:"malformed origin" in
  let json = Masc_board_handlers.Board_core.post_to_yojson post in
  Alcotest.(check bool)
    "non-object origin rejected"
    true
    (Option.is_none (decode (replace_key json "origin" (`Int 5))));
  let bad_origin =
    `Assoc [ "turn_ref", `String "no-separator"; "source", `String "fusion" ]
  in
  Alcotest.(check bool)
    "malformed turn_ref rejected"
    true
    (Option.is_none (decode (replace_key json "origin" bad_origin)));
  Alcotest.(check bool)
    "empty origin rejected"
    true
    (Option.is_none (decode (replace_key json "origin" (`Assoc []))))
;;

let test_current_post_schema_is_exact () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create_no_origin store ~content:"current schema" in
  let json = Masc_board_handlers.Board_core.post_to_yojson post in
  List.iter
    (fun field ->
       Alcotest.(check bool)
         (field ^ " is required")
         true
         (Option.is_none (decode (remove_key json field))))
    (* Every key post_of_yojson reads with a required_* combinator, and only
       those. "content" and "score" were in this list and are in no post:
       content and score left the post in #31188 -- content copied body and
       score was votes_up - votes_down. Removing either changed nothing, so the
       case failed on the very field it was asserting about. *)
    [ "id"
    ; "author"
    ; "title"
    ; "body"
    ; "post_kind"
    ; "visibility"
    ; "created_at"
    ; "content_updated_at"
    ; "updated_at"
    ; "expires_at"
    ; "votes_up"
    ; "votes_down"
    ; "reply_count"
    ; "pinned"
    ];
  let rejected label candidate =
    Alcotest.(check bool) label true (Option.is_none (decode candidate))
  in
  rejected
    "legacy meta_json rejected"
    (prepend_field json ("meta_json", `String "{}"));
  rejected "unknown field rejected" (prepend_field json ("unknown", `Int 1));
  rejected "duplicate field rejected" (prepend_field json ("id", `String "duplicate"));
  rejected
    "string timestamp rejected"
    (replace_key json "updated_at" (`String "1.0"));
  rejected "float counter rejected" (replace_key json "votes_up" (`Float 0.0));
  rejected "string bool rejected" (replace_key json "pinned" (`String "false"));
  (* No content/score case. PR #31188 took both out of the post: content was a
     copy of body, and score was votes_up - votes_down. A post carrying either
     is a post with an extra key, which the decoder ignores like any other. *)
  rejected
    "classification mismatch rejected"
    (prepend_field json ("classification_reason", `String "fabricated"))
;;

let test_current_comment_schema_is_exact () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create_no_origin store ~content:"comment parent" in
  let comment =
    match
      Masc_board_handlers.Board_core.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        store
        ~lookup:nobody_declared
        ~post_id:(Board.Post_id.to_string post.id)
        ~author:"commenter"
        ~content:"current comment"
        ()
    with
    | Ok comment -> comment
    | Error error -> Alcotest.failf "add_comment failed: %s" (Board.show_board_error error)
  in
  let json = Masc_board_handlers.Board_core.comment_to_yojson comment in
  let decode_comment = Masc_board_handlers.Board_votes_json.comment_of_yojson in
  Alcotest.(check bool)
    "canonical comment round trip"
    true
    (Option.is_some (decode_comment json));
  List.iter
    (fun field ->
       Alcotest.(check bool)
         (field ^ " is required")
         true
         (Option.is_none (decode_comment (remove_key json field))))
    [ "id"
    ; "post_id"
    ; "parent_id"
    ; "author"
    ; "content"
    ; "created_at"
    ; "expires_at"
    ; "votes_up"
    ; "votes_down"
      (* No "score": #31188 took the derived field off comments too, and
         comment_to_yojson does not write one. Removing a key the document
         never carries leaves the document unchanged. *)
    ];
  Alcotest.(check bool)
    "malformed parent id rejected"
    true
    (Option.is_none
       (decode_comment (replace_key json "parent_id" (`String ""))));
  (* No score case. #31188 took the derived field off comments, and
     [replace_key] only rewrites a key that is there -- on a document without
     one it changes nothing, so the case asserted about a document it had not
     modified. An added key is covered by the unknown-field case below. *)
  Alcotest.(check bool)
    "comment unknown field rejected"
    true
    (Option.is_none (decode_comment (prepend_field json ("unknown", `Int 1))))
;;

let test_current_reaction_schema_is_exact () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create_no_origin store ~content:"reaction parent" in
  let user_id =
    match Board.Agent_id.of_string "reaction-user" with
    | Ok user_id -> user_id
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  let reaction : Board.reaction =
    { target = Board.Reaction_post_target post.id
    ; user_id
    ; emoji = "👍"
    ; created_at = Time_compat.now ()
    }
  in
  let json = Masc_board_handlers.Board_core.reaction_to_yojson reaction in
  let decode_reaction = Masc_board_handlers.Board_core.reaction_of_yojson in
  Alcotest.(check bool)
    "canonical reaction round trip"
    true
    (Option.is_some (decode_reaction json));
  List.iter
    (fun field ->
       Alcotest.(check bool)
         (field ^ " is required")
         true
         (Option.is_none (decode_reaction (remove_key json field))))
    [ "target_type"; "target_id"; "user_id"; "emoji"; "created_at" ];
  let rejected label candidate =
    Alcotest.(check bool) label true (Option.is_none (decode_reaction candidate))
  in
  rejected "unknown field rejected" (prepend_field json ("unknown", `Int 1));
  rejected
    "duplicate field rejected"
    (prepend_field json ("emoji", `String "👍"));
  rejected
    "uppercase target type rejected"
    (replace_key json "target_type" (`String "POST"));
  rejected
    "non-canonical target id rejected"
    (replace_key json "target_id" (`String " padded "));
  rejected
    "non-canonical user id rejected"
    (replace_key json "user_id" (`String " reaction-user "));
  rejected
    "unsupported emoji rejected"
    (replace_key json "emoji" (`String "x"));
  rejected "integer timestamp rejected" (replace_key json "created_at" (`Int 1));
  rejected "zero timestamp rejected" (replace_key json "created_at" (`Float 0.0))
;;

let test_current_sub_board_schema_is_exact () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  (match Masc_board_handlers.Board_core.reload_sub_boards store with
   | Ok _ -> ()
   | Error (path, error) -> Alcotest.failf "load %s: %s" path (Printexc.to_string error));
  let sub_board =
    match
      Masc_board_handlers.Board_core.create_sub_board
        store
        ~slug:"current-space"
        ~name:"Current"
        ~description:"Exact current sub-board"
        ~owner:"space-owner"
        ~members:[ "space-member" ]
        ()
    with
    | Ok sub_board -> sub_board
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  let json = Masc_board_handlers.Board_core.sub_board_to_yojson sub_board in
  let decode_sub_board = Masc_board_handlers.Board_core.sub_board_of_yojson in
  Alcotest.(check bool)
    "canonical sub-board round trip"
    true
    (Option.is_some (decode_sub_board json));
  List.iter
    (fun field ->
       Alcotest.(check bool)
         (field ^ " is required")
         true
         (Option.is_none (decode_sub_board (remove_key json field))))
    [ "id"
    ; "slug"
    ; "name"
    ; "description"
    ; "owner"
    ; "members"
    ; "access"
    ; "created_at"
    ; "post_count"
    ];
  let rejected label candidate =
    Alcotest.(check bool) label true (Option.is_none (decode_sub_board candidate))
  in
  rejected "unknown field rejected" (prepend_field json ("unknown", `Int 1));
  rejected
    "duplicate field rejected"
    (prepend_field json ("slug", `String "current-space"));
  rejected "uppercase slug rejected" (replace_key json "slug" (`String "Current"));
  rejected "uppercase access rejected" (replace_key json "access" (`String "OPEN"));
  rejected "integer timestamp rejected" (replace_key json "created_at" (`Int 1));
  rejected "nonzero derived count rejected" (replace_key json "post_count" (`Int 1));
  rejected
    "owner must remain first member"
    (replace_key json "members" (`List [ `String "space-member" ]));
  rejected
    "duplicate member rejected"
    (replace_key
       json
       "members"
       (`List
          [ `String "space-owner"
          ; `String "space-member"
          ; `String "space-member"
          ]));
  rejected
    "malformed member rejected"
    (replace_key
       json
       "members"
       (`List [ `String "space-owner"; `String "not valid" ]))
;;

let test_sub_board_update_rejects_invalid_members () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  (match Masc_board_handlers.Board_core.reload_sub_boards store with
   | Ok _ -> ()
   | Error (path, error) -> Alcotest.failf "load %s: %s" path (Printexc.to_string error));
  let sub_board =
    match
      Masc_board_handlers.Board_core.create_sub_board
        store
        ~slug:"update-space"
        ~name:"Before"
        ~description:""
        ~owner:"update-owner"
        ~members:[ "existing-member" ]
        ()
    with
    | Ok sub_board -> sub_board
    | Error error -> Alcotest.fail (Board.show_board_error error)
  in
  let sub_board_id = Board.Sub_board_id.to_string sub_board.id in
  (match
     Masc_board_handlers.Board_core.update_sub_board
       store
       ~sub_board_id
       ~members:[ "replacement"; "not valid" ]
       ()
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "invalid member update must fail");
  match Masc_board_handlers.Board_core.get_sub_board store ~sub_board_id with
  | Error error -> Alcotest.fail (Board.show_board_error error)
  | Ok current ->
    Alcotest.(check (list string))
      "failed update preserves members"
      [ "update-owner"; "existing-member" ]
      (List.map Board.Agent_id.to_string current.members)
;;

(* Producer side: the keeper-authored origin constructor used by
   keeper_speech (request-help posts) and keeper_alert. Pins that a keeper post
   carries [origin.turn_ref = Some _] and a typed [source], with
   [fusion_run_id = None] (fusion has its own constructor at the sink). *)
let test_keeper_authored_origin_with_turn_ref () =
  let tr = Ids.Turn_ref.make ~trace_id:"keeper-trace" ~absolute_turn:7 in
  let origin = Board.keeper_authored_origin ~source:"keeper_speech" ~turn_ref:tr () in
  Alcotest.(check (option string)) "source set" (Some "keeper_speech") origin.source;
  Alcotest.(check (option string))
    "turn_ref threaded" (Some "keeper-trace#7")
    (Option.map Ids.Turn_ref.to_string origin.turn_ref);
  Alcotest.(check bool) "fusion_run_id None" true (Option.is_none origin.fusion_run_id);
  (* End-to-end: the post created with this origin carries turn_ref through the
     board codec (create -> encode -> decode). *)
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post = create store ~origin ~content:"keeper speech request-help" in
  let decoded =
    match decode (Masc_board_handlers.Board_core.post_to_yojson post) with
    | Some p -> p
    | None -> Alcotest.fail "encode/decode dropped the keeper post"
  in
  match decoded.origin with
  | Some (o : Board.post_origin) ->
    Alcotest.(check (option string))
      "post carries turn_ref" (Some "keeper-trace#7")
      (Option.map Ids.Turn_ref.to_string o.turn_ref);
    Alcotest.(check (option string)) "post carries source" (Some "keeper_speech") o.source
  | None -> Alcotest.fail "keeper post origin lost in round trip"
;;

let test_keeper_authored_origin_without_turn_ref () =
  (* Scoped-down path (e.g. keeper_alert): origin is present with a typed source
     but no fabricated turn_ref. *)
  let origin = Board.keeper_authored_origin ~source:"keeper_alert" () in
  Alcotest.(check (option string)) "source set" (Some "keeper_alert") origin.source;
  Alcotest.(check bool) "turn_ref None (not fabricated)" true (Option.is_none origin.turn_ref);
  Alcotest.(check bool) "fusion_run_id None" true (Option.is_none origin.fusion_run_id)
;;

let test_index_lookup_hit_and_miss () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let tr = Ids.Turn_ref.make ~trace_id:"idx-trace" ~absolute_turn:9 in
  let origin = make_origin ~fusion_producer:"origin-test" ~turn_ref:tr ~fusion_run_id:"run-xyz" () in
  let post = create store ~origin ~content:"indexed" in
  let pid = Board.Post_id.to_string post.id in
  (match Masc_board_handlers.Board_core.find_post_by_turn_ref store ~turn_ref:(Ids.Turn_ref.to_string tr) with
   | Some p -> Alcotest.(check string) "turn_ref index hit" pid (Board.Post_id.to_string p.id)
   | None -> Alcotest.fail "turn_ref index miss");
  (match Masc_board_handlers.Board_core.find_post_by_run_id store ~run_id:"run-xyz" with
   | Some p -> Alcotest.(check string) "run_id index hit" pid (Board.Post_id.to_string p.id)
   | None -> Alcotest.fail "run_id index miss");
  Alcotest.(check bool) "absent turn_ref -> None (no scan)" true
    (Option.is_none (Masc_board_handlers.Board_core.find_post_by_turn_ref store ~turn_ref:"absent#0"));
  Alcotest.(check bool) "absent run_id -> None (no scan)" true
    (Option.is_none (Masc_board_handlers.Board_core.find_post_by_run_id store ~run_id:"nope"))
;;

let test_index_rebuilt_on_load () =
  let store1 = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store1;
  let tr = Ids.Turn_ref.make ~trace_id:"load-trace" ~absolute_turn:3 in
  let origin = make_origin ~fusion_producer:"origin-test" ~turn_ref:tr ~fusion_run_id:"load-run" () in
  let _ = create store1 ~origin ~content:"persisted with origin" in
  (* Fresh store loads from the same MASC_BASE_PATH persist file. *)
  let store2 = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  (match Masc_board_handlers.Board_votes_json.load_persisted_posts store2 with
   | Ok n when n >= 1 -> ()
   | Ok n -> Alcotest.failf "expected >= 1 loaded post, got %d" n
   | Error (p, e) -> Alcotest.failf "load failed: %s (%s)" p (Printexc.to_string e));
  Alcotest.(check bool) "turn_ref index rebuilt on load" true
    (Option.is_some
       (Masc_board_handlers.Board_core.find_post_by_turn_ref store2 ~turn_ref:(Ids.Turn_ref.to_string tr)));
  Alcotest.(check bool) "run_id index rebuilt on load" true
    (Option.is_some (Masc_board_handlers.Board_core.find_post_by_run_id store2 ~run_id:"load-run"))
;;

let test_index_pruned_on_sweep () =
  let store = Masc_board_handlers.Board_core.create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  ignore (Result.get_ok (Board.reload_votes store));
  ignore (Result.get_ok (Board.reload_reactions store));
  let tr = Ids.Turn_ref.make ~trace_id:"sweep-trace" ~absolute_turn:5 in
  let origin = make_origin ~fusion_producer:"origin-test" ~turn_ref:tr ~fusion_run_id:"sweep-run" () in
  let post = create store ~origin ~content:"to be swept" in
  let key = Ids.Turn_ref.to_string tr in
  Alcotest.(check bool) "indexed before sweep" true
    (Stdlib.Hashtbl.mem store.posts_by_turn_ref key);
  (* Force-expire the post in place (epoch + 1s is < now), then sweep. *)
  let expired = { post with expires_at = 1.0 } in
  Stdlib.Hashtbl.replace store.posts (Board.Post_id.to_string post.id) expired;
  let _ : int * int = Masc_board_handlers.Board_core.sweep store in
  Alcotest.(check bool) "post removed by sweep" true
    (Option.is_none (Masc_board_handlers.Board_core.find_post_by_turn_ref store ~turn_ref:key));
  (* Direct index check: [find_post_by_*] would return None even with a stale
     key (double-lookup), so prove the prune against the index table itself. *)
  Alcotest.(check bool) "turn_ref index pruned" false
    (Stdlib.Hashtbl.mem store.posts_by_turn_ref key);
  Alcotest.(check bool) "run_id index pruned" false
    (Stdlib.Hashtbl.mem store.posts_by_run_id "sweep-run")
;;

let () =
  Alcotest.run
    "board_persistence_schema"
    [ ( "current rows"
      , [ Alcotest.test_case "post decoder preserves nested validation stages" `Quick
            (with_eio test_post_decoder_retains_nested_rejections)
        ; Alcotest.test_case "close decoder validates only a complete shape" `Quick
            (with_eio test_closed_decoder_validates_only_a_complete_close_shape)
        ; Alcotest.test_case "comment decoder preserves nested validation stages" `Quick
            (with_eio test_comment_decoder_retains_nested_rejections)
        ; Alcotest.test_case "audience decoder preserves target validation" `Quick
            (with_eio test_audience_decoder_preserves_target_boundary)
        ; Alcotest.test_case "single-pass decoders guard duplicate keys and attachments" `Quick
            (with_eio test_single_pass_duplicate_and_attachment_guards)
        ; Alcotest.test_case "origin round trip" `Quick (with_eio test_codec_round_trip)
        ; Alcotest.test_case "absent origin -> None" `Quick (with_eio test_codec_absent_origin)
        ; Alcotest.test_case
            "malformed origin rejects row"
            `Quick
            (with_eio test_malformed_origin_rejected)
        ; Alcotest.test_case
            "current post schema is exact"
            `Quick
            (with_eio test_current_post_schema_is_exact)
        ; Alcotest.test_case
            "current comment schema is exact"
            `Quick
            (with_eio test_current_comment_schema_is_exact)
        ; Alcotest.test_case
            "current reaction schema is exact"
            `Quick
            (with_eio test_current_reaction_schema_is_exact)
        ; Alcotest.test_case
            "current sub-board schema is exact"
            `Quick
            (with_eio test_current_sub_board_schema_is_exact)
        ; Alcotest.test_case
            "sub-board update rejects invalid members"
            `Quick
            (with_eio test_sub_board_update_rejects_invalid_members)
        ; Alcotest.test_case
            "keeper-authored origin carries turn_ref"
            `Quick
            (with_eio test_keeper_authored_origin_with_turn_ref)
        ; Alcotest.test_case
            "keeper-authored origin without turn_ref (scoped)"
            `Quick
            (with_eio test_keeper_authored_origin_without_turn_ref)
        ] )
    ; ( "index"
      , [ Alcotest.test_case
            "find_post_by_turn_ref / run_id hit + miss"
            `Quick
            (with_eio test_index_lookup_hit_and_miss)
        ; Alcotest.test_case
            "indexes rebuilt on load"
            `Quick
            (with_eio test_index_rebuilt_on_load)
        ; Alcotest.test_case
            "indexes pruned on sweep"
            `Quick
            (with_eio test_index_pruned_on_sweep)
        ] )
    ]
;;
