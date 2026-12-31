(* What of a page goes with a script to whoever judges it. *)

module Address = Radio_outside.Address
module Source = Radio_outside.Source

let answer ?content_type body =
  let headers = match content_type with
    | None -> []
    | Some kind -> [ "content-type", kind ] in
  Source.of_reply { Address.address = "https://news.example.org/bus"; reply = { status = 200; headers; body } }

let text = Alcotest.(result string string)
let read ?content_type body = Result.map (fun (page : Page_text.page) -> page.text) (answer ?content_type body)

let test_an_article () =
  let page =
    {|<html><head><title>Transit news</title></head><body><nav>Sport Weather</nav>
<article><h1>Night bus</h1><p>The last bus leaves at eight on weekdays.</p>
<table><tr><td>Sunday</td><td>no service</td></tr></table></article><footer>Subscribe</footer></body></html>|} in
  Alcotest.check text "what it says, line by line"
    (Ok "# Night bus\nThe last bus leaves at eight on weekdays.\n| Sunday | no service")
    (read ~content_type:"text/html; charset=utf-8" page);
  Alcotest.(check (result (option string) reject)) "and its title" (Ok (Some "Transit news"))
    (Result.map (fun (page : Page_text.page) -> page.title) (answer page))

(* An older Korean page. Read as UTF-8 it would hold no Korean at all. *)
let test_an_older_page () =
  Alcotest.check text "in its own encoding" (Ok "\u{BC84}\u{C2A4}")
    (read ~content_type:"text/html; charset=EUC-KR" "<p>\xb9\xf6\xbd\xba</p>")

let refused label ?content_type body =
  Alcotest.(check bool) label true (Result.is_error (read ?content_type body))

(* Nobody can confirm a fact in a page without words. *)
let test_no_text () =
  refused "a page that a script fills in" {|<html><body><div id="app"></div><script>draw()</script></body></html>|};
  refused "a page with a hard space" "<html><body>&nbsp;</body></html>";
  refused "a document that is not a page" ~content_type:"application/pdf" "%PDF-1.7";
  refused "Korean bytes that say nothing of their encoding" ~content_type:"text/plain" "\xb9\xf6\xbd\xba";
  refused "an encoding that nobody here reads" ~content_type:"text/html; charset=iso-2022-jp" "<p>\x1b$B</p>"

let () =
  let case name act = Alcotest.test_case name `Quick act in
  Alcotest.run "radio outside source"
    [ ( "the source of a script",
        [ case "an article" test_an_article;
          case "an older page" test_an_older_page;
          case "nothing to compare with" test_no_text ] ) ]
