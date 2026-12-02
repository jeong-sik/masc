(* Which attachments the shared route serves (RFC
   accounts-read-a-running-installation 3.2 and 3.3): a Durable attachment that
   a chosen post, a comment on a chosen post or a chosen wiki page points at,
   and nothing else. The fixture gives each kind of record its own attachment,
   so every answer names exactly one reason. The bytes and headers of the
   answer are in test_shared_board_routes. *)

open Alcotest
open Masc

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

let fresh_base_path () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc-test-shared-attachments-%d-%06x"
         (Unix.getpid ())
         (Random.bits ()))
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

(* A GIF whose bytes, and so its digest, differ by [marker]. *)
let gif marker = "GIF89a\001\000\001\000\000\000\000;" ^ marker

let put_bytes ~base_path ~retention bytes =
  let store = Attachment_store.create ~base_path in
  match
    Attachment_store.put
      ~origin:Attachment_store.User_upload
      ~created_by:"alice"
      ~retention
      store
      ~bytes
  with
  | Ok meta -> meta
  | Error error -> fail (Attachment_store.put_error_to_string error)
;;

let put ~base_path ~retention marker = put_bytes ~base_path ~retention (gif marker)

let post ?hearth ~visibility ~attachment_ids title =
  match
    Board_dispatch.create_post
      ~author:"alice"
      ~content:(title ^ " @bob")
      ~title
      ~post_kind:Board.Human_post
      ~visibility
      ?hearth
      ~attachment_ids
      ()
  with
  | Ok post -> post
  | Error error -> fail (Board.Post_publication_failure.to_string error)
;;

let comment ~(on : Board.post) ~attachment_ids text =
  match
    Board_dispatch.add_comment
      ~reader:Masc_board_handlers.Board_access.Operator
      ~post_id:(Board.Post_id.to_string on.id)
      ~author:"bob"
      ~content:text
      ~attachment_ids
      ()
  with
  | Ok (_ : Board.comment) -> ()
  | Error error -> fail (Board.show_board_error error)
;;

let write_wiki_page ?fragment ~base_path slug ~(media : Attachment_store.meta) =
  let line text = Result.get_ok (Wiki_page.Line.of_string text) in
  let path = Tool_wiki.page_path ~base_path slug in
  let body =
    match fragment with
    | None -> Printf.sprintf "The picture: ![[media:%s]]" media.sha256
    | Some fragment -> Printf.sprintf "[PDF](%s#%s)" (Attachment_store.url_of_id media.id) fragment
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel ->
    Out_channel.output_string
      channel
      (Wiki_page.render_page
         { Wiki_page.title = line slug
         ; summary = line "A page with one attachment"
         ; source = Wiki_page.Direct_experience
         ; author = line "alice"
         ; created = line "2026-12-01"
         ; revision = 1
         ; tags = []
         }
         ~updated:(line "2026-12-01")
         ~body))
;;

let config_of text =
  match Share_config.of_toml (Otoml.Parser.from_string text) with
  | Ok config -> config
  | Error message -> failf "bad fixture settings: %s" message
;;

(* The operator chose the hearth [open] and the page [chosen-page]. *)
let chosen =
  config_of "[share]\nboard_hearths = [\"open\"]\nwiki_pages = [\"chosen-page\"]\n"

type fixture =
  { base_path : string
  ; on_chosen_post : Attachment_store.meta
  ; on_chosen_comment : Attachment_store.meta
  ; on_chosen_page : Attachment_store.meta
  ; refused : (string * Attachment_store.meta) list
  }

let make_fixture base_path =
  let durable marker = put ~base_path ~retention:Attachment_store.Durable marker in
  let on_chosen_post = durable "chosen-post" in
  let on_chosen_comment = durable "chosen-comment" in
  let on_chosen_page =
    put_bytes ~base_path ~retention:Attachment_store.Durable
      "%PDF-1.7\n1 0 obj\n<<>>\nendobj\n%%EOF\n"
  in
  let on_unchosen_post = durable "unchosen-post" in
  let on_unchosen_comment = durable "unchosen-comment" in
  let on_direct_post = durable "direct-post" in
  let on_unchosen_page = durable "unchosen-page" in
  let unlisted = durable "unlisted-anywhere" in
  let frame =
    put
      ~base_path
      ~retention:(Attachment_store.Ephemeral { keeper = "kp-someone" })
      "keeper-frame"
  in
  let chosen_post =
    post
      ~hearth:"open"
      ~visibility:Board.Public
      ~attachment_ids:[ on_chosen_post.id; frame.id ]
      "Open post"
  in
  comment ~on:chosen_post ~attachment_ids:[ on_chosen_comment.id ] "a reply";
  let unchosen_post =
    post
      ~hearth:"closed"
      ~visibility:Board.Public
      ~attachment_ids:[ on_unchosen_post.id ]
      "Closed post"
  in
  comment ~on:unchosen_post ~attachment_ids:[ on_unchosen_comment.id ] "a reply";
  ignore
    (post
       ~hearth:"open"
       ~visibility:Board.Direct
       ~attachment_ids:[ on_direct_post.id ]
       "Direct post"
     : Board.post);
  write_wiki_page ~fragment:"page=3" ~base_path "chosen-page" ~media:on_chosen_page;
  write_wiki_page ~base_path "secret-page" ~media:on_unchosen_page;
  { base_path
  ; on_chosen_post
  ; on_chosen_comment
  ; on_chosen_page
  ; refused =
      [ "a post of another hearth", on_unchosen_post
      ; "a comment on a post of another hearth", on_unchosen_comment
      ; "a Direct post in a chosen hearth", on_direct_post
      ; "a page that was not chosen", on_unchosen_page
      ; "nothing", unlisted
      ; "a Keeper's frame on a chosen post", frame
      ]
  }
;;

let with_base f () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = fresh_base_path () in
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok
    (Board_dispatch.init_jsonl
       ~base_path:(Env_config_core.base_path ())
       ~recipient_lookup:every_name_declared
       ());
  f base_path
;;

let with_fixture f = with_base (fun base_path -> f (make_fixture base_path))

let status config ~base_path id =
  match Server_shared_attachment_http.find config ~base_path ~id with
  | Ok shared -> 200, Some (Shared_attachment.meta shared).Attachment_store.id
  | Error (status, _) -> Httpun.Status.to_code status, None
;;

let found what config ~base_path (meta : Attachment_store.meta) =
  check (pair int (option string)) what (200, Some meta.id) (status config ~base_path meta.id)
;;

let served what config fixture meta =
  found what config ~base_path:fixture.base_path meta
;;

let refused what config ~base_path id =
  check (pair int (option string)) what (404, None) (status config ~base_path id)
;;

let unreadable what config ~base_path id =
  check (pair int (option string)) what (503, None) (status config ~base_path id)
;;

(* A row that does not decode leaves the comments source incomplete once it is
   read again; the rows that did decode stay in memory. *)
let break_comments_source () =
  let store = Board.global () in
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_binary ]
    0o600
    (Board.comments_path store)
    (fun channel -> Out_channel.output_string channel "{not json\n");
  check
    bool
    "the comments source is refused"
    true
    (Result.is_error (Masc_board_handlers.Board_votes_json.load_persisted_comments store))
;;

let corrupt_metadata ~base_path (meta : Attachment_store.meta) =
  let path =
    Filename.concat
      (Attachment_store.root_dir (Attachment_store.create ~base_path))
      (Printf.sprintf "meta/%s/%s.json" (String.sub meta.sha256 0 2) meta.sha256)
  in
  check bool "the metadata file is there" true (Sys.file_exists path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel "{")
;;

let test_what_a_chosen_record_points_at_is_served fixture =
  served "a chosen post" chosen fixture fixture.on_chosen_post;
  served "a comment on a chosen post" chosen fixture fixture.on_chosen_comment;
  served "a chosen page" chosen fixture fixture.on_chosen_page
;;

let test_everything_else_is_not_found fixture =
  List.iter
    (fun (what, (meta : Attachment_store.meta)) ->
       refused what chosen ~base_path:fixture.base_path meta.id)
    fixture.refused;
  let sha = fixture.on_chosen_post.sha256 in
  List.iter
    (fun id -> refused (Printf.sprintf "%S" id) chosen ~base_path:fixture.base_path id)
    [ "att_" ^ String.make 64 'a' (* no such attachment *)
    ; sha (* a digest without the prefix *)
    ; fixture.on_chosen_post.id ^ "/meta"
    ; "att_" ^ String.uppercase_ascii sha
    ; "../" ^ fixture.on_chosen_post.id
    ]
;;

let test_nothing_is_served_without_a_share_table fixture =
  List.iter
    (fun (meta : Attachment_store.meta) ->
       refused meta.id Share_config.empty ~base_path:fixture.base_path meta.id)
    [ fixture.on_chosen_post; fixture.on_chosen_comment; fixture.on_chosen_page ]
;;

let test_a_wiki_that_cannot_be_listed_matters_only_without_a_board_reference base_path =
  let root = Tool_wiki.wiki_root ~base_path in
  let on_post = put ~base_path ~retention:Attachment_store.Durable "post" in
  let unlisted = put ~base_path ~retention:Attachment_store.Durable "unlisted" in
  ignore
    (post ~hearth:"open" ~visibility:Board.Public ~attachment_ids:[ on_post.id ] "Open post"
     : Board.post);
  Fs_compat.mkdir_p (Filename.dirname root);
  Out_channel.with_open_bin root (fun channel ->
    Out_channel.output_string channel "a file where the directory belongs");
  check
    (pair int (option string))
    "the Board points at it"
    (200, Some on_post.id)
    (status chosen ~base_path on_post.id);
  check
    (pair int (option string))
    "only the wiki could point at it"
    (503, None)
    (status chosen ~base_path unlisted.id);
  unreadable
    "an id the store never held answers the same as one it holds"
    chosen
    ~base_path
    ("att_" ^ String.make 64 'b')
;;

let test_a_board_that_does_not_read_whole base_path =
  let durable marker = put ~base_path ~retention:Attachment_store.Durable marker in
  let on_post = durable "post" in
  let on_comment = durable "comment" in
  let unlisted = durable "unlisted" in
  let chosen_post =
    post ~hearth:"open" ~visibility:Board.Public ~attachment_ids:[ on_post.id ] "Open post"
  in
  comment ~on:chosen_post ~attachment_ids:[ on_comment.id ] "a reply";
  refused "while the Board reads whole" chosen ~base_path unlisted.id;
  break_comments_source ();
  found "a post that lists it" chosen ~base_path on_post;
  found "a comment row that did load" chosen ~base_path on_comment;
  unreadable "nothing that loaded lists it" chosen ~base_path unlisted.id;
  unreadable
    "an id the store never held answers the same, so the status does not tell which files exist"
    chosen
    ~base_path
    ("att_" ^ String.make 64 'a');
  refused
    "with no hearth chosen the Board is not searched"
    (config_of "[share]\nwiki_pages = [\"chosen-page\"]\n")
    ~base_path
    unlisted.id
;;

let test_a_chosen_page_that_does_not_read base_path =
  let durable marker = put ~base_path ~retention:Attachment_store.Durable marker in
  let on_page = durable "page" in
  let on_post = durable "post" in
  let unlisted = durable "unlisted" in
  ignore
    (post ~hearth:"open" ~visibility:Board.Public ~attachment_ids:[ on_post.id ] "Open post"
     : Board.post);
  write_wiki_page ~base_path "chosen-page" ~media:on_page;
  found "the page embeds it" chosen ~base_path on_page;
  refused "every chosen page reads" chosen ~base_path unlisted.id;
  let never_held = "att_" ^ String.make 64 'b' in
  refused "an id the store never held, every chosen page reading" chosen ~base_path never_held;
  Out_channel.with_open_bin (Tool_wiki.page_path ~base_path "chosen-page") (fun channel ->
    Out_channel.output_string channel "no header at all\n");
  unreadable "only the page that does not read embeds it" chosen ~base_path on_page.id;
  unreadable "that page could embed it" chosen ~base_path unlisted.id;
  unreadable "that page could embed an id the store never held" chosen ~base_path never_held;
  found "a post lists it" chosen ~base_path on_post
;;

let test_the_store_is_read_only_for_what_a_chosen_record_points_at base_path =
  let meta = put ~base_path ~retention:Attachment_store.Durable "broken-metadata" in
  corrupt_metadata ~base_path meta;
  refused "nothing is chosen" Share_config.empty ~base_path meta.id;
  refused "nothing chosen points at it, so its metadata is not read" chosen ~base_path meta.id;
  ignore
    (post ~hearth:"open" ~visibility:Board.Public ~attachment_ids:[ meta.id ] "Open post"
     : Board.post);
  unreadable "a chosen post points at it, so its metadata is read" chosen ~base_path meta.id
;;

(* The decision reads the record and the digest and nothing else. The digest of
   what the record lists is pointed at. Five values that are not that digest
   are not: another digest, an id in place of a digest, a digest one character
   short, the same digest in upper case, and an empty one. No record that lists
   a malformed id is built here, so what [points_at] does with such a record is
   not tested. *)
let test_a_digest_that_is_not_a_digest_is_pointed_at_by_nothing base_path =
  let on_post = put ~base_path ~retention:Attachment_store.Durable "post" in
  let open_post =
    post ~hearth:"open" ~visibility:Board.Public ~attachment_ids:[ on_post.id ] "Open post"
  in
  match Shared_post.of_post chosen ~reactions:[] open_post with
  | None -> fail "the post is in a chosen hearth"
  | Some shared ->
    let record = Shared_attachment.Post shared in
    check
      bool
      "the digest of what the post lists"
      true
      (Shared_attachment.points_at record ~sha256:on_post.sha256);
    List.iter
      (fun (label, sha256) ->
         check bool label false (Shared_attachment.points_at record ~sha256))
      [ "another digest", String.make 64 'c'
      ; "the id and not the digest", on_post.id
      ; "one character short", String.sub on_post.sha256 0 63
      ; "upper case", String.uppercase_ascii on_post.sha256
      ; "empty", ""
      ]
;;

(* One attachment is listed by records that were not chosen and by a comment on
   a chosen post. A record that was not chosen is skipped; it does not end the
   search and it does not answer. The Board is walked in the order of its
   table, so a dozen records of each kind put some of them ahead of the chosen
   comment in most walks, and the answer is the same in every order. *)
let test_a_record_that_was_not_chosen_does_not_hide_one_that_was base_path =
  let shared = put ~base_path ~retention:Attachment_store.Durable "listed everywhere" in
  for index = 1 to 12 do
    let closed =
      post
        ~hearth:"closed"
        ~visibility:Board.Public
        ~attachment_ids:[ shared.id ]
        (Printf.sprintf "Closed post %d" index)
    in
    comment ~on:closed ~attachment_ids:[ shared.id ] "a reply";
    ignore
      (post
         ~hearth:"open"
         ~visibility:Board.Direct
         ~attachment_ids:[ shared.id ]
         (Printf.sprintf "Direct post %d" index)
       : Board.post)
  done;
  refused "only records that were not chosen list it" chosen ~base_path shared.id;
  let open_post =
    post ~hearth:"open" ~visibility:Board.Public ~attachment_ids:[] "Open post"
  in
  comment ~on:open_post ~attachment_ids:[ shared.id ] "a reply";
  found "a comment on a chosen post lists it as well" chosen ~base_path shared
;;

let () =
  let case name f = test_case name `Quick (with_fixture f) in
  run
    "shared-attachments"
    [ ( "served"
      , [ case
            "what a chosen record points at is served"
            test_what_a_chosen_record_points_at_is_served
        ; test_case
            "a record that was not chosen does not hide one that was"
            `Quick
            (with_base test_a_record_that_was_not_chosen_does_not_hide_one_that_was)
        ] )
    ; ( "refused"
      , [ case "everything else is not found" test_everything_else_is_not_found
        ; case
            "nothing is served without a share table"
            test_nothing_is_served_without_a_share_table
        ] )
    ; ( "pointing"
      , [ test_case
            "a digest that is not a digest is pointed at by nothing"
            `Quick
            (with_base test_a_digest_that_is_not_a_digest_is_pointed_at_by_nothing)
        ] )
    ; ( "unreadable"
      , [ test_case
            "a wiki that cannot be listed matters only without a Board reference"
            `Quick
            (with_base
               test_a_wiki_that_cannot_be_listed_matters_only_without_a_board_reference)
        ; test_case
            "a Board that does not read whole answers 503 for what nothing lists"
            `Quick
            (with_base test_a_board_that_does_not_read_whole)
        ; test_case
            "a chosen page that does not read answers 503 for what nothing else points at"
            `Quick
            (with_base test_a_chosen_page_that_does_not_read)
        ; test_case
            "the store is read only for what a chosen record points at"
            `Quick
            (with_base test_the_store_is_read_only_for_what_a_chosen_record_points_at)
        ] )
    ]
;;
