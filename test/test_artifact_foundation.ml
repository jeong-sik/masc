(* The shared-link view adds the artifact foundation stylesheet the Dashboard
   uses in its previews, and changes nothing else in the stored document. *)

module F = Artifact_foundation
module M = Markup_document

let open_tag = "<style data-masc-artifact-foundation=\"v1\">"

let split_injected html =
  match String_util.find_substring html open_tag with
  | None -> Alcotest.failf "no foundation style in %S" (String.sub html 0 (min 200 (String.length html)))
  | Some start ->
    let close = "</style>" in
    let css_start = start + String.length open_tag in
    (match String_util.find_substring ~pos:css_start html close with
     | None -> Alcotest.fail "foundation style is not closed"
     | Some stop ->
       let after = stop + String.length close in
       ( String.sub html 0 start,
         String.sub html css_start (stop - css_start),
         String.sub html after (String.length html - after) ))

let has text html = String_util.contains_substring html text

let check_spliced ~label ~at source =
  let before, css, after = split_injected (F.inject source) in
  Alcotest.(check string) (label ^ ": bytes before the style") (String.sub source 0 at) before;
  Alcotest.(check string) (label ^ ": bytes after the style")
    (String.sub source at (String.length source - at)) after;
  css

let test_themed_document () =
  let source =
    "<!DOCTYPE html>\n<html lang=\"ko\" data-masc-foundation=\"on\"><head><title>t</title></head>\
     <body><svg viewBox=\"0 0 10 10\"><path d=\"M0 0\"/></svg></body></html>"
  in
  let css = check_spliced ~label:"themed" ~at:(String.length "<!DOCTYPE html>") source in
  List.iter
    (fun text -> Alcotest.(check bool) ("themed has " ^ text) true (has text css))
    [ "@layer masc-fallback, masc-foundation;";
      "color-scheme: light;";
      "@media (prefers-color-scheme: dark)";
      "color-scheme: dark;";
      "--bg-0: oklch(0.968 0.007 75);";
      "--bg-0: oklch(0.180 0.020 253);";
      "--sp-3: 12px;";
      ":where(body) {";
      ".masc-callout {";
      ".masc-course {";
      ".masc-story {" ];
  Alcotest.(check bool) "the CSS cannot close the style element early" false
    (has "</style" (String.lowercase_ascii css));
  let head =
    match M.first_element_named "head" (M.parse_html ~context:Document (F.inject source)) with
    | Some (M.Element { children; _ }) -> children
    | Some (M.Text _) | None -> Alcotest.fail "no head"
  in
  match List.filter (function M.Element _ -> true | M.Text _ -> false) head with
  | first :: _ ->
    Alcotest.(check (option string)) "the parser puts the style first in head" (Some "v1")
      (M.attribute "data-masc-artifact-foundation" first)
  | [] -> Alcotest.fail "empty head"

let test_plain_document () =
  let source = "<!doctype html><html lang=\"ko\"><body><p style=\"color:#333\">x</p></body></html>" in
  let css = check_spliced ~label:"plain" ~at:(String.length "<!doctype html>") source in
  Alcotest.(check bool) "plain keeps the primitives" true (has ".masc-callout {" css);
  Alcotest.(check bool) "plain sets fonts" true (has "font-family: var(--font-sans);" css);
  Alcotest.(check bool) "plain leaves the author's colours" false (has ":where(body) {" css);
  Alcotest.(check bool) "plain sets no colour scheme" false (has "color-scheme" css)

let test_author_colour_fallbacks () =
  let author_css =
    "p { color: var(--focus, #123); background: var(--cta-bg, #eee); }"
  in
  let check_document (attrs, themed) =
    let source =
      "<!doctype html><html " ^ attrs ^ "><head><style>" ^ author_css
      ^ "</style></head><body><p class=\"masc-card\">Document</p></body></html>"
    in
    let served = F.inject source in
    match M.elements_named "style" (M.parse_html ~context:Document served) with
    | [foundation; author] ->
      let css = M.text_content foundation in
      Alcotest.(check string) ("author rules " ^ attrs) author_css (M.text_content author);
      Alcotest.(check bool) ("reader colour scheme " ^ attrs) themed (has "color-scheme: light;" css);
      List.iter
        (fun key ->
          Alcotest.(check bool) ("shared link leaves " ^ key ^ " unset " ^ attrs)
            false (has (key ^ ":") css))
        ["--focus"; "--cta-bg"; "--cta-fg"; "--cta-bg-hover"; "--look-panel"; "--look-shadow"]
    | styles -> Alcotest.failf "expected foundation and author styles, got %d" (List.length styles)
  in
  List.iter check_document
    [ ("", false);
      ("data-masc-surfaces", false);
      ({|data-masc-foundation="on"|}, true);
      ({|data-masc-foundation="theme"|}, true);
      ({|data-masc-foundation="on" data-masc-surfaces|}, true);
      ({|data-masc-foundation="theme" data-masc-surfaces|}, true) ]

let test_opt_out_is_unchanged () =
  List.iter
    (fun source -> Alcotest.(check string) "off is served as stored" source (F.inject source))
    [ "<!DOCTYPE html><html data-masc-foundation=\" OFF \"><body>x</body></html>";
      {|<!doctype html><html data-masc-foundation="off" data-masc-surfaces><body>x</body></html>|};
      "<!DOCTYPE html>\n<!-- note -->\n<html lang=\"ko\" data-masc-foundation=\"off\">x</html>" ]

(* Markup's full parse took 22 s on this 68 KB input; reading only the root
   attribute does not depend on what follows. *)
let misnested = String.concat "" (List.init 4000 (fun _ -> "<b><i><u><p>x</b>"))

let test_misnested_input_is_read_quickly () =
  let source = "<!DOCTYPE html><html data-masc-foundation=\"on\"><body>" ^ misnested in
  let started = Sys.time () in
  let css = check_spliced ~label:"misnested" ~at:(String.length "<!DOCTYPE html>") source in
  Alcotest.(check bool) "themed" true (has "color-scheme: light;" css);
  Alcotest.(check bool) "under one second of CPU" true (Sys.time () -. started < 1.0)

let test_insertion_point () =
  let bom = "\xEF\xBB\xBF" in
  let cases =
    [ ("byte-order mark, comment, lowercase doctype",
       bom ^ " <!-- a -- b --> <!doctype html>",
       "<main>x</main>");
      ("abrupt comment then doctype", "<!--><!DOCTYPE html SYSTEM \"about:legacy-compat\">", "<p>x</p>");
      ("bogus comment then doctype", "<?xml version=\"1.0\"?>\n<!DOCTYPE html>", "<p>x</p>");
      ("other bogus comments then doctype", "<!foo><![CDATA[x]]></!x></><!DOCTYPE html>", "<p>x</p>");
      ("an end tag is content", "", "</p><p>x</p>");
      ("no doctype", "\n<!-- lead -->\n", "<html><body>x</body></html>");
      ("fragment", "", "<section class=\"masc-section\">x</section>") ]
  in
  List.iter
    (fun (label, prefix, rest) ->
      ignore (check_spliced ~label ~at:(String.length prefix) (prefix ^ rest)))
    cases

let test_which_pages_may_have_charts () =
  let figure = "<figure data-masc-chart=\"column\"><table><tr><td>1</td></tr></table></figure>" in
  List.iter
    (fun (label, expected, html) ->
      Alcotest.(check bool) label expected (F.may_have_charts html))
    [ ("a chart in a themed page", true, "<html data-masc-foundation=\"on\"><body>" ^ figure);
      ("a chart in a plain page", true, "<section><div>" ^ figure ^ "</div></section>");
      ("an attribute in capitals", true, "<FIGURE DATA-MASC-CHART=bar></FIGURE>");
      ("a page that takes no foundation", false, "<html data-masc-foundation=\"off\"><body>" ^ figure);
      ("a figure with a picture", false, "<figure><img src=\"data:,\"></figure>") ];
  let started = Sys.time () in
  Alcotest.(check bool) "a misnested page" true (F.may_have_charts (misnested ^ figure));
  Alcotest.(check bool) "under one second of CPU" true (Sys.time () -. started < 1.0)

let test_html_contexts () =
  let source = {|<b>Bold</b><a href="https://example.com/">Link</a><table><tr><td>Cell</td></tr></table>|} in
  let fragment = M.parse_html_text ~context:Body_fragment source in
  let document = M.parse_html_text ~context:Document source in
  let top_level names =
    List.filter_map (function M.Element { name; _ } -> Some name | M.Text _ -> None) names in
  Alcotest.(check (list string)) "fragment roots" [ "b"; "a"; "table" ] (top_level fragment);
  Alcotest.(check (list string)) "document root" [ "html" ] (top_level document);
  List.iter (fun nodes ->
    let element name = M.first_element_named name nodes |> Option.get in
    Alcotest.(check string) "bold" "Bold" (M.text_content (element "b"));
    Alcotest.(check (option string)) "link" (Some "https://example.com/")
      (M.attribute "href" (element "a"));
    Alcotest.(check string) "cell" "Cell" (M.text_content (element "td")))
    [ fragment; document ]

let () =
  Alcotest.run "artifact_foundation"
    [ ("html parsing", [ Alcotest.test_case "document and body fragment" `Quick test_html_contexts ]);
      ( "inject",
        [ Alcotest.test_case "themed document" `Quick test_themed_document;
          Alcotest.test_case "plain document" `Quick test_plain_document;
          Alcotest.test_case "author colour fallbacks" `Quick test_author_colour_fallbacks;
          Alcotest.test_case "opt-out" `Quick test_opt_out_is_unchanged;
          Alcotest.test_case "insertion point" `Quick test_insertion_point;
          Alcotest.test_case "misnested input" `Quick test_misnested_input_is_read_quickly ] );
      ( "charts",
        [ Alcotest.test_case "which pages may have them" `Quick test_which_pages_may_have_charts ] ) ]
