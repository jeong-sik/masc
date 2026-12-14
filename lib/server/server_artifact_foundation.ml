let style_attribute = "data-masc-artifact-foundation"
let style_version = "v1"

type mode =
  | Off
  | Themed
  | Plain

let mode_of_root_attribute = function
  | None -> Plain
  | Some raw ->
    (match String.lowercase_ascii (String.trim raw) with
     | "off" -> Off
     | "on" | "theme" -> Themed
     | _ -> Plain)

let mode_of_document html =
  Markup_document.parse_html html
  |> Markup_document.first_element_named "html"
  |> Fun.flip Option.bind (Markup_document.attribute "data-masc-foundation")
  |> mode_of_root_attribute

type tokens = {
  shared : (string * string) list;
  dark : (string * string) list;
  light : (string * string) list;
}

(* tokens.json is compiled in from the Dashboard source; test_published_artifact
   forces both stylesheets, so a malformed file stops the build's tests rather
   than a reader's request. *)
let tokens =
  lazy
    (let json = Yojson.Safe.from_string Artifact_foundation_source.tokens_json in
     let group name =
       Yojson.Safe.Util.(
         member name json |> to_assoc
         |> List.map (fun (key, value) -> (key, to_string value)))
     in
     { shared = group "shared"; dark = group "dark"; light = group "light" })

let declarations ~indent pairs =
  pairs
  |> List.map (fun (key, value) -> indent ^ key ^ ": " ^ value ^ ";")
  |> String.concat "\n"

let indent_css css =
  String.trim css
  |> String.split_on_char '\n'
  |> List.map (fun line -> if String.equal line "" then line else "  " ^ line)
  |> String.concat "\n"

let layered body =
  String.concat "\n"
    ([ "@layer masc-fallback, masc-foundation;"; ""; "@layer masc-foundation {" ]
     @ body
     @ [ ""; indent_css Artifact_foundation_source.component_css; "}" ])

(* The Dashboard bridges its own light or dark theme; a shared link has none, so
   the reader's colour scheme picks the token set. *)
let themed_stylesheet =
  lazy
    (let t = Lazy.force tokens in
     layered
       [ "  :root {";
         "    color-scheme: light;";
         declarations ~indent:"    " (t.light @ t.shared);
         "  }";
         "";
         "  @media (prefers-color-scheme: dark) {";
         "    :root {";
         "      color-scheme: dark;";
         declarations ~indent:"      " t.dark;
         "    }";
         "  }";
         "";
         indent_css Artifact_foundation_source.element_css ])

let plain_stylesheet =
  lazy
    (let t = Lazy.force tokens in
     layered
       [ "  :root {";
         declarations ~indent:"    " (t.light @ t.shared);
         "  }";
         "";
         indent_css Artifact_foundation_source.font_css ])

let stylesheet = function
  | Off -> None
  | Themed -> Some (Lazy.force themed_stylesheet)
  | Plain -> Some (Lazy.force plain_stylesheet)

(* The offset after the doctype, or before the first other token when there is
   none, past a byte-order mark and any leading whitespace, comments and bogus
   comments. This is how the tokenizer reads the start of a document
   (https://html.spec.whatwg.org/#the-initial-insertion-mode). Inserting before
   the doctype would put the page in quirks mode. Markup_document finds the
   doctype too, but writing its tree back out lowercases SVG attributes such as
   viewBox, so the document is spliced instead. *)
let insertion_offset html =
  let len = String.length html in
  let at i prefix =
    let n = String.length prefix in
    i + n <= len && String.equal (String.sub html i n) prefix
  in
  let at_ci i prefix =
    let n = String.length prefix in
    i + n <= len && String.equal (String.lowercase_ascii (String.sub html i n)) prefix
  in
  let after_gt i =
    match String.index_from_opt html (min i len) '>' with
    | Some j -> j + 1
    | None -> len
  in
  (* [i] is just past "<!--". "<!-->" and "<!--->" close at once. *)
  let comment_end i =
    if at i ">" then i + 1
    else if at i "->" then i + 2
    else
      let rec close j =
        if j >= len then len
        else if at j "-->" then j + 3
        else if at j "--!>" then j + 4
        else close (j + 1)
      in
      close i
  in
  let rec scan i =
    if i >= len then len
    else
      match html.[i] with
      | ' ' | '\t' | '\n' | '\012' | '\r' -> scan (i + 1)
      | '<' when at i "<!--" -> scan (comment_end (i + 4))
      | '<' when at_ci i "<!doctype" -> after_gt (i + 9)
      | '<' when at i "<?" -> scan (after_gt (i + 2))
      | _ -> i
  in
  scan (if at 0 "\xEF\xBB\xBF" then 3 else 0)

let inject html =
  match stylesheet (mode_of_document html) with
  | None -> html
  | Some css ->
    let at = insertion_offset html in
    String.concat ""
      [ String.sub html 0 at;
        "<style " ^ style_attribute ^ "=\"" ^ style_version ^ "\">";
        css;
        "</style>";
        String.sub html at (String.length html - at) ]
