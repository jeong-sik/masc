(* The shared-link view adds the artifact foundation stylesheet the Dashboard
   uses in its previews, and changes nothing else in the stored document. *)

module F = Server_artifact_foundation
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
      ".masc-callout {" ];
  Alcotest.(check bool) "the CSS cannot close the style element early" false
    (has "</style" (String.lowercase_ascii css));
  let head =
    match M.first_element_named "head" (M.parse_html (F.inject source)) with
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

let test_opt_out_is_unchanged () =
  let source = "<!DOCTYPE html><html data-masc-foundation=\" OFF \"><body>x</body></html>" in
  Alcotest.(check string) "off is served as stored" source (F.inject source)

let test_insertion_point () =
  let bom = "\xEF\xBB\xBF" in
  let cases =
    [ ("byte-order mark, comment, lowercase doctype",
       bom ^ " <!-- a -- b --> <!doctype html>",
       "<main>x</main>");
      ("abrupt comment then doctype", "<!--><!DOCTYPE html SYSTEM \"about:legacy-compat\">", "<p>x</p>");
      ("bogus comment then doctype", "<?xml version=\"1.0\"?>\n<!DOCTYPE html>", "<p>x</p>");
      ("no doctype", "\n<!-- lead -->\n", "<html><body>x</body></html>");
      ("fragment", "", "<section class=\"masc-section\">x</section>") ]
  in
  List.iter
    (fun (label, prefix, rest) ->
      ignore (check_spliced ~label ~at:(String.length prefix) (prefix ^ rest)))
    cases

let () =
  Alcotest.run "server_artifact_foundation"
    [ ( "inject",
        [ Alcotest.test_case "themed document" `Quick test_themed_document;
          Alcotest.test_case "plain document" `Quick test_plain_document;
          Alcotest.test_case "opt-out" `Quick test_opt_out_is_unchanged;
          Alcotest.test_case "insertion point" `Quick test_insertion_point ] ) ]
