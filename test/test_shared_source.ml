(* The shared source of an account server (RFC
   accounts-read-a-running-installation 3.5): how config.json names it, what a
   boot refuses, and what the server sends the installation and makes of its
   answers. The installation is a stub on loopback. *)

open Masc
module D = Masc_domain
module S = Shared_source
module Stub = Shared_origin_stub

(* ---- config.json ---- *)

let source_json ~url ~token_file =
  `Assoc [ "url", `String url; "token_file", `String token_file ]
;;

let config_with value = `Assoc [ "enabled", `Bool true; "shared_source", value ]

let refused_by_the_decoder label json =
  match D.auth_config_of_yojson json with
  | Ok _ -> Alcotest.failf "%s: decoded" label
  | Error message ->
    Alcotest.(check bool)
      (label ^ ": names the member")
      true
      (String_util.contains_substring message "\"shared_source\"")
;;

let test_member_absent () =
  match D.auth_config_of_yojson (`Assoc [ "enabled", `Bool true ]) with
  | Error message -> Alcotest.fail message
  | Ok config ->
    Alcotest.(check bool) "no member, no source" true (Option.is_none config.D.shared_source);
    (match D.auth_config_to_yojson config with
     | `Assoc fields ->
       Alcotest.(check bool) "not written" false (List.mem_assoc "shared_source" fields)
     | _ -> Alcotest.fail "the encoder wrote something that is not an object")
;;

let test_member_kept () =
  let source =
    source_json ~url:"http://127.0.0.1:8935" ~token_file:"/home/operator/shared-reader.token"
  in
  let expected =
    Some
      { D.url = "http://127.0.0.1:8935"; token_file = "/home/operator/shared-reader.token" }
  in
  match D.auth_config_of_yojson (config_with source) with
  | Error message -> Alcotest.fail message
  | Ok config ->
    Alcotest.(check bool) "read" true (config.D.shared_source = expected);
    (* A rewrite of the file, as [masc auth enable] makes, keeps it. *)
    (match
       D.auth_config_of_yojson
         (D.auth_config_to_yojson { config with D.require_token = false })
     with
     | Error message -> Alcotest.fail message
     | Ok back ->
       Alcotest.(check bool) "kept by a rewrite" true (back.D.shared_source = expected))
;;

let test_member_shape () =
  let url = "http://127.0.0.1:8935" in
  let token_file = "/f" in
  refused_by_the_decoder "null" (config_with `Null);
  refused_by_the_decoder "a string" (config_with (`String url));
  refused_by_the_decoder
    "an unknown field"
    (config_with
       (`Assoc
           [ "url", `String url; "token_file", `String token_file; "token", `String "s" ]));
  refused_by_the_decoder
    "a duplicate field"
    (config_with
       (`Assoc
           [ "url", `String url; "url", `String url; "token_file", `String token_file ]));
  refused_by_the_decoder "no url" (config_with (`Assoc [ "token_file", `String token_file ]));
  refused_by_the_decoder "no token_file" (config_with (`Assoc [ "url", `String url ]));
  refused_by_the_decoder "an empty url" (config_with (source_json ~url:"" ~token_file));
  refused_by_the_decoder
    "an empty token_file"
    (config_with (source_json ~url ~token_file:""));
  refused_by_the_decoder
    "a url that is a number"
    (config_with (`Assoc [ "url", `Int 8935; "token_file", `String token_file ]))
;;

(* ---- the judgment of a boot ---- *)

let refusal_label : S.refusal -> string = function
  | S.Url_not_readable -> "url not readable"
  | S.Url_not_http -> "url not http"
  | S.Url_names_more_than_an_origin -> "url names more than an origin"
  | S.Url_not_loopback { host } -> "url not loopback: " ^ host
  | S.Url_without_a_port_in_range -> "url without a port in range"
  | S.Token_file_not_absolute { token_file } -> "token file not absolute: " ^ token_file
;;

let judged ?(token_file = "/home/operator/shared-reader.token") url =
  match S.of_config { D.url; token_file } with
  | Ok source -> "served from " ^ S.origin_to_string source
  | Error refusal -> refusal_label refusal
;;

let test_urls_on_loopback () =
  List.iter
    (fun (url, origin) -> Alcotest.(check string) url ("served from " ^ origin) (judged url))
    [ "http://127.0.0.1:8935", "http://127.0.0.1:8935"
    ; "http://127.0.0.1:8935/", "http://127.0.0.1:8935"
    ; "HTTP://127.0.0.1:8935", "http://127.0.0.1:8935"
    ; "http://localhost:8935", "http://localhost:8935"
    ; "http://[::1]:8935", "http://[::1]:8935"
    ; "http://127.0.0.1:1", "http://127.0.0.1:1"
    ; "http://127.0.0.1:65535", "http://127.0.0.1:65535"
    ]
;;

let test_urls_refused () =
  List.iter
    (fun (url, label) -> Alcotest.(check string) url label (judged url))
    [ "https://127.0.0.1:8935", "url not http"
    ; "127.0.0.1:8935", "url not http"
    ; "http://", "url not readable"
    ; "http://operator:secret@127.0.0.1:8935", "url names more than an origin"
    ; "http://127.0.0.1:8935/api", "url names more than an origin"
    ; "http://127.0.0.1:8935?q=1", "url names more than an origin"
    ; "http://127.0.0.1:8935/#part", "url names more than an origin"
    ; "http://10.0.0.1:8935", "url not loopback: 10.0.0.1"
    ; "http://0.0.0.0:8935", "url not loopback: 0.0.0.0"
    ; "http://127.invalid:8935", "url not loopback: 127.invalid"
    ; "http://masc.example", "url not loopback: masc.example"
    ; "http://127.0.0.1", "url without a port in range"
    ; "http://127.0.0.1:", "url without a port in range"
    ; "http://127.0.0.1:0", "url without a port in range"
    ; "http://127.0.0.1:65536", "url without a port in range"
    ; "http://127.0.0.1:74471", "url without a port in range"
    ; "http://127.0.0.1:99999999999999999999", "url without a port in range"
    ]
;;

let test_token_file_relative () =
  Alcotest.(check string)
    "a relative token file"
    "token file not absolute: shared-reader.token"
    (judged ~token_file:"shared-reader.token" "http://127.0.0.1:8935")
;;

(* ---- what is asked ---- *)

(* The query of a member's request: the names of the origin's routes, and names
   that must not reach it. [q] holds the characters that would end its value or
   add another one if they went out as they are. *)
let member_query =
  [ "hearth", "open"
  ; "sort_by", "recent"
  ; "limit", "5"
  ; "offset", "10"
  ; "q", "a&limit=999 #%+, b"
  ; "comment_offset", "2"
  ; "comment_limit", "3"
  ; "comment_focus", "c-" ^ String.make 32 'a'
  ; "agent", "someone"
  ; "voter", "someone"
  ; "author", "someone"
  ; "exclude_system", "true"
  ; "exclude_automation", "false"
  ; "signal_only", "true"
  ; "token", "member-secret"
  ; "tag", "a/b c&d"
  ; "query", "other words"
  ; "source", "research"
  ; "sort", "updated"
  ]
;;

let query name = List.assoc_opt name member_query

let path_of target =
  match String.index_opt target '?' with
  | Some at -> String.sub target 0 at
  | None -> target
;;

(* The parameters of a target, counted by their separators: a value that went
   out unencoded would add one. *)
let parameter_count target =
  match String.index_opt target '?' with
  | None -> 0
  | Some at ->
    String.sub target (at + 1) (String.length target - at - 1)
    |> String.split_on_char '&'
    |> List.length
;;

(* [target] read as the installation reads it. *)
let check_target label target ~path ~kept =
  Alcotest.(check string) (label ^ ": path") path (path_of target);
  let request = Httpun.Request.create `GET target in
  List.iter
    (fun (name, value) ->
       let expected = if List.mem name kept then Some value else None in
       Alcotest.(check (option string))
         (label ^ ": " ^ name)
         expected
         (Server_utils.query_param request name))
    member_query;
  Alcotest.(check int) (label ^ ": parameters") (List.length kept) (parameter_count target)
;;

let asked label = function
  | Some request -> request
  | None -> Alcotest.failf "%s: refused" label
;;

let posts_names =
  [ "hearth"; "sort_by"; "limit"; "offset"; "q"; "exclude_system"; "exclude_automation"; "signal_only" ]
;;
let post_names = [ "comment_offset"; "comment_limit"; "comment_focus" ]

let test_only_listed_names_are_asked () =
  let check label request ~path ~kept =
    check_target label (S.target_of_request request) ~path ~kept
  in
  check "posts" (S.board_posts ~query) ~path:"/api/v1/shared/board/posts" ~kept:posts_names;
  check
    "post"
    (asked "post" (S.board_post ~query ~post_id:"p-0a1_B"))
    ~path:"/api/v1/shared/board/posts/p-0a1_B"
    ~kept:post_names;
  let malformed_focus name =
    if String.equal name "comment_focus" then Some "c-not-an-id" else query name
  in
  check
    "post with invalid focus"
    (asked "post" (S.board_post ~query:malformed_focus ~post_id:"p-0a1_B"))
    ~path:"/api/v1/shared/board/posts/p-0a1_B"
    ~kept:[ "comment_offset"; "comment_limit" ];
  check "hearths" S.board_hearths ~path:"/api/v1/shared/board/hearths" ~kept:[];
  check "sub-boards" S.board_sub_boards ~path:"/api/v1/shared/board/sub-boards" ~kept:[];
  check
    "sub-board"
    (asked "sub-board" (S.board_sub_board ~sub_board_id:"sb-1"))
    ~path:"/api/v1/shared/board/sub-boards/sb-1"
    ~kept:[];
  check "wiki pages" (S.wiki_pages ~query) ~path:"/api/v1/shared/wiki" ~kept:[ "tag" ];
  check
    "wiki search"
    (asked "wiki search" (S.wiki_search ~query))
    ~path:"/api/v1/shared/wiki/search"
    ~kept:[ "q"; "limit" ];
  check
    "wiki page"
    (asked "wiki page" (S.wiki_page ~slug:"a-page-2"))
    ~path:"/api/v1/shared/wiki/a-page-2"
    ~kept:[]
;;

let test_ids_that_are_not_ids () =
  List.iter
    (fun id ->
       Alcotest.(check bool)
         (Printf.sprintf "post %S" id)
         true
         (Option.is_none (S.board_post ~query ~post_id:id));
       Alcotest.(check bool)
         (Printf.sprintf "sub-board %S" id)
         true
         (Option.is_none (S.board_sub_board ~sub_board_id:id)))
    [ ""; ".."; "p/1"; "p%2F1"; "p 1"; "p?limit=9"; "p#1"; String.make 65 'a' ];
  List.iter
    (fun slug ->
       Alcotest.(check bool)
         (Printf.sprintf "wiki page %S" slug)
         true
         (Option.is_none (S.wiki_page ~slug)))
    [ ""
    ; ".."
    ; "a/b"
    ; "a%2Fb"
    ; "a b"
    ; "A-page"
    ; "a_b"
    ; "-a"
    ; "a-"
    ; "a.md"
    ; "a?limit=9"
    ; "a#1"
    ; "index"
    ; "log"
    ; "search"
    ]
;;

let an_artifact_id = "artifact-" ^ String.make 32 'a'

let test_the_artifact_questions () =
  let target request = S.target_of_request request in
  Alcotest.(check string) "the list" "/api/v1/shared/artifacts" (target S.artifacts);
  Alcotest.(check string)
    "a document"
    ("/api/v1/shared/artifacts/" ^ an_artifact_id)
    (target (asked "a document" (S.artifact ~revision:None ~id:an_artifact_id)));
  Alcotest.(check string)
    "a document of a revision"
    ("/api/v1/shared/artifacts/" ^ an_artifact_id ^ "?revision=2")
    (target
       (asked "a revision" (S.artifact ~revision:(Some 2) ~id:an_artifact_id)));
  List.iter
    (fun id ->
       Alcotest.(check bool)
         (Printf.sprintf "artifact %S" id)
         true
         (Option.is_none (S.artifact ~revision:None ~id)))
    [ ""
    ; ".."
    ; "artifact-1"
    ; "artifact-" ^ String.make 32 'A'
    ; "artifact-" ^ String.make 31 'a'
    ; "artifact-" ^ String.make 33 'a'
    ; an_artifact_id ^ "/x"
    ; an_artifact_id ^ "?revision=1"
    ]
;;

(* The search words are [q], or [query] without a [q]; with no words nothing is
   asked. *)
let test_the_search_words () =
  let only pairs name = List.assoc_opt name pairs in
  let words_of label pairs =
    match S.wiki_search ~query:(only pairs) with
    | None -> None
    | Some request ->
      let target = S.target_of_request request in
      Alcotest.(check string) (label ^ ": path") "/api/v1/shared/wiki/search" (path_of target);
      Server_utils.query_param (Httpun.Request.create `GET target) "q"
  in
  List.iter
    (fun (label, pairs, expected) ->
       Alcotest.(check (option string)) label expected (words_of label pairs))
    [ "q", [ "q", "words here" ], Some "words here"
    ; "query without q", [ "query", "other words" ], Some "other words"
    ; "q over query", [ "q", "first"; "query", "second" ], Some "first"
    ; "none", [], None
    ; "a blank q", [ "q", "   "; "query", "ignored" ], None
    ; "an empty query", [ "query", "" ], None
    ]
;;

(* ---- the answers of the installation ---- *)

let write_file path content =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)
;;

let with_token_file content f =
  let path = Filename.temp_file "shared-reader-" ".token" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
       write_file path content;
       f path)
;;

(* A stub installation and a client of its own, ended with the case. *)
let with_origin f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        let origin = Stub.start ~sw ~net:(Eio.Stdenv.net env) in
        f ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) origin)))
;;

let source_of ~url ~token_file =
  match S.of_config { D.url; token_file } with
  | Ok source -> source
  | Error refusal -> Alcotest.fail (S.refusal_to_string refusal)
;;

let outcome = function
  | Ok json -> "ok " ^ Yojson.Safe.to_string json
  | Error S.No_such_record -> "no such record"
  | Error (S.Unauthorized _) -> "unauthorized"
  | Error (S.Unavailable _) -> "unavailable"
;;

let bearers received =
  List.map
    (fun (seen : Stub.seen) -> List.assoc_opt "authorization" seen.headers)
    received
;;

let test_what_the_installation_is_sent () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token-1\n" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      Stub.answers origin (fun (_ : string) -> 200, {|{"posts":[]}|});
      Alcotest.(check string)
        "answer"
        {|ok {"posts":[]}|}
        (outcome (S.fetch source ~clock (S.board_posts ~query)));
      match Stub.take origin with
      | [ seen ] ->
        check_target "sent" seen.target ~path:"/api/v1/shared/board/posts" ~kept:posts_names;
        Alcotest.(check (option string))
          "bearer, without the end of the line"
          (Some "Bearer reader-token-1")
          (List.assoc_opt "authorization" seen.headers);
        Alcotest.(check (option string)) "no cookie" None (List.assoc_opt "cookie" seen.headers)
      | received -> Alcotest.failf "%d requests" (List.length received)))
;;

let test_the_token_is_read_for_each_request () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token-1" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      let ask () = outcome (S.fetch source ~clock S.board_hearths) in
      Alcotest.(check string) "first" "ok {}" (ask ());
      write_file token_file "reader-token-2";
      Alcotest.(check string) "after the new token" "ok {}" (ask ());
      Alcotest.(check (list (option string)))
        "each request sends the token the file holds"
        [ Some "Bearer reader-token-1"; Some "Bearer reader-token-2" ]
        (bearers (Stub.take origin))))
;;

let test_nothing_is_sent_without_a_token () =
  with_origin (fun ~net:_ ~clock origin ->
    let ask token_file =
      outcome (S.fetch (source_of ~url:(Stub.url origin) ~token_file) ~clock S.board_hearths)
    in
    let missing = Filename.temp_file "shared-reader-" ".token" in
    Sys.remove missing;
    Alcotest.(check string) "no file" "unauthorized" (ask missing);
    with_token_file " \n" (fun blank ->
      Alcotest.(check string) "a blank file" "unauthorized" (ask blank));
    Alcotest.(check int) "no request" 0 (List.length (Stub.take origin)))
;;

let test_what_an_answer_means () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      let post =
        asked "post" (S.board_post ~query:(fun (_ : string) -> None) ~post_id:"p-1")
      in
      List.iter
        (fun (label, status, body, request, expected) ->
           Stub.answers origin (fun (_ : string) -> status, body);
           let answer = S.fetch source ~clock request in
           Alcotest.(check string) label expected (outcome answer);
           match answer with
           | Ok _ | Error S.No_such_record -> ()
           | Error (S.Unauthorized detail | S.Unavailable detail) ->
             Alcotest.(check bool)
               (label ^ ": the log text holds neither the token nor the body")
               false
               (String_util.contains_substring detail "reader-token"
                || String_util.contains_substring detail "installation-detail"))
        [ "a record that is not there", 404, "{}", post, "no such record"
        ; "a list with no route", 404, "{}", S.board_hearths, "unavailable"
        ; ( "a refused token"
          , 401
          , {|{"error":"installation-detail"}|}
          , S.board_hearths
          , "unauthorized" )
        ; "a role without the permission", 403, "{}", post, "unauthorized"
        ; ( "a wiki page that is not there"
          , 404
          , "{}"
          , asked "a page" (S.wiki_page ~slug:"a-page")
          , "no such record" )
        ; ( "a wiki search with no route"
          , 404
          , "{}"
          , asked "a search" (S.wiki_search ~query)
          , "unavailable" )
        ; ( "a wiki list with no route"
          , 404
          , "{}"
          , S.wiki_pages ~query
          , "unavailable" )
        ; ( "an artifact that is not there"
          , 404
          , "{}"
          , asked "an artifact" (S.artifact ~revision:None ~id:an_artifact_id)
          , "no such record" )
        ; "an artifact list with no route", 404, "{}", S.artifacts, "unavailable"
        ; ( "a broken installation"
          , 500
          , {|{"error":"installation-detail"}|}
          , S.board_hearths
          , "unavailable" )
        ; "a 302 without a Location", 302, "{}", S.board_hearths, "unavailable"
        ; "an answer that is not JSON", 200, "installation-detail", post, "unavailable"
        ]))
;;

(* The installation publishes a body of up to
   [Tool_blob_store.max_served_bytes], and the JSON writer makes two bytes of a
   newline, so a document of 17 MiB of newlines is an answer of more than
   32 MiB. A list keeps the limit of 32 MiB. *)
let test_a_document_longer_than_other_answers_is_read () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      let content = String.make (17 * 1024 * 1024) '\n' in
      let body = Yojson.Safe.to_string (`Assoc [ "content", `String content ]) in
      Stub.answers origin (fun (_ : string) -> 200, body);
      let read request =
        match S.fetch source ~clock request with
        | Ok json ->
          let read_content = Yojson.Safe.Util.(to_string (member "content" json)) in
          if String.equal read_content content then "the whole body" else "another body"
        | Error _ as error -> outcome error
      in
      Alcotest.(check string)
        "a document"
        "the whole body"
        (read (asked "an artifact" (S.artifact ~revision:None ~id:an_artifact_id)));
      Alcotest.(check string) "a list" "unavailable" (read S.artifacts)))
;;

(* The bearer goes to the configured origin only: a redirect to another
   listener is not followed. *)
let test_a_redirect_is_not_followed () =
  with_origin (fun ~net ~clock origin ->
    with_token_file "reader-token" (fun token_file ->
      Eio.Switch.run (fun sw ->
        let elsewhere = Stub.start ~sw ~net in
        Stub.redirects origin ~location:(Stub.url elsewhere ^ "/api/v1/shared/board/hearths");
        Stub.answers origin (fun (_ : string) -> 302, "{}");
        let source = source_of ~url:(Stub.url origin) ~token_file in
        Alcotest.(check string)
          "answer"
          "unavailable"
          (outcome (S.fetch source ~clock S.board_hearths));
        Alcotest.(check int) "the origin is asked once" 1 (List.length (Stub.take origin));
        Alcotest.(check int)
          "nothing reaches the other listener"
          0
          (List.length (Stub.take elsewhere)))))
;;

(* A port that was free a moment ago has no listener. *)
let free_port net =
  Eio.Switch.run (fun sw ->
    let socket =
      Eio.Net.listen ~sw ~backlog:1 net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix (_ : string) -> Alcotest.fail "not a TCP socket")
;;

let test_an_installation_that_is_down () =
  with_origin (fun ~net ~clock _ ->
    with_token_file "reader-token" (fun token_file ->
      let url = Printf.sprintf "http://127.0.0.1:%d" (free_port net) in
      Alcotest.(check string)
        "no listener"
        "unavailable"
        (outcome (S.fetch (source_of ~url ~token_file) ~clock S.board_hearths))))
;;

(* ---- attachment bytes ---- *)

let a_digest = String.make 64 'a'

(* The headers an attachment route of an installation sends with bytes. *)
let bytes_headers ?content_range () =
  [ "Content-Type", "image/gif"
  ; "Content-Disposition", {|inline; filename="a.gif"|}
  ]
  @ Option.fold
      ~none:[]
      ~some:(fun value -> [ "Content-Range", value ])
      content_range
;;

let bytes_outcome = function
  | Ok { S.part; content_type; content_disposition; bytes } ->
    let part =
      match part with
      | S.Whole -> "whole"
      | S.Part { content_range } -> "part " ^ content_range
      | S.Range_not_satisfiable { content_range } -> "unsatisfiable " ^ content_range
    in
    String.concat " / " [ part; content_type; content_disposition; bytes ]
  | Error S.No_such_record -> "no such record"
  | Error (S.Unauthorized _) -> "unauthorized"
  | Error (S.Unavailable _) -> "unavailable"
;;

let described = {|image/gif / inline; filename="a.gif"|}

let test_attachment_digests () =
  List.iter
    (fun (label, sha256) ->
       Alcotest.(check bool)
         label
         true
         (Option.is_none (S.attachment ~sha256 ~range:None)))
    [ "an id and not a digest", "att_" ^ a_digest
    ; "upper case", String.make 64 'A'
    ; "short", String.make 63 'a'
    ; "a path", String.make 62 'a' ^ "/a"
    ]
;;

let test_what_is_sent_for_bytes () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      let fetched range =
        S.fetch_attachment
          source
          ~clock
          (asked "an attachment" (S.attachment ~sha256:a_digest ~range))
        |> bytes_outcome
      in
      let sent () =
        match Stub.take origin with
        | [ seen ] ->
          Alcotest.(check string)
            "target"
            ("/api/v1/shared/attachments/att_" ^ a_digest)
            seen.target;
          Alcotest.(check (option string))
            "bearer"
            (Some "Bearer reader-token")
            (List.assoc_opt "authorization" seen.headers);
          Alcotest.(check (option string)) "no cookie" None (List.assoc_opt "cookie" seen.headers);
          List.assoc_opt "range" seen.headers
        | received -> Alcotest.failf "%d requests" (List.length received)
      in
      Stub.answers_with origin (fun (_ : string) -> 200, bytes_headers (), "GIF89a");
      Alcotest.(check string)
        "the whole attachment"
        ("whole / " ^ described ^ " / GIF89a")
        (fetched None);
      Alcotest.(check (option string)) "no range asked" None (sent ());
      Stub.answers_with origin (fun (_ : string) ->
        206, bytes_headers ~content_range:"bytes 0-3/6" (), "GIF8");
      Alcotest.(check string)
        "a part"
        ("part bytes 0-3/6 / " ^ described ^ " / GIF8")
        (fetched (Attachment_range.of_header "bytes= 0 - 3"));
      Alcotest.(check (option string)) "the range, written again" (Some "bytes=0-3") (sent ())))
;;

let test_what_a_bytes_answer_means () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      let request = asked "an attachment" (S.attachment ~sha256:a_digest ~range:None) in
      List.iter
        (fun (label, status, headers, expected) ->
           Stub.answers_with origin (fun (_ : string) -> status, headers, "");
           Alcotest.(check string)
             label
             expected
             (bytes_outcome (S.fetch_attachment source ~clock request)))
        [ ( "a range past the end"
          , 416
          , bytes_headers ~content_range:"bytes */6" ()
          , "unsatisfiable bytes */6 / " ^ described ^ " / " )
        ; "no disposition", 200, [ "Content-Type", "image/gif" ], "unavailable"
        ; "a part with no range", 206, bytes_headers (), "unavailable"
        ; "not there or not chosen", 404, [], "no such record"
        ; "a refused token", 403, [], "unauthorized"
        ; "a broken installation", 500, [], "unavailable"
        ]))
;;

(* A body that stops short of its length is not the attachment. A length past
   both upload limits is refused before the body is read, and the reason names
   the limit: without that limit the same answer is unavailable too, because the
   body never comes. *)
let test_bytes_not_whole () =
  with_origin (fun ~net:_ ~clock origin ->
    with_token_file "reader-token" (fun token_file ->
      let source = source_of ~url:(Stub.url origin) ~token_file in
      let request = asked "an attachment" (S.attachment ~sha256:a_digest ~range:None) in
      let fetched ~length body =
        Stub.answers_with origin (fun (_ : string) ->
          200, ("Content-Length", length) :: bytes_headers (), body);
        S.fetch_attachment source ~clock request
      in
      Alcotest.(check string)
        "a body cut short"
        "unavailable"
        (bytes_outcome (fetched ~length:"10" "GIF8"));
      let limit =
        Int.max (Attachment_store.max_bytes ()) (Attachment_store.max_video_bytes ())
      in
      match fetched ~length:(string_of_int (limit + 1)) "" with
      | Error (S.Unavailable reason) ->
        Alcotest.(check string)
          "a length past both upload limits"
          (Printf.sprintf "HTTP 200: body exceeds %d bytes" limit)
          reason
      | outcome ->
        Alcotest.failf "a length past both upload limits: %s" (bytes_outcome outcome)))
;;

let () =
  Alcotest.run
    "shared_source"
    [ ( "config.json"
      , [ Alcotest.test_case "absent" `Quick test_member_absent
        ; Alcotest.test_case "read and written back" `Quick test_member_kept
        ; Alcotest.test_case "shape refused" `Quick test_member_shape
        ] )
    ; ( "boot judgment"
      , [ Alcotest.test_case "loopback urls" `Quick test_urls_on_loopback
        ; Alcotest.test_case "refused urls" `Quick test_urls_refused
        ; Alcotest.test_case "relative token file" `Quick test_token_file_relative
        ] )
    ; ( "requests"
      , [ Alcotest.test_case "only listed names" `Quick test_only_listed_names_are_asked
        ; Alcotest.test_case "ids that are not ids" `Quick test_ids_that_are_not_ids
        ; Alcotest.test_case "the search words" `Quick test_the_search_words
        ; Alcotest.test_case "the artifact questions" `Quick test_the_artifact_questions
        ] )
    ; ( "answers"
      , [ Alcotest.test_case "what is sent" `Quick test_what_the_installation_is_sent
        ; Alcotest.test_case "token read each time" `Quick test_the_token_is_read_for_each_request
        ; Alcotest.test_case "no token" `Quick test_nothing_is_sent_without_a_token
        ; Alcotest.test_case "statuses" `Quick test_what_an_answer_means
        ; Alcotest.test_case "a long document" `Quick
            test_a_document_longer_than_other_answers_is_read
        ; Alcotest.test_case "redirect" `Quick test_a_redirect_is_not_followed
        ; Alcotest.test_case "down" `Quick test_an_installation_that_is_down
        ] )
    ; ( "attachment bytes"
      , [ Alcotest.test_case "digests" `Quick test_attachment_digests
        ; Alcotest.test_case "what is sent" `Quick test_what_is_sent_for_bytes
        ; Alcotest.test_case "statuses" `Quick test_what_a_bytes_answer_means
        ; Alcotest.test_case "bytes not whole" `Quick test_bytes_not_whole
        ] )
    ]
;;
