type mode =
  | Markdown
  | Text

type source =
  | Article
  | Main
  | Body
  | Document
  | Raw_text

let source_to_string = function
  | Article -> "article"
  | Main -> "main"
  | Body -> "body"
  | Document -> "document"
  | Raw_text -> "raw_text"

type kind =
  | Html
  | Plain_text
  | Json_text
  | Xml_text

let kind_to_string = function
  | Html -> "html"
  | Plain_text -> "text"
  | Json_text -> "json"
  | Xml_text -> "xml"

let mode_to_string = function
  | Markdown -> "markdown"
  | Text -> "text"

let mode_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "" | "markdown" | "md" -> Some Markdown
  | "text" | "plain" | "plain_text" -> Some Text
  | _ -> None

let title_of document =
  Markup_document.first_element_named "title" document
  |> Option.map Markup_document.text_content
  |> String_util.option_trim

let meta_content nodes attribute value =
  Markup_document.elements_named "meta" nodes
  |> List.find_map (fun node ->
         match
           Markup_document.attribute attribute node,
           Markup_document.attribute "content" node
         with
         | Some actual, Some content
           when String.equal
                  (String.lowercase_ascii (String.trim actual))
                  value ->
           String_util.trim_nonempty content
         | _ -> None)

let description_of document =
  match meta_content document "property" "og:description" with
  | Some _ as description -> description
  | None -> meta_content document "name" "description"

let valid_url url =
  match
    Option.bind (Url_text.read (String.trim url)) Uri.scheme
    |> Option.map String.lowercase_ascii
  with
  | Some ("http" | "https") -> true
  | Some _ | None -> false

let longest_nonempty nodes =
  List.fold_left
    (fun best node ->
      let candidate = Markup_document.text_content node |> String.trim in
      if String.equal candidate "" then best
      else
        match best with
        | None -> Some (node, String.length candidate)
        | Some (_, current_length) ->
          if String.length candidate > current_length
          then Some (node, String.length candidate)
          else best)
    None
    nodes

let ignored_elements =
  [ "script"; "style"; "noscript"; "svg"; "canvas"; "template"; "iframe"
  ; "nav"; "footer"; "aside"; "form"
  ]

let rec prune_node = function
  | Markup_document.Text _ as node -> Some node
  | Markup_document.Element element ->
    if List.mem element.name ignored_elements then None
    else
      Some
        (Markup_document.Element
           { element with children = List.filter_map prune_node element.children })

let select_readable_nodes document =
  let selected, source =
    match longest_nonempty (Markup_document.elements_named "article" document) with
    | Some (article, _) -> [ article ], Article
    | None ->
      (match longest_nonempty (Markup_document.elements_named "main" document) with
       | Some (main, _) -> [ main ], Main
       | None ->
         (match Markup_document.first_element_named "body" document with
          | Some body -> [ body ], Body
          | None -> document, Document))
  in
  List.filter_map prune_node selected, source

(* One line of what a page says. Its marks -- the [#] of a heading, the fence of
   a block of code -- are written last ({!written}), so a heading or a link that
   holds one reads as words. *)
type line =
  | Prose of string
  | Heading of { level : int; title : string }
  | Row of string
  | Code of string

(* A page read so far, newest first. [mark] waits for the words it stands
   before, because a list item often keeps its text in a [p]. *)
type reading =
  { lines : line list
  ; mark : string
  ; words : string list
  }

let nothing_read = { lines = []; mark = ""; words = [] }
let add_words words reading = { reading with words = words :: reading.words }

(* A line break inside words is one space, as in HTML: only the elements of a
   page end its lines. *)
let end_line reading =
  match String.concat "" (List.rev reading.words) |> String_util.collapse_whitespace with
  | "" -> { reading with words = [] }
  | words -> { nothing_read with lines = Prose (reading.mark ^ words) :: reading.lines }

let add_line line reading = { nothing_read with lines = line :: (end_line reading).lines }

(* In a block of code the words are what was written there. *)
let end_code reading =
  let code = String.concat "" (List.rev reading.words) in
  if String_util.is_blank code then { reading with words = [] }
  else { nothing_read with lines = Code code :: reading.lines }

let start_code_line reading =
  match reading.words with
  | [] -> reading
  | newest :: _ when String.ends_with ~suffix:"\n" newest -> reading
  | _ :: _ -> add_words "\n" reading

let shortest_fence = 3

(* The fence is longer than any run of backticks inside, as CommonMark asks. It
   is a line of its own, so the blank lines next to it say nothing. *)
let fenced code =
  let _, longest_run =
    String.fold_left
      (fun (run, longest) byte ->
         let run = if Char.equal byte '`' then run + 1 else 0 in
         run, max longest run)
      (0, 0)
      code
  in
  let fence = String.make (max shortest_fence (longest_run + 1)) '`' in
  let lines =
    code
    |> String.drop_first_while (Char.equal '\n')
    |> String.drop_last_while Char.Ascii.is_white
  in
  String.concat "\n" [ fence; lines; fence ]

let written = function
  | Prose text | Row text -> text
  | Heading { level; title } -> String.make level '#' ^ " " ^ title
  | Code code -> fenced code

let words_of_line = function
  | Prose text | Row text -> text
  | Heading { level = _; title } -> title
  | Code code -> String_util.collapse_whitespace code

let lines_read reading = List.rev (end_line reading).lines
let on_one_line reading = String.concat " " (List.map words_of_line (lines_read reading))

(* What a cell says, when it adds no more than one line of prose. *)
let cell_prose ~before ~after =
  match after.lines with
  | lines when lines == before.lines -> Some ""
  | Prose text :: earlier when earlier == before.lines -> Some text
  | [] | (Prose _ | Heading _ | Row _ | Code _) :: _ -> None

(* What an element does to the lines of a page. *)
type element_kind =
  | Inline
  | Line_break
  | Link
  | Block
  | Heading_block of int
  | List_item
  | Table_row
  | Preformatted

let kind_of_element = function
  | "br" -> Line_break
  | "a" -> Link
  | "h1" -> Heading_block 1
  | "h2" -> Heading_block 2
  | "h3" -> Heading_block 3
  | "h4" -> Heading_block 4
  | "h5" -> Heading_block 5
  | "h6" -> Heading_block 6
  | "li" -> List_item
  | "tr" -> Table_row
  | "listing" | "plaintext" | "pre" | "textarea" -> Preformatted
  | "address" | "article" | "blockquote" | "body" | "caption" | "center" | "dd" | "details"
  | "dialog" | "div" | "dl" | "dt" | "fieldset" | "figcaption" | "figure" | "header" | "hgroup"
  | "hr" | "legend" | "main" | "menu" | "ol" | "optgroup" | "option" | "p" | "search" | "section"
  | "summary" | "table" | "tbody" | "td" | "tfoot" | "th" | "thead" | "ul" -> Block
  | _ -> Inline

(* The parser has decoded the text of a node already. Reading it as HTML once
   more would drop the [<int>] of a heading [List<int>]. *)
let rec read mode reading = function
  | Markup_document.Text text -> add_words text reading
  | Markup_document.Element { name; attributes; children; _ } ->
    let inside reading = List.fold_left (read mode) reading children in
    let block reading = end_line (inside (end_line reading)) in
    (match mode, kind_of_element name with
     | (Markdown | Text), Inline | Text, Link -> inside reading
     | (Markdown | Text), Line_break -> end_line reading
     | (Markdown | Text), Block
     | Text, (Heading_block _ | List_item | Table_row | Preformatted) -> block reading
     | Markdown, Link ->
       (match List.assoc_opt ("", "href") attributes with
        | Some href when valid_url href ->
          (match on_one_line (List.fold_left (read Text) nothing_read children) with
           | "" -> add_words " " reading
           | label -> add_words (Printf.sprintf "[%s](%s)" label href) reading)
        | Some _ | None -> inside reading)
     | Markdown, Heading_block level ->
       (match on_one_line (inside nothing_read) with
        | "" -> end_line reading
        | title -> add_line (Heading { level; title }) reading)
     | Markdown, List_item -> { (block { (end_line reading) with mark = "- " }) with mark = "" }
     | Markdown, Table_row -> read_row { (end_line reading) with mark = "" } children
     | Markdown, Preformatted -> end_code (List.fold_left read_code (end_line reading) children))

(* A block element in code starts a line, as it does on the page. A heading
   there is a heading: an RFC keeps its section titles in a [pre]. *)
and read_code reading = function
  | Markup_document.Text text -> add_words text reading
  | Markup_document.Element { name; children; _ } as node ->
    let inside reading = List.fold_left read_code reading children in
    (match kind_of_element name with
     | Inline | Link -> inside reading
     | Line_break -> add_words "\n" reading
     | Heading_block _ -> read Markdown (end_code reading) node
     | Block | List_item | Table_row | Preformatted ->
       start_code_line (inside (start_code_line reading)))

(* A row whose cells say no more than a line each is one line. Any other row
   lays out the page, and what its cells say follows in order. *)
and read_row before children =
  let is_cell = function
    | Markup_document.Text text -> not (String_util.is_blank text)
    | Markup_document.Element _ -> true
  in
  let read_cell before cell =
    let after = end_line (read Markdown before cell) in
    after, cell_prose ~before ~after
  in
  let after, cells = List.fold_left_map read_cell before (List.filter is_cell children) in
  if List.exists Option.is_none cells then after
  else
    match List.filter_map Fun.id cells with
    | cells when List.for_all (String.equal "") cells -> before
    | cells ->
      let after_bar = function "" -> "|" | cell -> "| " ^ cell in
      add_line (Row (String.concat " " (List.map after_bar cells))) before

(* [Uri.of_string] raises on a host that starts with more digits than an [int]
   holds. *)
let resolve_link ~base href =
  match Uri.of_string (String.trim href) with
  | link -> Some (Uri.resolve "" base link)
  | exception Failure _ -> None

(* [Uri.to_string] writes a query in its own way, [;] as [%3B], and a server
   that splits its queries at [;] then does not know the page: on a gitweb site
   that is nearly every link. So a query stays as the page writes it, but for
   the bytes that no address can hold. *)
let address_text address =
  let after mark ~component = function
    | None -> ""
    | Some text -> mark ^ Uri.pct_encode ~component text
  in
  String.concat ""
    [ Uri.to_string (Uri.with_fragment (Uri.with_query address []) None)
    ; after "?" ~component:(`Custom (`Query, "%&;+", "")) (Uri.verbatim_query address)
    ; after "#" ~component:`Fragment (Uri.fragment address)
    ]

(* A page writes most of its links from its own address. Whoever reads the text
   here asks for the next page by its whole address, so a link to another page
   gets one. *)
let whole_address ~page ~base href =
  let same_page address =
    Uri.equal (Uri.with_fragment address None) (Uri.with_fragment page None)
  in
  match resolve_link ~base href with
  | Some address when not (valid_url href || same_page address) -> address_text address
  | Some _ | None -> href

let rec with_whole_addresses ~page ~base = function
  | Markup_document.Text _ as text -> text
  | Markup_document.Element element ->
    let attribute = function
      | (("", "href") as name), href when String.equal element.name "a" ->
        name, whole_address ~page ~base href
      | attribute -> attribute
    in
    Markup_document.Element
      { element with
        attributes = List.map attribute element.attributes
      ; children = List.map (with_whole_addresses ~page ~base) element.children
      }

(* The links of a page start from its own address, unless its first
   [<base href>] names another. *)
let link_base ~page document =
  let base =
    Markup_document.elements_named "base" document
    |> List.find_map (Markup_document.attribute "href")
  in
  Option.value (Option.bind base (resolve_link ~base:page)) ~default:page

let render mode nodes =
  let reading = List.fold_left (read mode) nothing_read nodes in
  match mode with
  | Markdown -> String.concat "\n" (List.map written (lines_read reading))
  | Text -> on_one_line reading

let content_type_base raw =
  match String.split_on_char ';' raw with
  | base :: _ -> String.lowercase_ascii (String.trim base)
  | [] -> String.lowercase_ascii (String.trim raw)

let kind_of_content_type = function
  | None -> Ok Html
  | Some raw ->
      let base = content_type_base raw in
      if String.equal base "" then Ok Html
      else if String.equal base "text/html"
              || String.equal base "application/xhtml+xml"
              || String.ends_with ~suffix:"+html" base
      then Ok Html
      else if String.equal base "text/plain"
              || String.equal base "text/markdown"
              || String.equal base "text/csv"
      then Ok Plain_text
      else if String.equal base "application/json"
              || String.ends_with ~suffix:"+json" base
      then Ok Json_text
      else if String.equal base "text/xml"
              || String.equal base "application/xml"
              || String.ends_with ~suffix:"+xml" base
      then Ok Xml_text
      else if String.starts_with ~prefix:"text/" base then Ok Plain_text
      else Error raw

(* What a fetched body says. *)
type page =
  { title : string option
  ; description : string option
  ; text : string
  ; source : source
  }

let read_html ~mode ~url text =
  let document = Markup_document.parse_html_text ~context:Document text in
  let readable, source = select_readable_nodes document in
  let page = Uri.of_string url in
  let base = link_base ~page document in
  { title = title_of document
  ; description = description_of document
  ; text = render mode (List.map (with_whole_addresses ~page ~base) readable)
  ; source
  }

(* Indentation and blank lines are part of a source file. Only its line ends are
   made alike. *)
let read_source text =
  let text =
    String_util.replace_substring ~needle:"\r\n" ~by:"\n" text
    |> String.drop_last_while Char.Ascii.is_white
  in
  { title = None; description = None; text; source = Raw_text }

let of_body ~mode ~kind ~content_type ~url body =
  match kind with
  | Html ->
    Page_encoding.read_markup ~content_type body |> Result.map (read_html ~mode ~url)
  | Xml_text -> Page_encoding.read_markup ~content_type body |> Result.map read_source
  | Plain_text | Json_text ->
    Page_encoding.read_text ~content_type body |> Result.map read_source
