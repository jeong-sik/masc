(* What the shared Board answers (RFC accounts-read-a-running-installation
   3.2 and 3.3): only what the operator chose, and only the columns the RFC
   lists. The fixture puts posts the operator chose beside posts it did not
   choose, a Direct post in a chosen hearth, and a post with no hearth, and every
   answer is read as text for what must not be there. *)

open Alcotest
open Masc

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

let fresh_base_path () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-shared-board-%d-%06x" (Unix.getpid ()) (Random.bits ()))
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

let config_of text =
  match Share_config.of_toml (Otoml.Parser.from_string text) with
  | Ok config -> config
  | Error message -> failf "bad fixture settings: %s" message
;;

(* The operator chose the hearth [open]. *)
let chosen = config_of "[share]\nboard_hearths = [\"open\"]\n"

let create_post
      ?(post_kind = Board.Human_post)
      ?hearth
      ?meta_json
      ?attachment_ids
      ~visibility
      ~title
      content
  =
  match
    Board_dispatch.create_post
      ~author:"alice"
      ~content
      ~title
      ~post_kind
      ?meta_json
      ~visibility
      ?hearth
      ?attachment_ids
      ()
  with
  | Ok post -> post
  | Error error -> fail (Board.Post_publication_failure.to_string error)
;;

type fixture =
  { public_open : Board.post
  ; unlisted_open : Board.post
  ; internal_open : Board.post
  ; direct_open : Board.post
  ; public_closed : Board.post
  ; public_no_hearth : Board.post
  }

let make_fixture () =
  let public_open =
    create_post
      ~hearth:"open"
      ~visibility:Board.Public
      ~title:"Open public"
      "OPEN-PUBLIC-BODY needle"
  in
  let unlisted_open =
    create_post ~hearth:"open" ~visibility:Board.Unlisted ~title:"Open unlisted" "unlisted body"
  in
  let internal_open =
    create_post
      ~hearth:"open"
      ~meta_json:(`Assoc [ "secret_meta", `String "META-MARKER" ])
      ~visibility:Board.Internal
      ~title:"Open internal"
      "internal body"
  in
  let direct_open =
    create_post
      ~hearth:"open"
      ~visibility:Board.Direct
      ~title:"Open direct"
      "DIRECT-MARKER @bob"
  in
  let public_closed =
    create_post
      ~hearth:"closed"
      ~visibility:Board.Public
      ~title:"CLOSED-TITLE-MARKER"
      "CLOSED-HEARTH-MARKER needle"
  in
  let public_no_hearth =
    create_post ~visibility:Board.Public ~title:"No hearth" "NO-HEARTH-MARKER"
  in
  { public_open
  ; unlisted_open
  ; internal_open
  ; direct_open
  ; public_closed
  ; public_no_hearth
  }
;;

let every_post fixture =
  [ fixture.public_open
  ; fixture.unlisted_open
  ; fixture.internal_open
  ; fixture.direct_open
  ; fixture.public_closed
  ; fixture.public_no_hearth
  ]
;;

let id_of (post : Board.post) = Board.Post_id.to_string post.id

let sorted_ids posts = List.sort String.compare (List.map id_of posts)

let add_comment ?parent_id ?attachment_ids ~post_id ~author content =
  match
    Board_dispatch.add_comment
      ~reader:operator
      ~post_id
      ~author
      ~content
      ?parent_id
      ?attachment_ids
      ()
  with
  | Ok comment -> comment
  | Error error -> fail (Board.show_board_error error)
;;

(* A GIF whose bytes, and so its digest, differ by [marker]. *)
let put_attachment ?filename ~retention marker =
  match
    Attachment_store.put
      ?filename
      ~origin:Attachment_store.User_upload
      ~created_by:"UPLOADER-MARKER"
      ~retention
      (Attachment_store.create ~base_path:(Env_config_core.base_path ()))
      ~bytes:("GIF89a\001\000\001\000\000\000\000;" ^ marker)
  with
  | Ok meta -> meta.Attachment_store.id
  | Error error -> fail (Attachment_store.put_error_to_string error)
;;

let comment_id (comment : Board.comment) = Board.Comment_id.to_string comment.id

let create_sub_board ~slug ~name =
  match
    Board_dispatch.create_sub_board
      ~reader:operator
      ~slug
      ~name
      ~description:("About " ^ name)
      ~owner:"owner-secret-name"
      ()
  with
  | Ok board -> board
  | Error error -> fail (Board.show_board_error error)
;;

(* Requests and answers. *)

let get target = Httpun.Request.create `GET target
let status_of ((status, _) : Server_shared_board_http.response) = Httpun.Status.to_code status

let json_of (answer : Server_shared_board_http.response) =
  check int "status" 200 (status_of answer);
  snd answer
;;

let member = Yojson.Safe.Util.member
let to_list = Yojson.Safe.Util.to_list
let to_string = Yojson.Safe.Util.to_string
let to_int = Yojson.Safe.Util.to_int
let keys json = List.sort String.compare (Yojson.Safe.Util.keys json)
let list_of name json = to_list (member name json)

let posts_answer ?(query = "") config =
  Server_shared_board_http.posts
    config
    ~base_path:(Env_config_core.base_path ())
    (get ("/api/v1/shared/board/posts" ^ query))
;;

let post_answer ?(query = "") config ~post_id =
  Server_shared_board_http.post
    config
    ~base_path:(Env_config_core.base_path ())
    (get ("/api/v1/shared/board/posts/" ^ post_id ^ query))
    ~post_id
;;

let listed_ids json = List.sort String.compare (List.map (fun post -> to_string (member "id" post)) (list_of "posts" json))

let contains haystack needle =
  let needle_length = String.length needle
  and haystack_length = String.length haystack in
  let rec from index =
    index + needle_length <= haystack_length
    && (String.equal (String.sub haystack index needle_length) needle
        || from (index + 1))
  in
  needle_length = 0 || from 0
;;

let sorted names = List.sort String.compare names

(* The columns of RFC 3.3, one list for each kind of record. *)
let post_columns =
  sorted
    [ "id"
    ; "title"
    ; "body"
    ; "author"
    ; "hearth"
    ; "post_kind"
    ; "is_signal"
    ; "created_at"
    ; "updated_at"
    ; "votes_up"
    ; "votes_down"
    ; "comment_count"
    ; "pinned"
    ; "closed"
    ; "reactions"
    ; "attachment_ids"
    ; "attachments"
    ]
;;

let comment_columns =
  sorted
    [ "id"
    ; "post_id"
    ; "parent_id"
    ; "author"
    ; "body"
    ; "created_at"
    ; "votes_up"
    ; "votes_down"
    ; "attachment_ids"
    ; "attachments"
    ]
;;

let attachment_columns =
  sorted [ "id"; "url"; "mime_type"; "kind"; "bytes"; "width"; "height"; "filename" ]
;;

let sub_board_columns = sorted [ "id"; "slug"; "name"; "description"; "post_count" ]

(* ---- what is chosen ---- *)

let test_selection_follows_the_hearth_and_never_picks_direct () =
  let fixture = make_fixture () in
  check
    (list string)
    "the posts of the chosen hearth, Direct left out"
    (sorted_ids [ fixture.public_open; fixture.unlisted_open; fixture.internal_open ])
    (sorted_ids (List.filter (Shared_post.selected chosen) (every_post fixture)));
  check bool "a Direct post in a chosen hearth" false
    (Shared_post.selected chosen fixture.direct_open);
  check bool "a post with no hearth" false
    (Shared_post.selected chosen fixture.public_no_hearth);
  check bool "nothing is chosen until a list names it" false
    (List.exists (Shared_post.selected Share_config.empty) (every_post fixture))
;;

let test_a_hearth_is_chosen_without_regard_to_case_or_blanks () =
  let fixture = make_fixture () in
  let spelled = config_of "[share]\nboard_hearths = [\"  OPEN \"]\n" in
  check bool "a post in open" true (Shared_post.selected spelled fixture.public_open);
  check bool "a post in closed" false (Shared_post.selected spelled fixture.public_closed)
;;

let test_nothing_is_shown_until_a_hearth_is_chosen () =
  let fixture = make_fixture () in
  let nothing = Share_config.empty in
  check int "no post is listed" 0 (List.length (list_of "posts" (json_of (posts_answer nothing))));
  check int "no hearth is listed" 0
    (List.length (list_of "hearths" (json_of (Server_shared_board_http.hearths nothing))));
  check int "no sub-board is listed" 0
    (List.length (list_of "sub_boards" (json_of (Server_shared_board_http.sub_boards nothing))));
  check int "a post answers 404" 404
    (status_of (post_answer nothing ~post_id:(id_of fixture.public_open)))
;;

(* ---- lists ---- *)

let test_the_list_holds_the_chosen_posts_only () =
  let fixture = make_fixture () in
  let json = json_of (posts_answer chosen) in
  check
    (list string)
    "listed posts"
    (sorted_ids [ fixture.public_open; fixture.unlisted_open; fixture.internal_open ])
    (listed_ids json);
  check int "count" 3 (to_int (member "count" json));
  check bool "no more pages" false
    (Yojson.Safe.Util.to_bool (member "has_more" json))
;;

let test_the_list_pages_and_narrows () =
  let (_ : fixture) = make_fixture () in
  let first = json_of (posts_answer ~query:"?limit=2" chosen) in
  check int "first page" 2 (to_int (member "count" first));
  check bool "a second page exists" true (Yojson.Safe.Util.to_bool (member "has_more" first));
  let second = json_of (posts_answer ~query:"?limit=2&offset=2" chosen) in
  check int "second page" 1 (to_int (member "count" second));
  check bool "the last page" false (Yojson.Safe.Util.to_bool (member "has_more" second));
  check int "a hearth that was not chosen" 0
    (to_int (member "count" (json_of (posts_answer ~query:"?hearth=closed" chosen))));
  check int "the chosen hearth, spelled with capitals" 3
    (to_int (member "count" (json_of (posts_answer ~query:"?hearth=OPEN" chosen))))
;;

(* The two exclusions of the Board routes of an installation, applied before
   the page is cut, so a page is full of the posts that stay. *)
let test_the_list_leaves_out_the_post_kinds_asked_for () =
  let fixture = make_fixture () in
  let of_kind post_kind title =
    create_post ~post_kind ~hearth:"open" ~visibility:Board.Public ~title "body"
  in
  let system_post = of_kind Board.System_post "Open system" in
  let automation_post = of_kind Board.Automation_post "Open automation" in
  let people = [ fixture.public_open; fixture.unlisted_open; fixture.internal_open ] in
  let listed query = listed_ids (json_of (posts_answer ~query chosen)) in
  List.iter
    (fun (query, expected) ->
       check (list string) ("kinds listed for " ^ query) (sorted_ids expected) (listed query))
    [ "?limit=10", system_post :: automation_post :: people
    ; "?exclude_system=true", automation_post :: people
    ; "?exclude_automation=true", system_post :: people
    ];
  let page =
    json_of
      (posts_answer ~query:"?exclude_system=true&exclude_automation=true&limit=3" chosen)
  in
  check int "a full page of the posts that stay" 3 (to_int (member "count" page));
  check bool "and no further page" false (Yojson.Safe.Util.to_bool (member "has_more" page))
;;

let test_signal_filter_runs_before_shared_pagination () =
  let create ?meta_json ~hearth title =
    create_post
      ?meta_json
      ~hearth
      ~visibility:Board.Public
      ~title
      "body"
  in
  let signal = create ~hearth:"open" "Old shared signal" in
  let noise =
    create ~meta_json:(`Assoc [ "kind", `String "verification" ]) ~hearth:"open"
      "Routine report"
  in
  let newer_noise = create ~hearth:"open" "Verify: routine check" in
  ignore (create ~hearth:"closed" "Unshared signal");
  ignore (create ~hearth:"closed" "Verify: unshared noise");
  ignore
    (create_post ~post_kind:Board.System_post ~hearth:"open" ~visibility:Board.Public
       ~title:"Shared system report" "body");
  let query params = json_of (posts_answer ~query:params chosen) in
  let unfiltered = query "?sort_by=recent&limit=2&exclude_system=true" in
  check (list string) "unfiltered first page has no signal"
    (sorted_ids [ noise; newer_noise ]) (listed_ids unfiltered);
  check (list bool) "unfiltered rows carry the Board classification" [ false; false ]
    (List.map
       (fun post -> Yojson.Safe.Util.to_bool (member "is_signal" post))
       (list_of "posts" unfiltered));
  let filtered = query "?sort_by=recent&limit=1&signal_only=true&exclude_system=true" in
  check (list string) "older signal is on the first filtered page"
    [ id_of signal ] (listed_ids filtered);
  check bool "the signal bit comes from the origin" true
    (Yojson.Safe.Util.to_bool (member "is_signal" (List.hd (list_of "posts" filtered))));
  check int "only shared system and noise rows are counted" 3
    (to_int (member "filtered_out_count" filtered));
  check bool "noise cannot create a second page" false
    (Yojson.Safe.Util.to_bool (member "has_more" filtered));
  let next = query "?sort_by=recent&limit=1&offset=1&signal_only=true" in
  check (list string) "offset advances over signals" [] (listed_ids next)
;;

(* A page far past the chosen posts is empty and says so. A cut offset would
   answer an earlier page again, and a reader that follows [has_more] would not
   reach the end. *)
let test_a_large_offset_is_not_cut () =
  let (_ : fixture) = make_fixture () in
  let page query = json_of (posts_answer ~query chosen) in
  let has_more json = Yojson.Safe.Util.to_bool (member "has_more" json) in
  let beyond = page "?limit=50&offset=5050" in
  check int "the offset asked for" 5050 (to_int (member "offset" beyond));
  check int "no posts there" 0 (to_int (member "count" beyond));
  check bool "no further page" false (has_more beyond);
  let largest = page (Printf.sprintf "?offset=%d" max_int) in
  check int "the largest offset" max_int (to_int (member "offset" largest));
  check bool "no further page past the largest offset" false (has_more largest)
;;

(* The fixture's posts that were not chosen are its newest ones. A read that
   counted them against the page would stop before the first chosen post, and
   one that stopped at the page edge would miss the post [has_more] asks
   about. *)
let test_posts_that_were_not_chosen_do_not_use_up_the_page () =
  let fixture = make_fixture () in
  let page query = json_of (posts_answer ~query:("?sort_by=recent&" ^ query) chosen) in
  let has_more json = Yojson.Safe.Util.to_bool (member "has_more" json) in
  let first = page "limit=1" in
  check (list string) "the newest chosen post" [ id_of fixture.internal_open ] (listed_ids first);
  check bool "more chosen posts follow" true (has_more first);
  let last = page "limit=1&offset=2" in
  check (list string) "the oldest chosen post" [ id_of fixture.public_open ] (listed_ids last);
  check bool "and none after it" false (has_more last);
  check bool "a page that ends on the last chosen post" false (has_more (page "limit=3"));
  check bool "a page one short of it" true (has_more (page "limit=2"))
;;

(* Choosing inside the Board gives the list that cutting the whole list would
   give, in every order the Board has. *)
let test_choosing_in_the_board_equals_cutting_its_whole_list () =
  let (_ : fixture) = make_fixture () in
  let reader = Masc_board_handlers.Board_access.Anonymous in
  let choose = Shared_post.selected chosen in
  List.iter
    (fun (name, sort_by) ->
       let whole =
         Board_dispatch.list_posts ~reader ~sort_by ~limit:max_int ()
         |> List.filter choose
         |> List.map id_of
       in
       check bool (name ^ ": the fixture has chosen posts to cut") true (whole <> []);
       List.iter
         (fun limit ->
            check
              (list string)
              (Printf.sprintf "%s, limit %d" name limit)
              (List.filteri (fun index _ -> index < limit) whole)
              (List.map id_of (Board_dispatch.list_posts ~reader ~choose ~sort_by ~limit ())))
         [ 1; 2; 3; 10 ])
    [ "hot", Board_dispatch.Hot
    ; "recent", Board_dispatch.Recent
    ; "updated", Board_dispatch.Updated
    ; "trending", Board_dispatch.Trending
    ; "discussed", Board_dispatch.Discussed
    ]
;;

let test_a_search_reaches_chosen_posts_only () =
  let fixture = make_fixture () in
  check
    (list string)
    "the word is in a chosen and in an unchosen post"
    [ id_of fixture.public_open ]
    (listed_ids (json_of (posts_answer ~query:"?q=needle" chosen)))
;;

(* ---- one post ---- *)

let test_a_post_carries_only_the_listed_columns () =
  let fixture = make_fixture () in
  let post_id = id_of fixture.internal_open in
  (match
     Board_dispatch.toggle_reaction
       ~reader:operator
       ~target_type:Board.Reaction_post
       ~target_id:post_id
       ~user_id:"reactor-secret-name"
       ~emoji:"👍"
   with
   | Ok _ -> ()
   | Error error -> fail (Board.show_board_error error));
  (match
     Board_dispatch.set_closed
       ~post_id
       ~closed_by:"closer-name"
       ~successor:(Board.Successor (id_of fixture.public_open))
       ~summary:"CLOSE-SUMMARY-MARKER"
       ()
   with
   | Ok () -> ()
   | Error error -> fail (Board.show_board_error error));
  let json = json_of (post_answer chosen ~post_id) in
  let post = member "post" json in
  check (list string) "the columns of a post" post_columns (keys post);
  check (list string) "the columns of a close" [ "closed_at"; "closed_by" ]
    (keys (member "closed" post));
  check string "who closed it" "closer-name" (to_string (member "closed_by" (member "closed" post)));
  check
    (list (pair string int))
    "an emoji and its count"
    [ "👍", 1 ]
    (List.map
       (fun reaction -> to_string (member "emoji" reaction), to_int (member "count" reaction))
       (list_of "reactions" post));
  check (list string) "the columns of a reaction" [ "count"; "emoji" ]
    (keys (List.hd (list_of "reactions" post)));
  let text = Yojson.Safe.to_string json in
  List.iter
    (fun marker -> check bool (marker ^ " is not in the answer") false (contains text marker))
    [ "META-MARKER"; "CLOSE-SUMMARY-MARKER"; "reactor-secret-name"; id_of fixture.public_open ]
;;

let test_a_post_that_is_not_chosen_is_not_found () =
  let fixture = make_fixture () in
  List.iter
    (fun (label, post) ->
       check int label 404 (status_of (post_answer chosen ~post_id:(id_of post))))
    [ "another hearth", fixture.public_closed
    ; "a Direct post in a chosen hearth", fixture.direct_open
    ; "a post with no hearth", fixture.public_no_hearth
    ];
  check int "an id that is not an id" 404 (status_of (post_answer chosen ~post_id:"..%2Fescape"));
  check int "an id nobody wrote" 404 (status_of (post_answer chosen ~post_id:"p-nobody"))
;;

(* A row that does not decode leaves the comments source incomplete once it is
   read again; the rows that did decode stay in memory. *)
let break_comments_source () =
  let store = Board.global () in
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_creat; Open_binary ]
    0o600
    (Board.comments_path store)
    (fun channel -> Out_channel.output_string channel "{not json\n");
  check
    bool
    "the comments source is refused"
    true
    (Result.is_error (Masc_board_handlers.Board_votes_json.load_persisted_comments store))
;;

(* The post and its comments come from one observation, and an observation
   whose comments did not load whole is still the post and the rows that
   loaded. A post the caller does not choose is not found, whether or not its
   comments source loaded whole. That the observation asks [visible] before it
   collects the comments, and takes the post and the comments under one pair of
   locks, is the order of [Board.observe_post_and_comments]. The answers here
   are the same in any other order, so this test does not fix that order. *)
let test_a_thread_is_observed_in_one_read () =
  let fixture = make_fixture () in
  let reader = Masc_board_handlers.Board_access.Anonymous in
  let post_id = id_of fixture.public_open in
  let first = add_comment ~post_id ~author:"bob" "first comment" in
  let observe ?(choose = fun (_ : Board.post) -> true) id =
    Board_dispatch.observe_post_and_comments ~reader ~choose ~post_id:id
  in
  (match observe post_id with
   | Error error -> fail (Board.show_board_read_error error)
   | Ok (post, observation) ->
     check string "the post" post_id (id_of post);
     check
       (list string)
       "its comments"
       [ comment_id first ]
       (List.map comment_id observation.Board.comments);
     check
       bool
       "the comments source is whole"
       true
       (observation.Board.completeness = Board.Source_complete));
  List.iter
    (fun (label, id) ->
       match observe id with
       | Error (Board.Read_post_not_found _) -> ()
       | Error error -> failf "%s: another error: %s" label (Board.show_board_read_error error)
       | Ok _ -> failf "%s: an anonymous reader was given the post" label)
    [ "a Direct post", id_of fixture.direct_open; "an id nobody wrote", "p-nobody" ];
  let refuse_all (_ : Board.post) = false in
  let not_chosen what =
    match observe ~choose:refuse_all post_id with
    | Error (Board.Read_post_not_found _) -> ()
    | Error error -> failf "%s: another error: %s" what (Board.show_board_read_error error)
    | Ok _ -> failf "%s: a post the caller did not choose was given" what
  in
  not_chosen "a post the caller does not choose";
  break_comments_source ();
  not_chosen "a post the caller does not choose, its comments source not whole";
  match observe post_id with
  | Error error -> fail (Board.show_board_read_error error)
  | Ok (_, observation) ->
    check
      bool
      "the observation says the comments did not load whole"
      true
      (match observation.Board.completeness with
       | Board.Source_incomplete _ -> true
       | Board.Source_complete -> false);
    check
      (list string)
      "and keeps the rows that loaded"
      [ comment_id first ]
      (List.map comment_id observation.Board.comments)
;;

(* Whether the comments of a post read whole must not change what the status says
   about the post: only a chosen post answers 503 for them. *)
let test_a_posts_status_does_not_depend_on_its_comments_source () =
  let fixture = make_fixture () in
  let post_id = id_of fixture.public_open in
  let (_ : Board.comment) = add_comment ~post_id ~author:"bob" "a comment" in
  break_comments_source ();
  List.iter
    (fun (label, id) -> check int label 404 (status_of (post_answer chosen ~post_id:id)))
    [ "another hearth", id_of fixture.public_closed
    ; "a Direct post in a chosen hearth", id_of fixture.direct_open
    ; "a post with no hearth", id_of fixture.public_no_hearth
    ; "an id nobody wrote", "p-nobody"
    ];
  check int "a chosen post cannot say whether its comments are whole" 503
    (status_of (post_answer chosen ~post_id))
;;

(* A row of the posts file that does not decode leaves the posts source
   incomplete once it is read again; the posts that did decode stay in memory. *)
let break_posts_source () =
  let store = Board.global () in
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_creat; Open_binary ]
    0o600
    (Board.persist_path store)
    (fun channel -> Out_channel.output_string channel "{not json\n");
  check
    bool
    "the posts source is refused"
    true
    (Result.is_error (Masc_board_handlers.Board_votes_json.load_persisted_posts store))
;;

(* With a posts source that did not load whole the Board cannot say that a post
   is absent, and the route does not serve a post that was loaded before the
   file broke (a partial load adds the rows that decoded and removes nothing):
   every well-formed id answers 503, the same for a chosen post, a post that was
   not chosen and an id nobody wrote. A malformed id is refused before the
   source is asked. The test does not check that the post stayed in memory. *)
let test_a_posts_source_that_did_not_read_whole_answers_503_for_every_id () =
  let fixture = make_fixture () in
  let post_id = id_of fixture.public_open in
  break_posts_source ();
  List.iter
    (fun (label, id) -> check int label 503 (status_of (post_answer chosen ~post_id:id)))
    [ "a chosen post", post_id
    ; "a post that was not chosen", id_of fixture.public_closed
    ; "a Direct post in a chosen hearth", id_of fixture.direct_open
    ; "an id nobody wrote", "p-nobody"
    ];
  check int "an id that is not an id" 404 (status_of (post_answer chosen ~post_id:"..%2Fescape"))
;;

let test_comments_carry_only_the_listed_columns_and_page () =
  let fixture = make_fixture () in
  let post_id = id_of fixture.public_open in
  let first = add_comment ~post_id ~author:"bob" "first comment" in
  let second = add_comment ~parent_id:(comment_id first) ~post_id ~author:"carol" "reply" in
  let third = add_comment ~post_id ~author:"bob" "third comment" in
  let json = json_of (post_answer chosen ~post_id) in
  let comments = list_of "comments" json in
  check
    (list string)
    "comments, oldest first"
    [ comment_id first; comment_id second; comment_id third ]
    (List.map (fun comment -> to_string (member "id" comment)) comments);
  List.iter
    (fun comment ->
       check (list string) "the columns of a comment" comment_columns (keys comment))
    comments;
  check string "a reply names its parent" (comment_id first)
    (to_string (member "parent_id" (List.nth comments 1)));
  check int "the thread's size" 3 (to_int (member "total" (member "comment_page" json)));
  let page =
    member "comment_page" (json_of (post_answer ~query:"?comment_limit=2" chosen ~post_id))
  in
  check int "a page of two" 2 (to_int (member "returned" page));
  check int "the next page starts at two" 2 (to_int (member "next_offset" page));
  check int "an offset past the end" 400
    (status_of (post_answer ~query:"?comment_offset=9" chosen ~post_id));
  check int "an offset that is not a number" 400
    (status_of (post_answer ~query:"?comment_offset=x" chosen ~post_id))
;;

let entry_ids record =
  List.map (fun entry -> to_string (member "id" entry)) (list_of "attachments" record)
;;

let test_a_record_lists_only_the_attachments_the_bytes_route_serves () =
  let on_post =
    put_attachment ~filename:"diagram.gif" ~retention:Attachment_store.Durable "post"
  in
  let on_comment = put_attachment ~retention:Attachment_store.Durable "comment" in
  let frame =
    put_attachment
      ~retention:(Attachment_store.Ephemeral { keeper = "kp-someone" })
      "frame"
  in
  let missing = "att_" ^ String.make 64 'a' in
  let post_id =
    id_of
      (create_post
         ~hearth:"open"
         ~attachment_ids:[ frame; on_post; missing ]
         ~visibility:Board.Public
         ~title:"With files"
         "files")
  in
  let (_ : Board.comment) =
    add_comment ~attachment_ids:[ on_comment ] ~post_id ~author:"bob" "a file"
  in
  let json = json_of (post_answer chosen ~post_id) in
  let post = member "post" json in
  check
    (list string)
    "every id stays"
    [ frame; on_post; missing ]
    (List.map to_string (list_of "attachment_ids" post));
  check (list string) "only the durable one in the store is listed" [ on_post ]
    (entry_ids post);
  let entry = List.hd (list_of "attachments" post) in
  check (list string) "the columns of an attachment" attachment_columns (keys entry);
  check string "its url on the reader's dashboard" ("/api/v1/attachments/" ^ on_post)
    (to_string (member "url" entry));
  check string "its type" "image/gif" (to_string (member "mime_type" entry));
  check string "its kind" "image" (to_string (member "kind" entry));
  check string "its name" "diagram.gif" (to_string (member "filename" entry));
  check (list string) "a comment lists its own" [ on_comment ]
    (entry_ids (List.hd (list_of "comments" json)));
  let listed = List.hd (list_of "posts" (json_of (posts_answer chosen))) in
  check (list string) "the list lists the same" [ on_post ] (entry_ids listed);
  check bool "who stored them is in no answer" false
    (contains (Yojson.Safe.to_string json) "UPLOADER-MARKER")
;;

(* ---- hearths and sub-boards ---- *)

let test_hearths_count_chosen_posts_only () =
  let (_ : fixture) = make_fixture () in
  let hearths = list_of "hearths" (json_of (Server_shared_board_http.hearths chosen)) in
  check
    (list (pair string int))
    "the chosen hearth and its chosen posts"
    [ "open", 3 ]
    (List.map (fun hearth -> to_string (member "name" hearth), to_int (member "count" hearth)) hearths)
;;

let test_a_sub_board_is_shown_when_its_slug_is_chosen () =
  let (_ : fixture) = make_fixture () in
  let open_board = create_sub_board ~slug:"open" ~name:"Open board" in
  let closed_board = create_sub_board ~slug:"closed" ~name:"CLOSED-BOARD-MARKER" in
  let listed = list_of "sub_boards" (json_of (Server_shared_board_http.sub_boards chosen)) in
  check int "one sub-board is shown" 1 (List.length listed);
  let shown = List.hd listed in
  check (list string) "the columns of a sub-board" sub_board_columns (keys shown);
  check string "its slug" "open" (to_string (member "slug" shown));
  check int "the Direct post is not counted" 3 (to_int (member "post_count" shown));
  let id (board : Board.sub_board) = Board.Sub_board_id.to_string board.id in
  check int "the chosen sub-board by id" 200
    (status_of (Server_shared_board_http.sub_board chosen ~sub_board_id:(id open_board)));
  check int "the other sub-board by id" 404
    (status_of (Server_shared_board_http.sub_board chosen ~sub_board_id:(id closed_board)));
  check int "an id nobody made" 404
    (status_of (Server_shared_board_http.sub_board chosen ~sub_board_id:"sb-nobody"));
  check int "the chosen sub-board by slug" 200
    (status_of (Server_shared_board_http.sub_board chosen ~sub_board_id:"open"));
  check int "the other sub-board by slug" 404
    (status_of (Server_shared_board_http.sub_board chosen ~sub_board_id:"closed"))
;;

let test_no_sub_board_is_shown_when_none_has_a_chosen_slug () =
  let (_ : fixture) = make_fixture () in
  let open_board = create_sub_board ~slug:"open" ~name:"Open board" in
  let elsewhere = config_of "[share]\nboard_hearths = [\"elsewhere\"]\n" in
  check int "the list is empty" 0
    (List.length (list_of "sub_boards" (json_of (Server_shared_board_http.sub_boards elsewhere))));
  check int "a sub-board that was not chosen is not found" 404
    (status_of
       (Server_shared_board_http.sub_board
          elsewhere
          ~sub_board_id:(Board.Sub_board_id.to_string open_board.id)))
;;

(* ---- the whole answer ---- *)

let test_no_answer_names_what_was_not_chosen () =
  let fixture = make_fixture () in
  let (_ : Board.sub_board) = create_sub_board ~slug:"open" ~name:"Open board" in
  let (_ : Board.sub_board) = create_sub_board ~slug:"closed" ~name:"CLOSED-BOARD-MARKER" in
  let chosen_ids = [ fixture.public_open; fixture.unlisted_open; fixture.internal_open ] in
  let answers =
    [ posts_answer chosen
    ; posts_answer ~query:"?q=needle" chosen
    ; Server_shared_board_http.hearths chosen
    ; Server_shared_board_http.sub_boards chosen
    ]
    @ List.map (fun post -> post_answer chosen ~post_id:(id_of post)) chosen_ids
  in
  let text = String.concat "\n" (List.map (fun (_, json) -> Yojson.Safe.to_string json) answers) in
  List.iter
    (fun marker -> check bool (marker ^ " is not in any answer") false (contains text marker))
    [ "DIRECT-MARKER"
    ; "CLOSED-HEARTH-MARKER"
    ; "CLOSED-TITLE-MARKER"
    ; "NO-HEARTH-MARKER"
    ; "CLOSED-BOARD-MARKER"
    ; "META-MARKER"
    ; "owner-secret-name"
    ; id_of fixture.direct_open
    ; id_of fixture.public_closed
    ; id_of fixture.public_no_hearth
    ]
;;

let () =
  run
    "shared-board"
    [ ( "chosen"
      , [ test_case "the hearth decides and Direct is never picked" `Quick
            (with_board test_selection_follows_the_hearth_and_never_picks_direct)
        ; test_case "a hearth ignores case and blanks" `Quick
            (with_board test_a_hearth_is_chosen_without_regard_to_case_or_blanks)
        ; test_case "nothing is shown until a hearth is chosen" `Quick
            (with_board test_nothing_is_shown_until_a_hearth_is_chosen)
        ] )
    ; ( "lists"
      , [ test_case "the list holds the chosen posts only" `Quick
            (with_board test_the_list_holds_the_chosen_posts_only)
        ; test_case "the list pages and narrows" `Quick
            (with_board test_the_list_pages_and_narrows)
        ; test_case "the list leaves out the post kinds asked for" `Quick
            (with_board test_the_list_leaves_out_the_post_kinds_asked_for)
        ; test_case "signal filtering precedes paging" `Quick
            (with_board test_signal_filter_runs_before_shared_pagination)
        ; test_case "a large offset is not cut" `Quick
            (with_board test_a_large_offset_is_not_cut)
        ; test_case "posts that were not chosen do not use up the page" `Quick
            (with_board test_posts_that_were_not_chosen_do_not_use_up_the_page)
        ; test_case "choosing in the Board equals cutting its whole list" `Quick
            (with_board test_choosing_in_the_board_equals_cutting_its_whole_list)
        ; test_case "a search reaches the chosen posts only" `Quick
            (with_board test_a_search_reaches_chosen_posts_only)
        ] )
    ; ( "post"
      , [ test_case "a post carries only the listed columns" `Quick
            (with_board test_a_post_carries_only_the_listed_columns)
        ; test_case "a post that is not chosen is not found" `Quick
            (with_board test_a_post_that_is_not_chosen_is_not_found)
        ; test_case "a thread is observed in one read" `Quick
            (with_board test_a_thread_is_observed_in_one_read)
        ; test_case "a post's status does not depend on its comments source" `Quick
            (with_board test_a_posts_status_does_not_depend_on_its_comments_source)
        ; test_case "a posts source that did not read whole answers 503 for every id" `Quick
            (with_board test_a_posts_source_that_did_not_read_whole_answers_503_for_every_id)
        ; test_case "comments carry only the listed columns and page" `Quick
            (with_board test_comments_carry_only_the_listed_columns_and_page)
        ; test_case "a record lists the attachments the bytes route serves" `Quick
            (with_board test_a_record_lists_only_the_attachments_the_bytes_route_serves)
        ] )
    ; ( "aggregates"
      , [ test_case "hearths count the chosen posts only" `Quick
            (with_board test_hearths_count_chosen_posts_only)
        ; test_case "a sub-board is shown when its slug is chosen" `Quick
            (with_board test_a_sub_board_is_shown_when_its_slug_is_chosen)
        ; test_case "no sub-board is shown when none has a chosen slug" `Quick
            (with_board test_no_sub_board_is_shown_when_none_has_a_chosen_slug)
        ] )
    ; ( "whole answers"
      , [ test_case "no answer names what was not chosen" `Quick
            (with_board test_no_answer_names_what_was_not_chosen)
        ] )
    ]
;;
