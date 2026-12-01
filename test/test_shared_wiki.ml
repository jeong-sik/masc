(* What the shared wiki answers (RFC accounts-read-a-running-installation 3.2
   and 3.3): only the pages the operator chose, only the columns the RFC
   lists, and a list, tag counts and search ranking computed from the chosen
   pages alone. The fixture puts chosen pages beside a page it did not choose,
   a chosen page that does not read, a chosen one over the size limit, a chosen
   name that is a symbolic link to the page not chosen, and a chosen name with
   no page. Every answer is read as text for what must not be there. *)

open Alcotest
open Masc
module U = Yojson.Safe.Util

let () = Random.self_init ()

let hidden_marker = "hidden-marker-omega"
let broken_marker = "broken-marker-sigma"
let author_marker = "author-marker-zeta"
let created_marker = "2031-07-03"
let updated_marker = "2031-07-04"

let never_shown =
  [ hidden_marker; broken_marker; author_marker; created_marker; updated_marker ]
;;

let media_digest = String.make 64 'a'

let config_of text =
  match Share_config.of_toml (Otoml.Parser.from_string text) with
  | Ok config -> config
  | Error message -> failf "bad fixture settings: %s" message
;;

let chosen =
  config_of
    "[share]\n\
     wiki_pages = [\"deploy-runbook\", \"team-notes\", \"broken-page\",\n\
    \              \"large-page\", \"linked-page\", \"not-written\"]\n"
;;

let line text =
  match Wiki_page.Line.of_string text with
  | Ok line -> line
  | Error _ -> failf "not a header line: %S" text
;;

let tag text =
  match Wiki_page.Tag.of_string text with
  | Ok tag -> tag
  | Error _ -> failf "not a tag: %S" text
;;

let render ~title ~summary ~tags ~revision body =
  Wiki_page.render_page
    { Wiki_page.title = line title
    ; summary = line summary
    ; source = Wiki_page.Research
    ; author = line author_marker
    ; created = line created_marker
    ; revision
    ; tags = List.map tag tags
    }
    ~updated:(line updated_marker)
    ~body
;;

let write_file ~base_path slug raw =
  let path = Tool_wiki.page_path ~base_path slug in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel raw)
;;

let runbook_body =
  "Roll the release back with the previous build.\n\n![[media:" ^ media_digest ^ "]]\n"
;;

let runbook =
  render
    ~title:"Zebra deploy runbook"
    ~summary:"How a release goes out"
    ~tags:[ "ops"; "release" ]
    ~revision:3
    runbook_body
;;

let write_hidden_page ~base_path slug =
  write_file
    ~base_path
    slug
    (render
       ~title:("Release plan " ^ hidden_marker)
       ~summary:("A release nobody chose " ^ hidden_marker)
       ~tags:[ hidden_marker; "ops" ]
       ~revision:1
       ("release release release " ^ hidden_marker ^ "\n"))
;;

let write_fixture base_path =
  write_file ~base_path "deploy-runbook" runbook;
  write_file
    ~base_path
    "team-notes"
    (render
       ~title:"Apple team notes"
       ~summary:"What the team agreed"
       ~tags:[ "ops" ]
       ~revision:1
       "One release at a time.\n");
  write_hidden_page ~base_path "secret-plan";
  write_file ~base_path "broken-page" ("no header at all " ^ broken_marker ^ "\n");
  write_file ~base_path "large-page" (String.make (Tool_wiki.max_page_bytes + 1) 'x');
  Unix.symlink
    (Tool_wiki.page_path ~base_path "secret-plan")
    (Tool_wiki.page_path ~base_path "linked-page")
;;

let with_base f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-shared-wiki-%d-%06x" (Unix.getpid ()) (Random.bits ()))
  in
  Fs_compat.mkdir_p base_path;
  f base_path
;;

let with_wiki f () =
  with_base (fun base_path ->
    write_fixture base_path;
    f base_path)
;;

let contains haystack needle =
  let needle_length = String.length needle
  and haystack_length = String.length haystack in
  let rec from index =
    index + needle_length <= haystack_length
    && (String.equal (String.sub haystack index needle_length) needle || from (index + 1))
  in
  needle_length = 0 || from 0
;;

(* The status and the [data] of an answer, after reading all of it as text. *)
let read what ((status, json) : Server_shared_wiki_http.response) =
  let text = Yojson.Safe.to_string json in
  List.iter
    (fun marker ->
       check bool (what ^ " holds no " ^ marker) false (contains text marker))
    never_shown;
  Httpun.Status.to_code status, U.member "data" json
;;

let ok what answer =
  let status, data = read what answer in
  check int (what ^ " answers") 200 status;
  data
;;

let keys json = U.keys json |> List.sort String.compare
let strings json = U.to_list json |> List.map U.to_string

let slugs_in member data =
  U.to_list (U.member member data)
  |> List.map (fun row -> U.to_string (U.member "slug" row))
;;

let tag_counts data =
  U.to_list (U.member "tags" data)
  |> List.map (fun row ->
    U.to_string (U.member "tag" row), U.to_int (U.member "count" row))
;;

let wiki_list ?tag base_path =
  ok "the list" (Server_shared_wiki_http.pages chosen ~base_path ~tag)
;;

let search ?(limit = 30) base_path query =
  ok "a search" (Server_shared_wiki_http.search chosen ~base_path ~query ~limit)
;;

let row_keys = [ "revision"; "slug"; "summary"; "tags"; "title" ]

let test_the_list_holds_the_chosen_pages_that_read base_path =
  let data = wiki_list base_path in
  check (list string) "its members" [ "pages"; "tags" ] (keys data);
  check
    (list string)
    "the chosen pages that read, by title"
    [ "team-notes"; "deploy-runbook" ]
    (slugs_in "pages" data);
  List.iter
    (fun row -> check (list string) "the columns of a row" row_keys (keys row))
    (U.to_list (U.member "pages" data));
  check
    (list (pair string int))
    "the tags of those pages only"
    [ "ops", 2; "release", 1 ]
    (tag_counts data)
;;

let test_a_tag_filters_the_list_ignoring_case base_path =
  let data = wiki_list ~tag:"RELEASE" base_path in
  check (list string) "the page with the tag" [ "deploy-runbook" ] (slugs_in "pages" data);
  check
    (list (pair string int))
    "the tag counts still cover every chosen page"
    [ "ops", 2; "release", 1 ]
    (tag_counts data)
;;

let test_a_page_holds_the_columns_the_rfc_lists base_path =
  let data =
    ok
      "a chosen page"
      (Server_shared_wiki_http.page chosen ~base_path ~slug:"deploy-runbook")
  in
  check
    (list string)
    "its members"
    [ "body_markdown"; "frontmatter"; "media_refs"; "sha256"; "slug" ]
    (keys data);
  let frontmatter = U.member "frontmatter" data in
  check
    (list string)
    "the frontmatter members"
    [ "revision"; "tags"; "title" ]
    (keys frontmatter);
  check
    string
    "the title"
    "Zebra deploy runbook"
    (U.to_string (U.member "title" frontmatter));
  check int "the revision" 3 (U.to_int (U.member "revision" frontmatter));
  check
    (list string)
    "the tags"
    [ "ops"; "release" ]
    (strings (U.member "tags" frontmatter));
  check string "the body" runbook_body (U.to_string (U.member "body_markdown" data));
  check
    string
    "the digest of the file"
    (Auth.sha256_hash runbook)
    (U.to_string (U.member "sha256" data));
  check
    (list string)
    "the media the body references"
    [ media_digest ]
    (strings (U.member "media_refs" data))
;;

let test_a_name_without_a_chosen_page_is_not_found base_path =
  List.iter
    (fun slug ->
       let status, _ =
         read slug (Server_shared_wiki_http.page chosen ~base_path ~slug)
       in
       check int (Printf.sprintf "%S is not found" slug) 404 status)
    [ "secret-plan" (* not chosen *)
    ; "not-written" (* chosen, no file *)
    ; "large-page" (* chosen, over the size limit *)
    ; "linked-page" (* chosen, a link to the page not chosen *)
    ; "../secret-plan"
    ; "Deploy-Runbook"
    ; "index"
    ]
;;

let test_a_chosen_page_that_does_not_read_answers_503 base_path =
  let status, _ =
    read
      "a broken page"
      (Server_shared_wiki_http.page chosen ~base_path ~slug:"broken-page")
  in
  check int "the page cannot be read" 503 status
;;

let ranked data =
  U.to_list (U.member "results" data)
  |> List.map (fun result ->
    U.to_string (U.member "slug" result), U.to_float (U.member "score" result))
;;

let test_a_search_ranks_the_chosen_pages_alone base_path =
  let data = search base_path "release" in
  check
    (list string)
    "its members"
    [ "count"; "limit"; "query"; "results" ]
    (keys data);
  check
    (list string)
    "the chosen pages that match"
    [ "deploy-runbook"; "team-notes" ]
    (List.sort String.compare (slugs_in "results" data));
  check int "the count is of those" 2 (U.to_int (U.member "count" data));
  List.iter
    (fun result ->
       check
         (list string)
         "the columns of a result"
         (List.sort String.compare ("match_tier" :: "score" :: "snippets" :: row_keys))
         (keys result))
    (U.to_list (U.member "results" data));
  let before = ranked data in
  List.iter (write_hidden_page ~base_path) [ "secret-roadmap"; "secret-budget" ];
  check
    (list (pair string (float 1e-12)))
    "pages that were not chosen do not move a score"
    before
    (ranked (search base_path "release"))
;;

let test_a_search_asks_for_words_and_bounds_the_count base_path =
  let status, _ =
    read
      "a blank search"
      (Server_shared_wiki_http.search chosen ~base_path ~query:"  " ~limit:30)
  in
  check int "a blank query is refused" 400 status;
  let one = search ~limit:0 base_path "release" in
  check int "a limit below one is one" 1 (U.to_int (U.member "limit" one));
  check int "and one result comes back" 1 (List.length (ranked one));
  check
    int
    "a limit past the maximum is the maximum"
    100
    (U.to_int (U.member "limit" (search ~limit:1000 base_path "release")))
;;

let test_nothing_is_shown_without_a_chosen_page base_path =
  let nothing = Share_config.empty in
  let listed =
    ok "the empty list" (Server_shared_wiki_http.pages nothing ~base_path ~tag:None)
  in
  check (list string) "no page" [] (slugs_in "pages" listed);
  check (list (pair string int)) "no tag" [] (tag_counts listed);
  let searched =
    ok
      "the empty search"
      (Server_shared_wiki_http.search nothing ~base_path ~query:"release" ~limit:30)
  in
  check (list string) "no result" [] (slugs_in "results" searched);
  let status, _ =
    read
      "a page"
      (Server_shared_wiki_http.page nothing ~base_path ~slug:"deploy-runbook")
  in
  check int "a page is not found" 404 status
;;

let test_a_wiki_that_cannot_be_listed_matters_only_when_a_page_is_chosen () =
  with_base
  @@ fun base_path ->
  let root = Tool_wiki.wiki_root ~base_path in
  Fs_compat.mkdir_p (Filename.dirname root);
  Out_channel.with_open_bin root (fun channel ->
    Out_channel.output_string channel "a file where the directory belongs");
  let status_of what answer = fst (read what answer) in
  check
    int
    "with nothing chosen the list answers"
    200
    (status_of
       "the empty list"
       (Server_shared_wiki_http.pages Share_config.empty ~base_path ~tag:None));
  check
    int
    "and so does a search"
    200
    (status_of
       "the empty search"
       (Server_shared_wiki_http.search
          Share_config.empty
          ~base_path
          ~query:"release"
          ~limit:30));
  check
    int
    "with a page chosen the list cannot be read"
    503
    (status_of "the list" (Server_shared_wiki_http.pages chosen ~base_path ~tag:None))
;;

let () =
  let case name f = test_case name `Quick (with_wiki f) in
  run
    "shared-wiki"
    [ ( "pages"
      , [ case
            "the list holds the chosen pages that read"
            test_the_list_holds_the_chosen_pages_that_read
        ; case
            "a tag filters the list, ignoring case"
            test_a_tag_filters_the_list_ignoring_case
        ; case
            "a page holds the columns the RFC lists"
            test_a_page_holds_the_columns_the_rfc_lists
        ; case
            "a name without a chosen page is not found"
            test_a_name_without_a_chosen_page_is_not_found
        ; case
            "a chosen page that does not read answers 503"
            test_a_chosen_page_that_does_not_read_answers_503
        ] )
    ; ( "search"
      , [ case
            "a search ranks the chosen pages alone"
            test_a_search_ranks_the_chosen_pages_alone
        ; case
            "a search asks for words and bounds the count"
            test_a_search_asks_for_words_and_bounds_the_count
        ] )
    ; ( "settings"
      , [ case
            "nothing is shown without a chosen page"
            test_nothing_is_shown_without_a_chosen_page
        ; test_case
            "a wiki that cannot be listed matters only when a page is chosen"
            `Quick
            test_a_wiki_that_cannot_be_listed_matters_only_when_a_page_is_chosen
        ] )
    ]
;;
