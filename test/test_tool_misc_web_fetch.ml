open Alcotest

(* A reader that is sent every message whole. *)
let every_message _ = true

let handle ?(extract_mode = "markdown") ?(max_chars = 5_000)
    ?(fits_ceiling = every_message) url =
  Masc.Tool_misc_web_fetch.handle ~fits_ceiling ~tool_name:"masc_web_fetch"
    ~start_time:(Tool_timing.start ())
    (`Assoc
       [
         ("url", `String url);
         ("extractMode", `String extract_mode);
         ("maxChars", `Int max_chars);
       ])

let success_json result =
  if not (Tool_result.is_success result) then
    fail ("unexpected failure: " ^ Tool_result.message result);
  Yojson.Safe.from_string (Tool_result.message result)

let digest_named hex =
  match Agent_core_sha256.of_hex hex with
  | Ok digest -> digest
  | Error error -> fail (Agent_core_sha256.hex_error_to_string error)

let test_html_metadata_and_article_extraction () =
  let html =
    {|
<!doctype html>
<html>
  <head>
    <title>Fetch Title &amp; Proof</title>
    <meta property="og:description" content="Fetch description &amp; detail">
  </head>
  <body>
    <nav>drop me</nav>
    <article>
      <h1>Primary Article</h1>
      <p>Readable <b>content</b> &amp; links <a href="https://example.com/ref">ref</a>.</p>
    </article>
  </body>
</html>|}
  in
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
      check string "requested url" "https://example.com/start" url;
      Ok
        { Masc.Tool_misc_web_fetch.http_status = Some 200
        ; final_url = "https://example.com/final"
        ; redirect_count = 1
        ; content_type = Some "text/html; charset=utf-8"
        ; downloaded_bytes = Some (String.length html)
        ; body = html
        })
    (fun () ->
      let json = success_json (handle "https://example.com/start") in
      let open Yojson.Safe.Util in
      check string "final url" "https://example.com/final"
        (json |> member "final_url" |> to_string);
      check int "redirect count" 1 (json |> member "redirect_count" |> to_int);
      check string "content kind" "html" (json |> member "content_kind" |> to_string);
      check string "source" "article"
        (json |> member "extraction_source" |> to_string);
      check string "title" "Fetch Title & Proof" (json |> member "title" |> to_string);
      check string "description" "Fetch description & detail"
        (json |> member "description" |> to_string);
      check string "content type" "text/html; charset=utf-8"
        (json |> member "content_type" |> to_string);
      check int "downloaded bytes" (String.length html)
        (json |> member "downloaded_bytes" |> to_int);
      let text = json |> member "text" |> to_string in
      check bool "heading rendered" true (String_util.contains_substring text "# Primary Article");
      check bool "link rendered" true
        (String_util.contains_substring text "[ref](https://example.com/ref)");
      check bool "nav dropped" false (String_util.contains_substring text "drop me"))

(* Title, description and the markdown rendering run as one job on the
   domain pool when one is installed. The same document must extract to the
   same fields inline and pooled; two urls keep the response cache out of it. *)
let test_extraction_matches_on_the_pool ~env () =
  let html =
    {|<!doctype html>
<html>
  <head>
    <title>Pooled &amp; Inline</title>
    <meta property="og:description" content="Same document, two lanes">
  </head>
  <body>
    <nav>drop me</nav>
    <article>
      <h1>Heading</h1>
      <p>Body <b>text</b> with a <a href="https://example.com/ref">ref</a>.</p>
    </article>
  </body>
</html>|}
  in
  let fields url =
    Masc.Tool_misc_web_fetch.with_http_fetch_for_test
      (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
        Ok
          { Masc.Tool_misc_web_fetch.http_status = Some 200
          ; final_url = "https://example.com/final"
          ; redirect_count = 0
          ; content_type = Some "text/html; charset=utf-8"
          ; downloaded_bytes = Some (String.length html)
          ; body = html
          })
      (fun () ->
        let call () =
          Masc.Tool_misc_web_fetch.handle
            ~fits_ceiling:every_message
            ~tool_name:"masc_web_fetch"
            ~start_time:(Tool_timing.start ())
            (`Assoc
               [ "url", `String url
               ; "extractMode", `String "markdown"
               ; "maxChars", `Int 5_000
               ])
        in
        let result =
          if String.equal url "https://example.com/pooled"
          then
            Eio.Switch.run (fun sw ->
              let pool =
                Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env)
              in
              Domain_pool_ref.set pool;
              Fun.protect ~finally:Domain_pool_ref.clear_for_tests call)
          else call ()
        in
        let json = success_json result in
        let open Yojson.Safe.Util in
        ( json |> member "title" |> to_string
        , json |> member "description" |> to_string
        , json |> member "extraction_source" |> to_string
        , json |> member "text" |> to_string ))
  in
  let inline_title, inline_description, inline_source, inline_text =
    fields "https://example.com/inline"
  in
  let pooled_title, pooled_description, pooled_source, pooled_text =
    fields "https://example.com/pooled"
  in
  check string "title" "Pooled & Inline" inline_title;
  check string "pooled title" inline_title pooled_title;
  check string "pooled description" inline_description pooled_description;
  check string "pooled extraction source" inline_source pooled_source;
  check string "pooled text" inline_text pooled_text;
  check bool "heading rendered" true (String_util.contains_substring inline_text "# Heading")
;;

let test_plain_text_preserves_angle_brackets () =
  let body = "Keep <literal> tokens\nand second line." in
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
      Ok
        { Masc.Tool_misc_web_fetch.http_status = Some 200
        ; final_url = "https://example.com/plain.txt"
        ; redirect_count = 0
        ; content_type = Some "text/plain"
        ; downloaded_bytes = Some (String.length body)
        ; body
        })
    (fun () ->
      let json = success_json (handle "https://example.com/plain.txt") in
      let open Yojson.Safe.Util in
      check string "content kind" "text" (json |> member "content_kind" |> to_string);
      check string "source" "raw_text"
        (json |> member "extraction_source" |> to_string);
      let text = json |> member "text" |> to_string in
      check bool "literal brackets preserved" true
        (String_util.contains_substring text "<literal>"))

let fetched_text ?extract_mode ~content_type url body =
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
      Ok
        { Masc.Tool_misc_web_fetch.http_status = Some 200
        ; final_url = url
        ; redirect_count = 0
        ; content_type = Some content_type
        ; downloaded_bytes = Some (String.length body)
        ; body
        })
    (fun () ->
      success_json (handle ?extract_mode url)
      |> Yojson.Safe.Util.member "text"
      |> Yojson.Safe.Util.to_string)

let test_a_page_reads_as_it_is_shown () =
  let html =
    {|<article>
<h1>&lt;div&gt;: the
    element</h1>
<p>Write a &amp;lt; b, or see
<a href="https://example.com/map"><b>List&lt;int&gt;</b>.map</a>.</p>
<ul><li><p>first</p></li><li>second</li><li></li></ul>
<pre><code>def f(x):
    if x:

        return 1
</code></pre>
<table>
  <tr><th>Name</th> <th>Size</th></tr>
  <tr><td><p>int</p></td> <td>
    8 bytes</td></tr>
  <tr><td></td><td></td></tr>
  <tr><td>a cell<br>of two lines</td><td>beside it</td></tr>
</table>
<dl><dt>Term</dt><dd>Meaning</dd></dl>
</article>|}
  in
  let read extract_mode =
    fetched_text ~extract_mode ~content_type:"text/html" "https://example.com/shown" html
  in
  check string "markdown"
    {|# <div>: the element
Write a &lt; b, or see [List<int>.map](https://example.com/map).
- first
- second
```
def f(x):
    if x:

        return 1
```
| Name | Size
| int | 8 bytes
a cell
of two lines
beside it
Term
Meaning|}
    (read "markdown");
  check string "text"
    "<div>: the element Write a &lt; b, or see List<int>.map. first second def f(x): if x: \
     return 1 Name Size int 8 bytes a cell of two lines beside it Term Meaning"
    (read "text")

(* The uri library raises on a host that starts with more digits than an int
   holds. One such link failed the whole page. *)
let test_a_link_that_cannot_be_read_is_words () =
  check string "the page keeps its words" "See the mirror."
    (fetched_text ~content_type:"text/html" "https://example.com/unreadable-link"
       {|<p>See <a href="https://99999999999999999999.example.com/">the mirror</a>.</p>|})

let test_a_citation_does_not_authorize_a_request () =
  let module Fetch = Masc.Tool_misc_web_fetch in
  let cited = "http://localhost/article" in
  check (option string) "a cited host can be named" (Some "localhost")
    (Fetch.source_host cited);
  check bool "the same host is refused for a request" true
    (Result.is_error (Fetch.validate_redirect_target cited));
  List.iter
    (fun url -> check (option string) "no source identity for an unreadable address" None
        (Fetch.source_host url))
    [ "https://99999999999999999999.example.com/"
    ; "https://example.com:99999/article"
    ; "https://user@example.org/article"
    ]

let test_a_prepared_page_names_the_source_before_publication () =
  let module Fetch = Masc.Tool_misc_web_fetch in
  let requested = "https://example.org/before-publication" in
  let final_url = "https://News.Example.org.:8443/story?edition=1" in
  let prepare () =
    Fetch.prepare ~fits_ceiling:every_message ~tool_name:"masc_web_fetch"
      ~start_time:(Tool_timing.start ()) (`Assoc [ "url", `String requested ])
  in
  let body = ref "not published" in
  Fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _ ->
      Ok
        { Fetch.http_status = Some 200
        ; final_url
        ; redirect_count = 1
        ; content_type = Some "text/plain"
        ; downloaded_bytes = None
        ; body = !body
        })
    (fun () ->
      let first = prepare () in
      check (list string) "only the effective host goes into the session record"
        [ "news.example.org" ] (List.filter_map Fetch.source_host first.source_urls);
      body := "accepted";
      let second = prepare () in
      let json = success_json (second.publish ()) in
      check string "dropping a preparation left no response in the cache" "accepted"
        Yojson.Safe.Util.(json |> member "text" |> to_string))

let test_code_is_read_as_its_page_shows_it () =
  (* A page of its own for each case: the tool answers a URL it has just read
     from its cache. *)
  let read page html =
    fetched_text ~content_type:"text/html" ("https://example.com/code/" ^ page)
      ("<article>" ^ html ^ "</article>")
  in
  check string "a line in a block element of its own" "```\nnpm create app\n  cd app\nnpm start\n```"
    (read "blocks" "<pre><code><div>npm create app</div><div>  cd app</div>npm <b>start</b></code></pre>");
  check string "a heading between two blocks of code" "```\nRFC 1\n```\n## 1. Introduction\n```\n   Text\n```"
    (read "headings" "<pre>RFC 1\n\n    <h2>1. Introduction</h2>\n   Text\n</pre>");
  check string "code in a heading, a link and a list item"
    "## The f x call\n[f x](https://example.com/f)\n```\nf\n```"
    (read "inline"
       {|<h2>The <pre>f
x</pre> call</h2><div><a href="https://example.com/f"><pre>f
x</pre></a></div><ul><li><pre>f</pre></li></ul>|});
  check string "a heading in a table cell" "# Posts\n| first"
    (read "cells" "<table><tr><td></td><td><h1>Posts</h1></td></tr><tr><td>first</td></tr></table>")

let test_a_source_file_keeps_its_lines () =
  check string "indentation and blank lines" "jobs:\n  build:\n\n    steps: 1"
    (fetched_text ~content_type:"text/plain" "https://example.com/ci.yml"
       "jobs:\r\n  build:\r\n\r\n    steps: 1\r\n")

(* The answer has the text of a page for someone who is not on that page. What
   each link comes to is what [new URL(href, page)] says in a browser. *)
let test_a_link_to_another_page_has_its_whole_address () =
  let read page html = fetched_text ~content_type:"text/html" page html in
  check string "from the address of the page"
    {|[next](https://example.com/manual/5.5/coreexamples.html)
[older](https://example.com/manual/5.4/)
[log](https://example.com/git?p=glibc.git;a=summary&q=C++#log)
[api](https://docs.example.org/api)
[Korean](https://example.com/manual/5.5/index.html?lang=ko)
[install](https://example.com/%EB%AC%B8%EC%84%9C/%EC%84%A4%EC%B9%98%20%EC%95%88%EB%82%B4.html?%EC%AA%BD=%EB%91%98%EC%A7%B8%20%EC%9E%A5)
a place on this page
a mail address|}
    (read "https://example.com/manual/5.5/index.html?lang=en"
       {|<p><a href="coreexamples.html">next</a></p>
<p><a href="../5.4/">older</a></p>
<p><a href="/git?p=glibc.git;a=summary&amp;q=C++#log">log</a></p>
<p><a href="//docs.example.org/api">api</a></p>
<p><a href="?lang=ko">Korean</a></p>
<p><a href="/문서/설치 안내.html?쪽=둘째 장">install</a></p>
<p><a href="#part">a place on this page</a></p>
<p><a href="mailto:a@example.com">a mail address</a></p>|});
  check string "from the base that the page names"
    "[start](https://example.com/docs/start.html)\n[part](https://example.com/docs/#part)"
    (read "https://example.com/manual/base.html"
       {|<html><head><base href="/docs/"></head><body>
<p><a href="start.html">start</a></p><p><a href="#part">part</a></p></body></html>|});
  check string "from a base that is the page itself" "[start](https://example.com/app/start)"
    (read "https://example.com/app/"
       {|<html><head><base href="/app/"></head><body><a href="start">start</a></body></html>|})

(* The bytes are from Python's codecs. In [\x8Cc] and [\xB3\x5C] the second byte of
   a letter is an ASCII one. *)
let test_a_page_is_read_in_its_own_encoding () =
  let read ?(content_type = "text/html") name body =
    fetched_text ~content_type ("https://example.com/encoding/" ^ name) body
  in
  List.iter
    (fun (encoding, bytes, text) ->
      check string encoding text
        (read ~content_type:("text/html; charset=" ^ encoding) encoding ("<p>" ^ bytes ^ "</p>")))
    [ "EUC-KR", "\x8Cc\xB9\xE6\xB0\xA2\xC7\xCF", "똠방각하"
    ; "gb2312", "\xD6\xD0\xCE\xC4\xBEW\xED\x93", "中文網頁"
    ; "gb18030", "\xD6\xD0\xCE\xC4\xBEW\xED\x93", "中文網頁"
    ; "Big5", "\xB3\x5C\xA5\x5C\xBB\x5C", "許功蓋"
    ; "Shift_JIS", "\x95\x5C\x8E\xA6\x83\x5C\x83t\x83g \xB6\xC5", "表示ソフト ｶﾅ"
    ; "windows-1251", "\xD0\xEE\xF1\xF1\xE8\xFF", "Россия"
    ; "koi8-r", "\xF2\xCF\xD3\xD3\xC9\xD1", "Россия"
    ; "iso-8859-2", "\xC8e\xB9tina", "Čeština"
    ; "iso-8859-1", "caf\xE9 \x93\x805\x94", "café “€5”"
    ; "ISO-8859-15", "\xBDuvre 5\xA4", "œuvre 5€"
    ; "utf-8", "한글", "한글"
    ];
  let titled meta =
    "<html><head><title>\xC7\xD1\xB1\xDB \xC8\xA8</title>" ^ meta ^ "</head><p>\xB3\xAF\xBE\xBE</p>"
  in
  check string "named in the page" "날씨" (read "meta" (titled {|<meta charset="euc-kr">|}));
  check string "named as a header in the page" "날씨"
    (read "http-equiv"
       (titled {|<META HTTP-EQUIV=content-type CONTENT="text/html; charset=ks_c_5601-1987">|}));
  check string "the server is believed before the page" "café"
    (read ~content_type:"text/html; charset=utf-8" "stale-meta"
       {|<html><head><meta charset="iso-8859-1"></head><p>café</p></html>|});
  check string "a feed" "<?xml version=\"1.0\" encoding=\"EUC-KR\"?><title>날씨</title>"
    (read ~content_type:"text/xml" "feed"
       "<?xml version=\"1.0\" encoding=\"EUC-KR\"?><title>\xB3\xAF\xBE\xBE</title>");
  check string "plain text" "<meta charset=\"big5\"> 날씨"
    (read ~content_type:"text/plain; charset=euc-kr" "plain"
       "<meta charset=\"big5\"> \xB3\xAF\xBE\xBE");
  check string "UTF-16 by its byte order mark" "한글"
    (read "utf-16" "\xFF\xFE<\x00p\x00>\x00\x5C\xD5\x00\xAE<\x00/\x00p\x00>\x00");
  check string "a letter cut in two leaves the tag after it" "날\u{FFFD}\nnext"
    (read ~content_type:"text/html; charset=euc-kr" "cut" "<p>\xB3\xAF\xBE</p><p>next</p>");
  check string "a name nobody knows, on a page that is UTF-8" "한글"
    (read ~content_type:"text/html; charset=utf8mb4" "utf8mb4" "<p>한글</p>")

let test_a_page_in_an_encoding_that_is_not_read_is_refused () =
  List.iter
    (fun (encoding, bytes) ->
      let body = Printf.sprintf {|<meta charset="%s"><p>%s</p>|} encoding bytes in
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = url
            ; redirect_count = 0
            ; content_type = Some "text/html"
            ; downloaded_bytes = Some (String.length body)
            ; body
            })
        (fun () ->
          let result = handle ("https://example.com/encoding/" ^ encoding) in
          check (option string) "failure class" (Some "workflow_rejection")
            (Tool_result.failure_class result
            |> Option.map Tool_result.tool_failure_class_to_string);
          check bool "the answer names the encoding" true
            (String_util.contains_substring (Tool_result.message result) encoding)))
    [ "euc-jp", "\xC6\xFC\xCB\xDC\xB8\xEC"
      (* Letters written in ASCII bytes, which are valid UTF-8. *)
    ; "iso-2022-jp", "\x1B$BF|K\\8l\x1B(B"
    ]

let test_invalid_redirect_is_workflow_rejection () =
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
      Error
        (Masc.Tool_misc_web_fetch.Invalid_redirect
           "redirect target must be a valid http or https URL"))
    (fun () ->
      let result = handle "https://example.com/redirects-local" in
      check bool "failed" false (Tool_result.is_success result);
      check
        (option string)
        "failure class"
        (Some "workflow_rejection")
        (Tool_result.failure_class result
        |> Option.map Tool_result.tool_failure_class_to_string))

let test_own_addresses_unread_is_runtime_failure () =
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
      Error
        (Masc.Tool_misc_web_fetch.Destination_refused
           (Outbound_address.Refused_address
              (Public_address.Own_addresses_unread "fixture"))))
    (fun () ->
      check (option string) "failure class" (Some "runtime_failure")
        (Tool_result.failure_class (handle "https://example.com/own-unread")
        |> Option.map Tool_result.tool_failure_class_to_string))

(* The page is there and holds no text, so the caller picks another address.
   Nothing broke. *)
let test_a_page_without_text_is_workflow_rejection () =
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
      Ok
        { Masc.Tool_misc_web_fetch.http_status = Some 200
        ; final_url = url
        ; redirect_count = 0
        ; content_type = Some "application/pdf"
        ; downloaded_bytes = Some 4
        ; body = "%PDF"
        })
    (fun () ->
      check
        (option string)
        "failure class"
        (Some "workflow_rejection")
        (Tool_result.failure_class (handle "https://example.com/report.pdf")
        |> Option.map Tool_result.tool_failure_class_to_string))

(* Feature contract: past maxChars the text becomes a deterministic
   head/tail window around a [TRUNCATED ...] marker, and the complete
   extraction is offloaded content-addressed into the Tool_blob_store —
   the store keeper_artifact_read resolves (#28820) — with its sha256 in
   full_text_sha256 and one fact row in the corpus index. *)
let test_truncation_offloads_full_text () =
  let tmp_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-trunc-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_base 0o755;
  let line index = Printf.sprintf "line %04d of the long page" index in
  let body =
    String.concat "\n" (List.init 400 line)
  in
  Masc_test_deps.with_workspace tmp_base (fun () ->
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = "https://example.com/long"
            ; redirect_count = 0
            ; content_type = Some "text/plain"
            ; downloaded_bytes = Some (String.length body)
            ; body
            })
        (fun () ->
          let json =
            success_json
              (handle ~extract_mode:"text" ~max_chars:2_000
                 "https://example.com/long")
          in
          let open Yojson.Safe.Util in
          check bool "truncated" true (json |> member "truncated" |> to_bool);
          let text = json |> member "text" |> to_string in
          check bool "head kept" true
            (String_util.contains_substring text (line 0));
          check bool "tail kept" true
            (String_util.contains_substring text (line 399));
          check bool "marker present" true
            (String_util.contains_substring text "[TRUNCATED total_chars=");
          check bool "no outline for heading-free text" false
            (String_util.contains_substring text "[OUTLINE");
          let sha256 = json |> member "full_text_sha256" |> to_string in
          check bool "marker names the content address" true
            (String_util.contains_substring text ("full_text_sha256=" ^ sha256));
          (* The blob must resolve in the exact store keeper_artifact_read
             reads (#28820): fetch it back through Tool_blob_store. *)
          let store = Tool_blob_store.create ~base_path:tmp_base in
          let stored =
            match Tool_blob_store.fetch store ~sha256:(digest_named sha256) with
            | Ok (Some bytes) -> bytes
            | Ok None -> Alcotest.fail "offloaded blob is absent from the store"
            | Error error ->
              Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
          in
          check bool "offloaded blob holds the full extraction" true
            (String_util.contains_substring stored (line 200));
          check int "offloaded blob is complete" 400
            (List.length (String.split_on_char '\n' stored));
          (* The same round trip appended one fact row to the
             corpus index, and the row agrees with the artifact. *)
          let index_path =
            List.fold_left Filename.concat tmp_base
              [ ".masc"; "artifacts"; "web-fetch"; "index.jsonl" ]
          in
          let last_row =
            In_channel.with_open_bin index_path In_channel.input_all
            |> String.split_on_char '\n'
            |> List.filter (fun row -> not (String.equal row ""))
            |> List.rev |> List.hd
          in
          let row = Yojson.Safe.from_string last_row in
          check string "index schema" "masc.web_artifact.v1"
            (row |> member "schema" |> to_string);
          check string "index sha256 matches the blob address" sha256
            (row |> member "sha256" |> to_string);
          check string "index source_url" "https://example.com/long"
            (row |> member "source_url" |> to_string);
          check int "index bytes" (String.length stored)
            (row |> member "bytes" |> to_int);
          check bool "plain text carries no title field" true
            (row |> member "title" = `Null);
          (* Projection proof: removing the index changes no behavior. *)
          Sys.remove index_path;
          let json_again =
            success_json
              (handle ~extract_mode:"text" ~max_chars:2_000
                 "https://example.com/long")
          in
          check bool "fetch still truncates without the index" true
            (json_again |> member "truncated" |> to_bool)))

(* Feature contract: cut points that miss a newline snap to UTF-8
   codepoint starts — a Korean page with no newlines truncates into a
   window that is still valid UTF-8 end to end. *)
let test_truncation_preserves_utf8_boundaries () =
  let tmp_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-utf8-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_base 0o755;
  let body =
    String.concat " "
      (List.init 300 (fun index -> Printf.sprintf "한글본문조각%04d" index))
  in
  Masc_test_deps.with_workspace tmp_base (fun () ->
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = "https://example.com/korean"
            ; redirect_count = 0
            ; content_type = Some "text/plain"
            ; downloaded_bytes = Some (String.length body)
            ; body
            })
        (fun () ->
          let json =
            success_json
              (handle ~extract_mode:"text" ~max_chars:1_000
                 "https://example.com/korean")
          in
          let open Yojson.Safe.Util in
          check bool "truncated" true (json |> member "truncated" |> to_bool);
          let text = json |> member "text" |> to_string in
          check bool "window is valid utf8" true (String.is_valid_utf_8 text);
          check bool "head kept" true
            (String_util.contains_substring text "한글본문조각0000");
          check bool "tail kept" true
            (String_util.contains_substring text "한글본문조각0299")))

(* Feature contract: maxChars counts characters. A page of Korean text takes
   three bytes a character: one of as many characters as were asked for comes
   back whole, and the window of a longer one holds that many. *)
let test_max_chars_counts_characters () =
  let tmp_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-chars-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_base 0o755;
  let hangul characters = String.concat "" (List.init characters (fun _ -> "가")) in
  let body = hangul 3_000 in
  Masc_test_deps.with_workspace tmp_base (fun () ->
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = url
            ; redirect_count = 0
            ; content_type = Some "text/plain"
            ; downloaded_bytes = Some (String.length body)
            ; body
            })
        (fun () ->
          let open Yojson.Safe.Util in
          let read max_chars =
            success_json
              (handle ~extract_mode:"text" ~max_chars "https://example.com/hangul")
          in
          let whole = read 3_000 in
          check bool "a page within the limit is not cut" false
            (whole |> member "truncated" |> to_bool);
          check string "it comes back whole" body (whole |> member "text" |> to_string);
          check int "its characters are reported" 3_000
            (whole |> member "content_chars" |> to_int);
          let window = read 1_000 |> member "text" |> to_string in
          check bool "a longer page keeps three quarters of the limit from its start" true
            (String.starts_with ~prefix:(hangul 750 ^ "\n\n[TRUNCATED ") window);
          check bool "and one quarter from its end" true
            (String.ends_with ~suffix:("]\n\n" ^ hangul 250) window)))

(* Feature contract: a page is cut to what its reader is sent whole. Korean
   text takes three bytes a character, so a page within maxChars can be a
   message far above that. It comes back as the widest window that fits, and a
   reader with more room gets it whole. *)
let test_a_page_is_cut_to_what_its_reader_is_sent () =
  let tmp_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-ceiling-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_base 0o755;
  let line index = Printf.sprintf "한글 본문 줄 %04d" index in
  let body = String.concat "\n" (List.init 2_000 line) in
  Masc_test_deps.with_workspace tmp_base (fun () ->
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = url
            ; redirect_count = 0
            ; content_type = Some "text/plain"
            ; downloaded_bytes = Some (String.length body)
            ; body
            })
        (fun () ->
          let open Yojson.Safe.Util in
          let read limit =
            handle ~extract_mode:"text" ~max_chars:50_000
              ~fits_ceiling:(fun message -> String.length message <= limit)
              "https://example.com/ceiling"
          in
          let cut = read 20_000 in
          let bytes = String.length (Tool_result.message cut) in
          check bool "the message fits" true (bytes <= 20_000);
          check bool "and uses the room there is" true (bytes > 19_000);
          let cut = success_json cut in
          check bool "the page is cut" true (cut |> member "truncated" |> to_bool);
          let text = cut |> member "text" |> to_string in
          check bool "it starts as the page does" true
            (String.starts_with ~prefix:(line 0 ^ "\n" ^ line 1 ^ "\n") text);
          check bool "it ends as the page does" true
            (String.ends_with ~suffix:("\n" ^ line 1_998 ^ "\n" ^ line 1_999) text);
          let sha256 = digest_named (cut |> member "full_text_sha256" |> to_string) in
          (match Tool_blob_store.fetch (Tool_blob_store.create ~base_path:tmp_base) ~sha256 with
           | Ok (Some stored) -> check string "the whole page is stored" body stored
           | Ok None -> fail "the whole page is absent from the store"
           | Error error -> fail (Tool_blob_store.fetch_error_to_string error));
          let whole = success_json (read 100_000) in
          check bool "more room, no cut" false (whole |> member "truncated" |> to_bool);
          check string "the page comes back whole" body
            (whole |> member "text" |> to_string)))

(* Feature contract: the pages of a search are one message. When they do not fit
   it together each of them gets fewer characters, a page shorter than that
   stays whole, and the answer says how many each may have. *)
let test_a_search_is_cut_to_what_its_reader_is_sent () =
  let tmp_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-search-ceiling-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_base 0o755;
  let short = 1 and long = [ 2; 3; 4; 5 ] in
  let url page = Printf.sprintf "https://example.com/page-%d" page in
  let line page index = Printf.sprintf "쪽 %d 줄 %04d" page index in
  let last page = if page = short then 9 else 999 in
  let body page = String.concat "\n" (List.init (last page + 1) (line page)) in
  let search limit =
    Masc.Tool_misc_web_enrichment.handle ~base_path:tmp_base
      ~fits_ceiling:(fun message -> String.length message <= limit)
      ~host:
        (Runtime_account_access.authorize_host_without_request
           Runtime_account_access.Web_search)
      ~tool_name:"masc_web_search"
      ~start_time:(Tool_timing.start ())
      (`Assoc
         [ ("query", `String "pages of a search"); ("includeContent", `Bool true) ])
  in
  Masc.Tool_misc_web_search.with_simulated_search_for_test
    ~outcomes:
      [ ( "brave"
        , `Hits
            (List.map
               (fun page -> (Printf.sprintf "page %d" page, url page, "a snippet"))
               (short :: long)) )
      ]
    (fun () ->
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ requested ->
          let page =
            List.find (fun page -> String.equal (url page) requested) (short :: long)
          in
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = requested
            ; redirect_count = 0
            ; content_type = Some "text/plain"
            ; downloaded_bytes = None
            ; body = body page
            })
        (fun () ->
          let open Yojson.Safe.Util in
          let result_of answer = success_json answer |> member "result" in
          let max_chars answer =
            result_of answer |> member "content_max_chars" |> to_int
          in
          let text answer = result_of answer |> member "content_text" |> to_string in
          let roomy = search 1_000_000 in
          check int "with room for all, a page has the characters asked for" 4_000
            (max_chars roomy);
          let limit = 15_000 in
          check bool "that message is above the limit" true
            (String.length (Tool_result.message roomy) > limit);
          let cut = search limit in
          check bool "the message fits" true
            (String.length (Tool_result.message cut) <= limit);
          check bool "each page has fewer characters" true (max_chars cut < 4_000);
          check bool "the short page is whole" true
            (String_util.contains_substring (text cut) (body short));
          List.iter
            (fun page ->
              check bool (Printf.sprintf "page %d keeps its start" page) true
                (String_util.contains_substring (text cut) (line page 0 ^ "\n" ^ line page 1));
              check bool (Printf.sprintf "page %d keeps its end" page) true
                (String_util.contains_substring (text cut) (line page (last page))))
            long))

(* Feature contract: when the truncated extraction carries markdown
   headings, the marker is followed by an [OUTLINE ...] byte-offset map
   addressing the offloaded blob — reading the artifact at a listed
   offset lands exactly on that heading line. Fenced-code [#] lines stay
   out of the count, and collection caps at 32 rows while the header
   still reports the full heading total. *)
let test_truncation_outline_maps_headings () =
  let tmp_base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-outline-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_base 0o755;
  let section index =
    Printf.sprintf
      "## section %02d\npadding %02d alpha filler text\npadding %02d beta filler text"
      index index index
  in
  let preamble =
    [ "# Doc Title"; "```"; "# not a heading"; "```"
    ; "````"; "```sh"; "# a fence inside a longer one"; "```"; "# still code"; "````"
    ]
  in
  let body =
    String.concat "\n" (preamble @ List.init 40 (fun i -> section (i + 1)))
  in
  (* Offset of "## section 10" computed from construction, not by
     parsing the outline back: the map row must agree with it. *)
  let expected_offset =
    String.length
      (String.concat "\n" (preamble @ List.init 9 (fun i -> section (i + 1))))
    + 1
  in
  Masc_test_deps.with_workspace tmp_base (fun () ->
      Masc.Tool_misc_web_fetch.with_http_fetch_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
          Ok
            { Masc.Tool_misc_web_fetch.http_status = Some 200
            ; final_url = "https://example.com/sections"
            ; redirect_count = 0
            ; content_type = Some "text/plain"
            ; downloaded_bytes = Some (String.length body)
            ; body
            })
        (fun () ->
          let json =
            success_json
              (handle ~extract_mode:"text" ~max_chars:1_000
                 "https://example.com/sections")
          in
          let open Yojson.Safe.Util in
          check bool "truncated" true (json |> member "truncated" |> to_bool);
          let text = json |> member "text" |> to_string in
          check bool "outline header counts headings, not fenced hashes" true
            (String_util.contains_substring text "[OUTLINE headings=41 shown=32");
          let row = Printf.sprintf "\n%d ## section 10" expected_offset in
          check bool "outline row carries the constructed offset" true
            (String_util.contains_substring text row);
          let sha256 = json |> member "full_text_sha256" |> to_string in
          let store = Tool_blob_store.create ~base_path:tmp_base in
          let stored =
            match Tool_blob_store.fetch store ~sha256:(digest_named sha256) with
            | Ok (Some bytes) -> bytes
            | Ok None -> Alcotest.fail "offloaded blob is absent from the store"
            | Error error ->
              Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
          in
          let heading = "## section 10" in
          check string "offset addresses that heading in the artifact" heading
            (String.sub stored expected_offset (String.length heading))))

(* curl would refuse these two, so nothing is looked up or fetched for them. *)
let test_a_url_with_a_space_or_a_line_break_is_the_callers_error () =
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url -> failf "fetched %S" url)
    (fun () ->
      List.iter
        (fun url ->
          check (option string) (Printf.sprintf "%S" url) (Some "workflow_rejection")
            (Tool_result.failure_class (handle url)
            |> Option.map Tool_result.tool_failure_class_to_string))
        [ "https://example.com/a b"; "https://example.com/a\nb" ])

(* Feature contract: web content chooses the next fetch, so loopback,
   private, link-local, unspecified, and localhost destinations are
   rejected at the entry and at every redirect hop — as caller-input
   violations, before any network round trip. *)
let test_destination_boundary () =
  let blocked_urls =
    [ "http://127.0.0.1:8935/health"
    ; "https://localhost:8888/search"
    ; "http://sub.localhost/x"
    ; "http://[::1]/"
    ; "http://169.254.169.254/latest/meta-data/"
    ; "http://10.1.2.3/internal"
    ; "http://172.16.0.9/"
    ; "http://192.168.0.10/router"
    ; "http://0.0.0.0/"
    ; "http://[fe80::1]/"
    ; "http://[fd00::2]/"
    ; "http://[::ffff:127.0.0.1]/"
      (* The spellings curl resolves through inet_aton that Ipaddr does not
         parse; each reached 127.0.0.1, 0.0.0.0, or a local interface when
         the literal check read them as hostnames. *)
    ; "http://2130706433/"
    ; "http://0x7f000001/"
    ; "http://127.1/"
    ; "http://0177.0.0.1/"
    ; "http://0/"
    ; "http://localhost./"
    ; "http://[fe80::1%25en0]/"
      (* Userinfo would be sent as credentials the model chose. *)
    ; "http://user:secret@example.com/"
      (* Uri stops the authority at a backslash and hands the rest to the
         path, so the examined host is example.com while curl connects to
         127.0.0.1 (measured with curl 8.7.1). *)
    ; "http://example.com\\@127.0.0.1:8935/"
    ; "http://example.com\\@localhost/"
      (* A libidn2 curl maps a fullwidth t to ASCII and reaches localhost;
         the percent-encoded form decodes to the same non-ASCII bytes. *)
    ; "http://localhosｔ/"
    ; "http://localhos%EF%BD%94/"
      (* curl dials no such port, and a host is pinned as it is written. *)
    ; "https://example.com:99999/"
    ; "https://example.com:99999999999999999999/"
    ; "https://ex%61mple.com/"
    ]
  in
  List.iter
    (fun url ->
      let result = handle url in
      check bool (url ^ " rejected") false (Tool_result.is_success result);
      check (option string) (url ^ " class") (Some "workflow_rejection")
        (Tool_result.failure_class result
        |> Option.map Tool_result.tool_failure_class_to_string);
      check bool (url ^ " rejected as a redirect hop too") true
        (Result.is_error (Masc.Tool_misc_web_fetch.validate_redirect_target url)))
    blocked_urls;
  (* A public destination still flows through to the fetch boundary. *)
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
      check string "public url reaches fetch" "https://example.com/public" url;
      Ok
        { Masc.Tool_misc_web_fetch.http_status = Some 200
        ; final_url = "https://example.com/public"
        ; redirect_count = 0
        ; content_type = Some "text/plain"
        ; downloaded_bytes = Some 2
        ; body = "ok"
        })
    (fun () ->
      let json = success_json (handle "https://example.com/public") in
      check string "public body extracted" "ok"
        Yojson.Safe.Util.(json |> member "text" |> to_string));
  check bool "public hop allowed" true
    (Result.is_ok
       (Masc.Tool_misc_web_fetch.validate_redirect_target "https://example.com/next"))

(* Feature contract: a DNS name is admitted by the addresses it resolves to.
   [rebind.example] stands for a public name whose resolver answers with the
   host's loopback, as [127.0.0.1.nip.io] does; it is refused before curl
   runs, the same caller-input violation as the literal [127.0.0.1]. *)
module Loopback_answer_net = struct
  type tag = [ `Generic | `Unix ]
  type t = {
    net : tag Eio.Net.ty Eio.Resource.t;
    lookups : int ref;
  }
  let getaddrinfo t ~service _host =
    incr t.lookups;
    [`Tcp (Eio.Net.Ipaddr.V4.loopback, int_of_string service)]
  let connect _ ~sw:_ _ = fail "WebFetch connected from the MASC process"
  let getnameinfo t = Eio.Net.getnameinfo t.net
  let listen t ~reuse_addr ~reuse_port ~backlog ~sw address =
    Eio.Net.listen t.net ~reuse_addr ~reuse_port ~backlog ~sw address
  let datagram_socket t ~reuse_addr ~reuse_port ~sw address =
    Eio.Net.datagram_socket t.net ~reuse_addr ~reuse_port ~sw address
end

let test_name_resolving_to_loopback_is_refused ~env () =
  let lookups = ref 0 in
  let net = Eio.Resource.T
    ({ Loopback_answer_net.net = Eio.Stdenv.net env; lookups },
     Eio.Net.Pi.network (module Loopback_answer_net)) in
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  let result = handle "https://rebind.example/internal" in
  check bool "refused" false (Tool_result.is_success result);
  check (option string) "class" (Some "workflow_rejection")
    (Tool_result.failure_class result
    |> Option.map Tool_result.tool_failure_class_to_string);
  check int "one lookup" 1 !lookups

(* The real handler and model bridge preserve an upstream rejection as a
   failed call, without leaking its body, adding credentials, or replaying it.
   A second explicit request can succeed, proving failures were not cached. *)
let test_upstream_http_failure status =
  let calls = ref 0 in
  let url = Printf.sprintf "https://example.com/upstream-failure-%d" status in
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers ~max_response_bytes:_ requested ->
      incr calls;
      check string "requested resource" url requested;
      check bool "no account credentials attached" false
        (List.exists
           (fun (name, _) ->
             match String.lowercase_ascii name with
             | "authorization" | "cookie" -> true
             | _ -> false)
           headers);
      Ok
        { Masc.Tool_misc_web_fetch.http_status =
            Some (if !calls = 1 then status else 200)
        ; final_url = url
        ; redirect_count = 0
        ; content_type = Some "text/plain"
        ; downloaded_bytes = None
        ; body = if !calls = 1 then "upstream-private-body" else "available"
        })
    (fun () ->
      let result = handle url in
      check int "no automatic replay" 1 !calls;
      (match result with
       | Tool_result.Failed { class_ = Tool_result.Dependency_unavailable; metadata; _ } ->
           (match metadata with
            | Some json ->
                check int "typed HTTP status" status
                  Yojson.Safe.Util.(json |> member "upstream_http_status" |> to_int)
            | None -> fail "upstream status metadata missing")
       | Tool_result.Failed _ -> fail "upstream response misclassified"
       | Tool_result.Completed _ | Tool_result.Deferred _ ->
           fail "upstream rejection advanced the call");
      (match Masc.Tool_bridge.to_agent_core_typed_result result with
       | Ok _ -> fail "model bridge accepted failed fetch"
       | Error { message; recoverable; _ } ->
           check bool "no bridge replay authorization" false recoverable;
           check bool "remote body not exposed" false
             (String_util.contains_substring message "upstream-private-body");
           let json = Yojson.Safe.from_string message in
           check int "status reaches model" status
             Yojson.Safe.Util.(json |> member "masc.payload"
               |> member "upstream_http_status" |> to_int));
      let second = success_json (handle url) in
      check int "failure not cached" 2 !calls;
      check string "explicit subsequent success" "available"
        Yojson.Safe.Util.(second |> member "text" |> to_string))

let test_handle_trims_url_and_isolates_workspace_base_path () =
  let tmp_a =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-ws-a-%d" (Unix.getpid ()))
  in
  let tmp_b =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-web-fetch-ws-b-%d" (Unix.getpid ()))
  in
  Unix.mkdir tmp_a 0o755;
  Unix.mkdir tmp_b 0o755;
  let body = String.concat "\n" (List.init 200 (fun i -> Printf.sprintf "line-%03d-payload-text" i)) in
  let calls = ref 0 in
  Masc.Tool_misc_web_fetch.with_http_fetch_for_test
    (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
      incr calls;
      check string "url trimmed before fetch" "https://example.com/multi-ws" url;
      Ok
        { Masc.Tool_misc_web_fetch.http_status = Some 200
        ; final_url = url
        ; redirect_count = 0
        ; content_type = Some "text/plain"
        ; downloaded_bytes = Some (String.length body)
        ; body
        })
    (fun () ->
      let call ~base_path =
        Masc.Tool_misc_web_fetch.handle ~base_path ~fits_ceiling:every_message
          ~tool_name:"masc_web_fetch"
          ~start_time:(Tool_timing.start ())
          (`Assoc
             [ ("url", `String "  https://example.com/multi-ws  ")
             ; ("extractMode", `String "text")
             ; ("maxChars", `Int 500)
             ])
      in
      let open Yojson.Safe.Util in
      let json_a = success_json (call ~base_path:tmp_a) in
      let json_b = success_json (call ~base_path:tmp_b) in
      check int "distinct base_paths do not share cached offload" 2 !calls;
      check string "trimmed url echoed" "https://example.com/multi-ws"
        (json_a |> member "url" |> to_string);
      let sha_a = json_a |> member "full_text_sha256" |> to_string in
      let sha_b = json_b |> member "full_text_sha256" |> to_string in
      check string "content hash matches across workspaces" sha_a sha_b;
      let check_blob_in label base sha =
        let store = Tool_blob_store.create ~base_path:base in
        match Tool_blob_store.fetch store ~sha256:(digest_named sha) with
        | Ok (Some bytes) -> check string label body bytes
        | Ok None -> Alcotest.fail (label ^ ": blob absent")
        | Error err -> Alcotest.fail (Tool_blob_store.fetch_error_to_string err)
      in
      check_blob_in "blob stored in workspace A" tmp_a sha_a;
      check_blob_in "blob stored in workspace B" tmp_b sha_b)

let () =
  (* One runtime owns every request and the pooled extraction switch for the
     whole test execution, including explicit retries after upstream failures. *)
  Eio_main.run @@ fun env ->
  run "tool_misc_web_fetch"
    [
      ( "fetch",
        [
          test_case "html metadata and article extraction" `Quick
            test_html_metadata_and_article_extraction;
          test_case "plain text preserves angle brackets" `Quick
            test_plain_text_preserves_angle_brackets;
          test_case "a page reads as it is shown" `Quick
            test_a_page_reads_as_it_is_shown;
          test_case "a link that cannot be read is words" `Quick
            test_a_link_that_cannot_be_read_is_words;
          test_case "a citation is not permission to fetch" `Quick
            test_a_citation_does_not_authorize_a_request;
          test_case "a page names its source before publication" `Quick
            test_a_prepared_page_names_the_source_before_publication;
          test_case "code is read as its page shows it" `Quick
            test_code_is_read_as_its_page_shows_it;
          test_case "a source file keeps its lines" `Quick
            test_a_source_file_keeps_its_lines;
          test_case "extraction matches on the pool" `Quick
            (test_extraction_matches_on_the_pool ~env);
          test_case "a link to another page has its whole address" `Quick
            test_a_link_to_another_page_has_its_whole_address;
          test_case "a page is read in its own encoding" `Quick
            test_a_page_is_read_in_its_own_encoding;
          test_case "a page in an encoding that is not read is refused" `Quick
            test_a_page_in_an_encoding_that_is_not_read_is_refused;
          test_case "own addresses unread class" `Quick
            test_own_addresses_unread_is_runtime_failure;
          test_case "invalid redirect class" `Quick
            test_invalid_redirect_is_workflow_rejection;
          test_case "a page without text" `Quick
            test_a_page_without_text_is_workflow_rejection;
          test_case "truncation offloads full text" `Quick
            test_truncation_offloads_full_text;
          test_case "url trim and workspace base_path isolation" `Quick
            test_handle_trims_url_and_isolates_workspace_base_path;
          test_case "truncation preserves utf8 boundaries" `Quick
            test_truncation_preserves_utf8_boundaries;
          test_case "maxChars counts characters" `Quick
            test_max_chars_counts_characters;
          test_case "a page is cut to what its reader is sent" `Quick
            test_a_page_is_cut_to_what_its_reader_is_sent;
          test_case "a search is cut to what its reader is sent" `Quick
            test_a_search_is_cut_to_what_its_reader_is_sent;
          test_case "truncation outline maps headings" `Quick
            test_truncation_outline_maps_headings;
          test_case "a url with a space or a line break is the caller's error" `Quick
            test_a_url_with_a_space_or_a_line_break_is_the_callers_error;
          test_case "destination boundary" `Quick test_destination_boundary;
          test_case "name resolving to loopback is refused" `Quick
            (test_name_resolving_to_loopback_is_refused ~env);
          test_case "upstream authentication response" `Quick
            (fun () -> test_upstream_http_failure 401);
          test_case "upstream permission response" `Quick
            (fun () -> test_upstream_http_failure 403);
          test_case "upstream hidden or missing resource" `Quick
            (fun () -> test_upstream_http_failure 404);
          test_case "upstream gone resource" `Quick
            (fun () -> test_upstream_http_failure 410);
          test_case "upstream quota response" `Quick
            (fun () -> test_upstream_http_failure 429);
          test_case "upstream service failure" `Quick
            (fun () -> test_upstream_http_failure 503);
        ] );
    ]
