(* What the [share] table would show (RFC accounts-read-a-running-installation
   3.7). The counts of a hearth agree with what the shared routes show, a Direct
   post is counted apart and never shown, the preview holds names and numbers
   and no text of a post, and the lines for the terminal say what is wrong. *)

open Alcotest
open Masc

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

let fresh_base_path () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-share-preview-%d-%06x" (Unix.getpid ()) (Random.bits ()))
  in
  Fs_compat.mkdir_p dir;
  Unix.putenv "MASC_BASE_PATH" dir;
  dir
;;

(* A Direct post needs a declared target, so every name written after [@] is a
   Keeper here. *)
let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))
;;

let with_board f () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (fresh_base_path ());
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok
    (Board_dispatch.init_jsonl
       ~base_path:(Env_config_core.base_path ())
       ~recipient_lookup:every_name_declared
       ());
  f ()
;;

let operator = Masc_board_handlers.Board_access.Operator
let anonymous = Masc_board_handlers.Board_access.Anonymous

let config_of text =
  match Share_config.of_toml (Otoml.Parser.from_string text) with
  | Ok config -> config
  | Error message -> failf "bad fixture settings: %s" message
;;

let create_post ?hearth ?attachment_ids ~visibility ~title content =
  match
    Board_dispatch.create_post
      ~author:"author-marker"
      ~content
      ~title
      ~post_kind:Board.Human_post
      ~visibility
      ?hearth
      ?attachment_ids
      ()
  with
  | Ok post -> post
  | Error error -> fail (Board.Post_publication_failure.to_string error)
;;

let add_comment ~(post : Board.post) content =
  match
    Board_dispatch.add_comment
      ~reader:operator
      ~post_id:(Board.Post_id.to_string post.id)
      ~author:"bob"
      ~content
      ()
  with
  | Ok (_ : Board.comment) -> ()
  | Error error -> fail (Board.show_board_error error)
;;

let create_sub_board ~slug =
  match
    Board_dispatch.create_sub_board
      ~reader:operator
      ~slug
      ~name:"SUB-BOARD-NAME-MARKER"
      ~description:"about the crew"
      ~owner:"owner-marker"
      ()
  with
  | Ok board -> board
  | Error error -> fail (Board.show_board_error error)
;;

let first_attachment = "att_" ^ String.make 64 'a'
let second_attachment = "att_" ^ String.make 64 'b'

(* The operator chose four hearths: [open] holds one post of each visibility,
   [crew] has a sub-board, [direct-only] holds a Direct post only and [empty]
   holds nothing. [other] was not chosen. *)
let chosen =
  config_of
    "[share]\nboard_hearths = [\"open\", \"crew\", \"direct-only\", \"empty\"]\n"
;;

type fixture = { shown_in_open : Board.post list }

let make_fixture () =
  let public_one =
    create_post
      ~hearth:"open"
      ~visibility:Board.Public
      ~attachment_ids:[ first_attachment; second_attachment ]
      ~title:"TITLE-MARKER-ONE"
      "BODY-MARKER-ONE"
  in
  let public_two =
    create_post
      ~hearth:"open"
      ~visibility:Board.Public
      ~attachment_ids:[ first_attachment ]
      ~title:"TITLE-MARKER-TWO"
      "BODY-MARKER-TWO"
  in
  let unlisted =
    create_post ~hearth:"open" ~visibility:Board.Unlisted ~title:"TITLE-UNLISTED" "unlisted"
  in
  let internal =
    create_post ~hearth:"open" ~visibility:Board.Internal ~title:"TITLE-INTERNAL" "internal"
  in
  let direct =
    create_post
      ~hearth:"open"
      ~visibility:Board.Direct
      ~title:"TITLE-DIRECT"
      "DIRECT-MARKER @bob"
  in
  add_comment ~post:public_one "first comment";
  add_comment ~post:public_one "second comment";
  add_comment ~post:internal "third comment";
  add_comment ~post:direct "a comment on a post that is never shown";
  ignore (create_sub_board ~slug:"crew" : Board.sub_board);
  ignore
    (create_post ~hearth:"crew" ~visibility:Board.Public ~title:"TITLE-CREW" "crew"
     : Board.post);
  ignore
    (create_post
       ~hearth:"direct-only"
       ~visibility:Board.Direct
       ~title:"TITLE-ALONE"
       "ALONE @bob"
     : Board.post);
  ignore
    (create_post ~hearth:"other" ~visibility:Board.Public ~title:"TITLE-OTHER" "other"
     : Board.post);
  ignore
    (create_post ~visibility:Board.Public ~title:"TITLE-NO-HEARTH" "no hearth"
     : Board.post);
  { shown_in_open = [ public_one; public_two; unlisted; internal ] }
;;

(* The Board read of the server route itself, so the reader, the choice of
   posts and the sub-board slugs are the ones the route uses. A route that read
   as an anonymous reader would count no Direct post, one that chose posts with
   [Shared_post.selected] would drop them, and one that named a sub-board by its
   name and not its slug would find none; each changes a number below. *)
let rows () =
  match Server_share_preview_http.board_hearths chosen with
  | Ok rows -> rows
  | Error _ -> fail "the preview route could not read the Board"
;;

let row_named name rows =
  match List.find_opt (fun (row : Share_preview.hearth) -> String.equal row.name name) rows with
  | Some row -> row
  | None -> failf "no row for the hearth %s" name
;;

let test_a_hearth_is_counted_apart_from_what_is_never_shown () =
  let rows = rows () in
  check
    (list string)
    "one row for each name of the table, in its order"
    [ "open"; "crew"; "direct-only"; "empty" ]
    (List.map (fun (row : Share_preview.hearth) -> row.name) rows);
  let counts (row : Share_preview.hearth) =
    [ row.public; row.unlisted; row.internal; row.direct; row.comments; row.post_attachments ]
  in
  check
    (list int)
    "open: two public, one unlisted, one internal, one direct; the comments of the \
     shown posts only; two attachments, one of them on two posts"
    [ 2; 1; 1; 1; 3; 2 ]
    (counts (row_named "open" rows));
  check
    (list int)
    "crew: one public post"
    [ 1; 0; 0; 0; 0; 0 ]
    (counts (row_named "crew" rows));
  check
    (list int)
    "direct-only: the Direct post is counted and nothing is shown"
    [ 0; 0; 0; 1; 0; 0 ]
    (counts (row_named "direct-only" rows));
  check (list int) "empty: nothing" [ 0; 0; 0; 0; 0; 0 ] (counts (row_named "empty" rows));
  check
    (list bool)
    "only crew has a sub-board"
    [ false; true; false; false ]
    (List.map (fun (row : Share_preview.hearth) -> row.sub_board) rows)
;;

let test_the_dates_are_those_of_the_shown_posts fixture () =
  let open_row = row_named "open" (rows ()) in
  let created = List.map (fun (post : Board.post) -> post.created_at) fixture.shown_in_open in
  check
    (option (float 0.))
    "the oldest shown post"
    (Some (List.fold_left Float.min Float.infinity created))
    open_row.oldest;
  check
    (option (float 0.))
    "the newest shown post"
    (Some (List.fold_left Float.max Float.neg_infinity created))
    open_row.newest;
  let rows = rows () in
  check
    (option (float 0.))
    "no shown post, no date"
    None
    (row_named "direct-only" rows).oldest;
  check (option (float 0.)) "and no newest date" None (row_named "empty" rows).newest
;;

(* The number the shared hearths route reports for a hearth is the number of
   posts a reader of the account server finds in it. *)
let test_the_shown_counts_are_those_of_the_shared_hearths () =
  let shared =
    Board_dispatch.list_hearths
      ~reader:anonymous
      ~choose:(Shared_post.selected chosen)
      ()
  in
  let previewed =
    List.filter_map
      (fun (row : Share_preview.hearth) ->
         match row.public + row.unlisted + row.internal with
         | 0 -> None
         | shown -> Some (row.name, shown))
      (rows ())
  in
  check
    (list (pair string int))
    "the same hearths with the same counts"
    (List.sort compare shared)
    (List.sort compare previewed)
;;

let test_the_preview_holds_no_text_of_a_post () =
  let preview =
    { Share_preview.table = Share_preview.Table_read
    ; restart_needed = false
    ; board_hearths = rows ()
    ; wiki_pages = []
    ; artifacts = []
    }
  in
  let text =
    String.concat
      "\n"
      (Yojson.Safe.to_string (Share_preview.to_yojson preview) :: Share_preview.render preview)
  in
  let contains needle =
    let length = String.length needle in
    let rec from index =
      index + length <= String.length text
      && (String.equal (String.sub text index length) needle || from (index + 1))
    in
    from 0
  in
  List.iter
    (fun marker -> check bool (marker ^ " is not in the preview") false (contains marker))
    [ "TITLE-MARKER"
    ; "BODY-MARKER"
    ; "TITLE-DIRECT"
    ; "DIRECT-MARKER"
    ; "TITLE-OTHER"
    ; "TITLE-NO-HEARTH"
    ; "author-marker"
    ; "owner-marker"
    ; "SUB-BOARD-NAME-MARKER"
    ]
;;

(* A Board list returns 50 posts unless it is asked for more. A hearth that
   holds more than that is still counted whole, or the preview would show a
   smaller hearth than the shared routes serve. *)
let more_than_a_default_page = 120

let test_a_busy_hearth_is_counted_in_full () =
  for number = 1 to more_than_a_default_page do
    ignore
      (create_post
         ~hearth:"empty"
         ~visibility:Board.Public
         ~title:(Printf.sprintf "TITLE-BULK-%03d" number)
         (Printf.sprintf "BODY-BULK-%03d" number)
       : Board.post)
  done;
  check
    int
    "every public post of the hearth is counted"
    more_than_a_default_page
    (row_named "empty" (rows ())).public
;;

(* Without a Board. *)

let hearth ?(oldest = None) ?(newest = None) ?(sub_board = false) name counts =
  match counts with
  | [ public; unlisted; internal; direct; comments; post_attachments ] ->
    { Share_preview.name
    ; public
    ; unlisted
    ; internal
    ; direct
    ; comments
    ; post_attachments
    ; oldest
    ; newest
    ; sub_board
    }
  | _ -> failf "the fixture hearth %s has no six counts" name
;;

let artifact_id = "artifact-0123456789abcdef0123456789abcdef"

let sample =
  { Share_preview.table = Share_preview.Table_read
  ; restart_needed = true
  ; board_hearths =
      [ hearth
          ~oldest:(Some 1_764_547_200.)
          ~newest:(Some 1_764_633_600.5)
          "open"
          [ 2; 1; 1; 1; 3; 2 ]
      ; hearth "typo" [ 0; 0; 0; 0; 0; 0 ]
      ; hearth "solo" [ 0; 0; 0; 2; 0; 0 ]
      ; hearth ~sub_board:true "crew" [ 0; 0; 0; 0; 0; 0 ]
      ]
  ; wiki_pages =
      [ "runbook", Share_preview.Found
      ; "gone", Share_preview.Missing
      ; "broken", Share_preview.Unreadable
      ]
  ; artifacts = [ artifact_id, Share_preview.Found ]
  }
;;

let test_the_json_round_trips () =
  let round_trip what preview =
    match Share_preview.of_yojson (Share_preview.to_yojson preview) with
    | Ok read -> check bool what true (read = preview)
    | Error message -> failf "%s: %s" what message
  in
  round_trip "a preview with every kind of row" sample;
  round_trip
    "a table that does not read"
    (Share_preview.unreadable_table ~restart_needed:true "runtime.toml parse error: x");
  round_trip
    "nothing chosen"
    { Share_preview.table = Share_preview.Table_read
    ; restart_needed = false
    ; board_hearths = []
    ; wiki_pages = []
    ; artifacts = []
    }
;;

let test_an_answer_that_is_not_a_preview_is_an_error () =
  List.iter
    (fun (what, json) ->
       match Share_preview.of_yojson json with
       | Ok _ -> failf "%s was read as a preview" what
       | Error message ->
         check bool (what ^ ": the error names the preview") true
           (String.length message > 0))
    [ "an empty object", `Assoc []
    ; "a list", `List []
    ; ( "a restart flag that is not a boolean"
      , `Assoc
          [ "table", `Assoc [ "state", `String "read" ]
          ; "restart_needed", `String "yes"
          ; "board_hearths", `List []
          ; "wiki_pages", `List []
          ; "artifacts", `List []
          ] )
    ; ( "a state nobody names"
      , `Assoc
          [ "table", `Assoc [ "state", `String "read" ]
          ; "restart_needed", `Bool false
          ; "board_hearths", `List []
          ; "wiki_pages", `List [ `Assoc [ "slug", `String "a"; "state", `String "lost" ] ]
          ; "artifacts", `List []
          ] )
    ]
;;

let test_when_a_restart_is_needed () =
  let table text = Ok (config_of text) in
  let ops = table "[share]\nboard_hearths = [\"ops\"]\n" in
  let dev = table "[share]\nboard_hearths = [\"dev\"]\n" in
  let needed what ~active ~on_disk expected =
    check bool what expected (Share_preview.restart_needed ~active ~on_disk)
  in
  needed "no table held yet: the next request reads the file" ~active:None ~on_disk:ops false;
  needed "the same table" ~active:(Some ops) ~on_disk:ops false;
  needed "another table" ~active:(Some ops) ~on_disk:dev true;
  needed
    "the held table did not read and the file does now"
    ~active:(Some (Error "bad"))
    ~on_disk:ops
    true;
  needed
    "the held table read and the file does not now"
    ~active:(Some ops)
    ~on_disk:(Error "bad")
    true;
  needed
    "neither reads: every route answers 503 under either"
    ~active:(Some (Error "bad"))
    ~on_disk:(Error "worse")
    false
;;

let test_what_needs_attention () =
  let with_ ?(table = Share_preview.Table_read) ?(hearths = []) ?(wiki = []) ?(artifacts = []) () =
    { Share_preview.table
    ; restart_needed = true
    ; board_hearths = hearths
    ; wiki_pages = wiki
    ; artifacts
    }
  in
  let shows = hearth "open" [ 1; 0; 0; 0; 0; 0 ] in
  let attention what expected preview =
    check bool what expected (Share_preview.needs_attention preview)
  in
  attention "nothing chosen is a table that works" false (with_ ());
  attention "a hearth that shows a post" false (with_ ~hearths:[ shows ] ());
  attention
    "a sub-board with no post still shows"
    false
    (with_ ~hearths:[ hearth ~sub_board:true "crew" [ 0; 0; 0; 0; 0; 0 ] ] ());
  attention
    "a hearth that shows nothing"
    true
    (with_ ~hearths:[ shows; hearth "typo" [ 0; 0; 0; 0; 0; 0 ] ] ());
  attention
    "a hearth that holds only Direct posts"
    true
    (with_ ~hearths:[ hearth "solo" [ 0; 0; 0; 3; 0; 0 ] ] ());
  attention "a wiki page that is there" false (with_ ~wiki:[ "a", Share_preview.Found ] ());
  attention "a wiki page that is missing" true (with_ ~wiki:[ "a", Share_preview.Missing ] ());
  attention
    "a wiki page that does not read"
    true
    (with_ ~wiki:[ "a", Share_preview.Unreadable ] ());
  attention
    "an artifact that is missing"
    true
    (with_ ~artifacts:[ artifact_id, Share_preview.Missing ] ());
  attention
    "a table that does not read"
    true
    (with_ ~table:(Share_preview.Table_unreadable "bad") ())
;;

let test_the_lines_for_the_terminal () =
  let iso = Masc_domain.iso8601_of_unix_seconds in
  check
    (list string)
    "a preview with every kind of row"
    [ "runtime.toml [share]: read"
    ; "The running server holds another [share] table than this file. Restart it to use \
       this one."
    ; "Board hearths (4)"
    ; Printf.sprintf
        "  open: 4 posts shown (public 2, unlisted 1, internal 1), 3 comments, 2 post \
         attachments, posts from %s to %s"
        (iso 1_764_547_200.)
        (iso 1_764_633_600.5)
    ; "    1 direct post is never shown"
    ; "  typo: nothing is shown. No public, unlisted or internal post has this hearth and \
       no sub-board has this slug; check the spelling"
    ; "  solo: nothing is shown. No public, unlisted or internal post has this hearth and \
       no sub-board has this slug"
    ; "    2 direct posts are never shown"
    ; "  crew: 0 posts shown (public 0, unlisted 0, internal 0), 0 comments, 0 post \
       attachments, has a sub-board"
    ; "Wiki pages (3)"
    ; "  runbook: found"
    ; "  gone: missing"
    ; "  broken: unreadable"
    ; "Artifacts (1)"
    ; "  " ^ artifact_id ^ ": found"
    ]
    (Share_preview.render sample);
  check
    (list string)
    "nothing chosen"
    [ "runtime.toml [share]: read"
    ; "Nothing is chosen, so every shared route answers an empty list."
    ]
    (Share_preview.render
       { Share_preview.table = Share_preview.Table_read
       ; restart_needed = false
       ; board_hearths = []
       ; wiki_pages = []
       ; artifacts = []
       });
  check
    (list string)
    "a table that does not read says what a restart would do, and no more"
    [ "runtime.toml [share]: cannot be read: runtime.toml parse error: x"
    ; "After a restart every shared route answers 503 until this is fixed."
    ]
    (Share_preview.render
       (Share_preview.unreadable_table ~restart_needed:true "runtime.toml parse error: x"));
  check
    (list string)
    "a table the server holds as unreadable, or has not read, needs a restart once the \
     file is fixed"
    [ "runtime.toml [share]: cannot be read: runtime.toml parse error: x"
    ; "Every shared route answers 503 now or on its next request, until this is \
       fixed and the server restarts."
    ]
    (Share_preview.render
       (Share_preview.unreadable_table ~restart_needed:false "runtime.toml parse error: x"))
;;

let () =
  run
    "share_preview"
    [ ( "board"
      , [ test_case
            "a hearth is counted apart from what is never shown"
            `Quick
            (with_board (fun () ->
               let (_ : fixture) = make_fixture () in
               test_a_hearth_is_counted_apart_from_what_is_never_shown ()))
        ; test_case
            "the dates are those of the shown posts"
            `Quick
            (with_board (fun () ->
               test_the_dates_are_those_of_the_shown_posts (make_fixture ()) ()))
        ; test_case
            "the shown counts are those of the shared hearths"
            `Quick
            (with_board (fun () ->
               let (_ : fixture) = make_fixture () in
               test_the_shown_counts_are_those_of_the_shared_hearths ()))
        ; test_case
            "the preview holds no text of a post"
            `Quick
            (with_board (fun () ->
               let (_ : fixture) = make_fixture () in
               test_the_preview_holds_no_text_of_a_post ()))
        ; test_case
            "a busy hearth is counted in full"
            `Quick
            (with_board test_a_busy_hearth_is_counted_in_full)
        ] )
    ; ( "preview"
      , [ test_case "the json round trips" `Quick test_the_json_round_trips
        ; test_case
            "an answer that is not a preview is an error"
            `Quick
            test_an_answer_that_is_not_a_preview_is_an_error
        ; test_case "when a restart is needed" `Quick test_when_a_restart_is_needed
        ; test_case "what needs attention" `Quick test_what_needs_attention
        ; test_case "the lines for the terminal" `Quick test_the_lines_for_the_terminal
        ] )
    ]
;;
