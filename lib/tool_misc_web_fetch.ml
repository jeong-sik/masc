open Tool_args
module Http_url = Tool_local_runtime_http.Http_url

module Defaults = Tool_defaults.Masc_web_fetch

let default_timeout_sec = Defaults.timeout.default
let default_max_chars = Defaults.maxChars.default
let max_chars_cap = 100_000
let max_response_bytes = 2_000_000
let max_redirects = 3

type extract_mode =
  | Markdown
  | Text

type extraction_source =
  | Article
  | Main
  | Body
  | Document
  | Raw_text

let extraction_source_to_string = function
  | Article -> "article"
  | Main -> "main"
  | Body -> "body"
  | Document -> "document"
  | Raw_text -> "raw_text"

type content_kind =
  | Html
  | Plain_text
  | Json_text
  | Xml_text

let content_kind_to_string = function
  | Html -> "html"
  | Plain_text -> "text"
  | Json_text -> "json"
  | Xml_text -> "xml"

let extract_mode_to_string = function
  | Markdown -> "markdown"
  | Text -> "text"

let extract_mode_of_string raw =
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

(* See the interface. *)
let valid_url url =
  match
    Option.bind (Url_text.read (String.trim url)) Uri.scheme
    |> Option.map String.lowercase_ascii
  with
  | Some ("http" | "https") -> true
  | Some _ | None -> false

(* See the interface. *)
type rejection =
  | Rejected of string
  | Address_unjudged

(* Boundary: web content decides what gets fetched next, so a request
   must not reach the loopback surface (MASC's own API included), the
   private network, link-local metadata addresses, or any other range
   {!Outbound_address} refuses. The literal check here refuses IP
   literals and the RFC 6761 localhost names before any network round
   trip. A DNS name is admitted by the addresses it resolves to when it
   is fetched, and curl is pinned to exactly those addresses
   ({!pinned_resolution}). Both apply to the initial URL and to every
   redirect hop. *)
let blocked_ip ip =
  match Public_address.ip_refusal ip with
  | None -> None
  | Some Public_address.Own_addresses_unread -> Some Address_unjudged
  | Some
      Public_address.(
        ( Loopback | Unspecified | Private_network | Shared_address_space
        | Link_local | Multicast | Reserved | This_computer | Attached_network ) as
        refusal) ->
      Some (Rejected (Public_address.refusal_to_string refusal))

(* A host is fetchable as a canonical IP literal or as a DNS name, and
   nothing in between. curl also accepts what inet_aton does — a decimal,
   octal, or hex number in one to four dotted parts (2130706433,
   0x7f000001, 127.1, 0177.0.0.1, 0) — and connects to an address the
   literal check above never saw, because [Ipaddr.of_string] rejects those
   spellings and this function used to read the rejection as "a hostname".
   Such spellings are refused as written rather than reparsed: a DNS name
   never ends in an all-digit label (RFC 1123 §2.1) and never contains a
   [0x] label, so the refusal costs no real host. A trailing dot names the
   same host to DNS and is stripped before the localhost check; userinfo is
   refused because curl would send it as credentials the model chose.

   Two more shapes make the examined host differ from the host curl would
   connect to, and are refused for that reason alone. [Uri] stops reading
   the authority at a byte a reg-name cannot hold (backslash, caret, pipe,
   quote, backquote, less-than) and hands the rest to the path, so
   [http://example.com\@127.0.0.1/] has host [example.com] here and host
   [127.0.0.1] for curl: a host followed by a path that does not start with
   [/] is refused. And curl built with libidn2 maps a non-ASCII host through
   UTS46 — a fullwidth [ｔ] in [localhosｔ] becomes [localhost] — so a host
   with any byte outside [A-Za-z0-9.:-] is refused; punycode names remain
   fetchable as written.

   The host and the port read here must also be the ones in the text
   ({!Url_text.read_as_written}): curl is given the text, and the pin is made
   of what was read. *)
let host_bytes_are_ascii_name host =
  String.for_all
    (function
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | ':' | '-' -> true
      | _ -> false)
    host
let all_digits label =
  String.length label > 0
  && String.for_all (function '0' .. '9' -> true | _ -> false) label

let hex_label label =
  String.length label > 2
  && String.starts_with ~prefix:"0x" label
  && String.for_all
       (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
       (String.sub label 2 (String.length label - 2))

let non_canonical_numeric_host host =
  let labels = String.split_on_char '.' host in
  List.exists hex_label labels
  || (match List.rev labels with last :: _ -> all_digits last | [] -> false)

let strip_trailing_dot host =
  let n = String.length host in
  if n > 1 && host.[n - 1] = '.' then String.sub host 0 (n - 1) else host

(* A cited source is a name, not permission to connect to its address. *)
let parsed_host { Http_url.uri; host; text } =
  match Uri.userinfo uri with
  | Some _ -> Error "URL userinfo is not fetchable"
  | None ->
      let path = Uri.path uri in
      let lowered = strip_trailing_dot (String.lowercase_ascii host) in
      if not (String.equal path "" || String.starts_with ~prefix:"/" path)
      then Error "URL authority was not fully parsed"
      else if String.equal lowered "." then Error "URL has no host"
      else if not (host_bytes_are_ascii_name lowered) then
        Error "host contains bytes outside [A-Za-z0-9.:-]"
      else if Option.is_none (Url_text.read_as_written text) then
        Error ("the server is not read as it is written: " ^ Url_text.readable_server)
      else Ok lowered

let source_host text =
  Option.bind (Http_url.of_string text) (fun url -> Result.to_option (parsed_host url))

let blocked_destination url =
  match parsed_host url with
  | Error reason -> Some (Rejected reason)
  | Ok host ->
    if String.equal host "localhost" || String.ends_with ~suffix:".localhost" host
    then Some (Rejected "localhost is not fetchable")
    else (
      match Ipaddr.of_string host with
      | Ok ip -> blocked_ip ip
      | Error _ ->
        if non_canonical_numeric_host host then
          Some (Rejected "numeric host is not a canonical IP literal")
        else None (* DNS name; admitted by its resolved addresses *))

(* A URL that passed the literal check above. The call's URL and every
   redirect hop are read here once, and what was read is what is resolved and
   fetched. *)
module Destination : sig
  type t = private Http_url.t

  val of_string : what:string -> string -> (t, rejection) result
end = struct
  type t = Http_url.t

  let of_string ~what text =
    match Http_url.of_string text with
    | None -> Error (Rejected (what ^ " must be a valid http or https URL"))
    | Some url -> (
        match blocked_destination url with
        | Some (Rejected reason) -> Error (Rejected (what ^ " rejected: " ^ reason))
        | Some Address_unjudged -> Error Address_unjudged
        | None -> Ok url)
end

type destination = Destination.t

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

let content_kind_of_content_type = function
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
  ; source : extraction_source
  }

let read_html ~extract_mode ~url text =
  let document = Markup_document.parse_html_text text in
  let readable, source = select_readable_nodes document in
  let page = Uri.of_string url in
  let base = link_base ~page document in
  { title = title_of document
  ; description = description_of document
  ; text = render extract_mode (List.map (with_whole_addresses ~page ~base) readable)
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

(* [Error name] is a page in an encoding that is not read here. *)
let read_page ~extract_mode ~content_kind ~content_type ~url body =
  match content_kind with
  | Html ->
    Page_encoding.read_markup ~content_type body |> Result.map (read_html ~extract_mode ~url)
  | Xml_text -> Page_encoding.read_markup ~content_type body |> Result.map read_source
  | Plain_text | Json_text ->
    Page_encoding.read_text ~content_type body |> Result.map read_source

(* Deterministic truncation, following the head/tail window Hermes uses
   for web extracts: keep the opening three quarters and the closing
   quarter of the budget, cut on line boundaries, and point at the
   offloaded full text instead of shipping it. Same input, same output. *)
let truncation_head_share_num = 3
let truncation_share_den = 4

(* [Env_config_core.base_path] is the guarded public accessor: unset
   becomes the canonical remedy message in the marker, and a #9903
   test-isolation breach surfaces loudly as the offload reason instead
   of writing under the operator's HOME. *)
let web_artifact_index_schema = "masc.web_artifact.v1"

(* One append-only fact line per offload. The index is a
   projection — the content-addressed file stays the truth, so an
   append failure must not turn a successful offload into a failure.
   The same sha256 offloaded again writes another row: an independent
   observation that the URL still had that content, with dedup already
   solved by content addressing at the file layer. *)
let web_artifact_index_append ~dir ~sha256 ~source_url ~title ~bytes
    ~fetched_at_unix =
  let row =
    `Assoc
      (List.concat
         [ [ ("schema", `String web_artifact_index_schema)
           ; ("sha256", `String (Agent_core_sha256.to_hex sha256))
           ; ("source_url", `String source_url)
           ]
         ; (match title with
            | Some title -> [ ("title", `String title) ]
            | None -> [])
         ; [ ("bytes", `Int bytes)
           ; ( "fetched_at"
             , `String (Masc_domain.iso8601_of_unix_seconds fetched_at_unix) )
           ]
         ])
  in
  try Ok (Fs_compat.append_jsonl (Filename.concat dir "index.jsonl") row) with
  | Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
  | Fs_compat.Append_io_error { detail; _ } -> Error detail
  | Sys_error message -> Error message

let artifacts_dirname = Masc_entry.(name Artifacts)

let resolve_base_path = function
  | Some base when String.trim base <> "" -> Ok base
  | Some _ | None ->
    (match Env_config_core.base_path () with
     | exception Env_config_core.Config_error message -> Error message
     | base -> Ok base)

let offload_full_text ?base_path ~source_url ~title ~fetched_at_unix text =
  match resolve_base_path base_path with
  | Error message -> Error message
  | Ok base ->
      let dir =
        List.fold_left
          Filename.concat
          base
          [ Common.masc_dirname; artifacts_dirname; "web-fetch" ]
      in
      (* #28820: the full text lives in the content-addressed
         [Tool_blob_store], so the sha carried by the marker and the index
         is directly the input of [keeper_artifact_read] — a keeper-lane
         reader exists for it. This directory keeps only the discovery
         projection ([index.jsonl]). Filesystem failures become typed
         reasons in the marker; anything else propagates to the tool
         dispatch boundary rather than being flattened into a string
         here. *)
      (try
         let store = Tool_blob_store.create ~base_path:base in
         let artifact =
           Tool_blob_store.put_durable store ~bytes:text ~mime:"text/markdown"
         in
         (* The blob is durable at this point, so an index-side directory or
            append failure must surface as [index_unavailable], never as
            [full_text_unavailable] — the marker would otherwise deny a blob
            that exists. *)
         let index =
           try
             Fs_compat.mkdir_p dir;
             web_artifact_index_append ~dir
               ~sha256:artifact.Tool_output.sha256 ~source_url ~title
               ~bytes:(String.length text) ~fetched_at_unix
           with
           | Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
           | Sys_error message -> Error message
         in
         Ok (artifact.Tool_output.sha256, index)
       with
       | Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
       | Sys_error message -> Error message)

(* A stored text and what a window shows of it. Both parts are the whole text
   until {!cut} makes them shorter. *)
type stored_text =
  { head : string
  ; tail : string
  ; total_chars : int
  ; total_bytes : int
  ; outline : string option
  ; offloaded : (Agent_core_sha256.t * (unit, string) result, string) result
  }

(* The first [chars] characters of [text], back to a line end. *)
let first_lines text ~chars =
  let head_end = String_util.utf8_offset text ~chars in
  let head_stop =
    if head_end = 0 || head_end = String.length text then head_end
    else
      match String.rindex_from_opt text (head_end - 1) '\n' with
      | Some idx when idx > 0 -> idx
      | Some _ | None -> head_end
  in
  String.sub text 0 head_stop

(* The last [chars] characters of [text], on from a line start. *)
let last_lines text ~chars =
  let total_bytes = String.length text in
  let tail_from =
    String_util.utf8_offset text ~chars:(String_util.utf8_length text - chars)
  in
  let tail_start =
    if tail_from = 0 then 0
    else
      match String.index_from_opt text tail_from '\n' with
      | Some idx when idx + 1 < total_bytes -> idx + 1
      | Some _ | None -> tail_from
  in
  String.sub text tail_start (total_bytes - tail_start)

(* The share of the head and of the tail is counted in characters, so a cut that
   finds no line end near it is still between two characters. *)
let cut stored ~max_chars =
  let head_chars = max_chars * truncation_head_share_num / truncation_share_den in
  { stored with
    head = first_lines stored.head ~chars:head_chars
  ; tail = last_lines stored.tail ~chars:(max_chars - head_chars)
  }

let outline_max_entries = 32

(* Byte-offset map of the extraction's markdown ATX headings, in order.
   Offsets index the offloaded artifact, so every entry doubles as a
   read address for keeper_artifact_read(sha256, offset, max_bytes) —
   the keeper picks a section instead of paging blindly. A `#` line inside
   a block of code is not a heading. Collection stops at
   [outline_max_entries] while the total keeps counting, so the marker can
   say how much of the document the map covers. *)
let document_outline text =
  let total = String.length text in
  let line_end offset =
    match String.index_from_opt text offset '\n' with
    | Some idx -> idx
    | None -> total
  in
  (* How many times [mark] opens the line, and what follows it. *)
  let leading mark line =
    let rest = String.drop_first_while (Char.equal mark) line in
    String.length line - String.length rest, rest
  in
  (* [fence] is the length of the fence that opened the block of code the line
     is in, 0 outside one. As in CommonMark, a line closes the block only with
     at least as many backticks and nothing after them: {!fenced} opens with
     more than the code itself has. *)
  let rec walk offset fence collected collected_count heading_total =
    if offset >= total then List.rev collected, heading_total
    else
      let stop = line_end offset in
      let line = String.sub text offset (stop - offset) in
      let heading =
        fence = 0
        &&
        let level, rest = leading '#' line in
        level >= 1 && level <= 6 && String.starts_with ~prefix:" " rest
      in
      let fence =
        let ticks, rest = leading '`' line in
        if fence = 0 then if ticks >= shortest_fence then ticks else 0
        else if ticks >= fence && String_util.is_blank rest then 0
        else fence
      in
      let collected, collected_count =
        if heading && collected_count < outline_max_entries then
          (offset, line) :: collected, collected_count + 1
        else collected, collected_count
      in
      let heading_total = if heading then heading_total + 1 else heading_total in
      walk (stop + 1) fence collected collected_count heading_total
  in
  walk 0 0 [] 0 0

let outline_block text =
  match document_outline text with
  | [], _ -> None
  | entries, heading_total ->
      let header =
        Printf.sprintf
          "[OUTLINE headings=%d shown=%d — byte offsets into full_text for \
           keeper_artifact_read]"
          heading_total (Stdlib.List.length entries)
      in
      let rows =
        List.map (fun (offset, line) -> Printf.sprintf "%d %s" offset line) entries
      in
      Some (String.concat "\n" (header :: rows))

let stored_text ~offloaded text =
  { head = text
  ; tail = text
  ; total_chars = String_util.utf8_length text
  ; total_bytes = String.length text
  ; outline = outline_block text
  ; offloaded
  }

let window_text { head; tail; total_chars; total_bytes; outline; offloaded } =
  (* The limit is in characters, but keeper_artifact_read pages by byte: what
     is left out stands between these two byte counts. *)
  let counts =
    Printf.sprintf
      "total_chars=%d total_bytes=%d kept_head_bytes=%d kept_tail_bytes=%d"
      total_chars total_bytes (String.length head) (String.length tail)
  in
  let marker =
    match offloaded with
    | Ok (sha256, index) -> (
        let base =
          Printf.sprintf "[TRUNCATED %s full_text_sha256=%s]" counts
            (Agent_core_sha256.to_hex sha256)
        in
        (* A failed index append never demotes a successful
           offload — the artifact is the truth and the index only a
           projection — but it does not pass silently either. The
           marker carries the reason, mirroring full_text_unavailable. *)
        let base =
          match index with
          | Ok () -> base
          | Error reason ->
              String.concat "\n"
                [ base; Printf.sprintf "[index_unavailable=%s]" reason ]
        in
        (* The outline only ships when the offload succeeded: its
           offsets address the artifact file, and a map without an
           address surface would send the keeper nowhere. *)
        match outline with
        | None -> base
        | Some outline -> String.concat "\n" [ base; outline ])
    | Error reason ->
        Printf.sprintf "[TRUNCATED %s full_text_unavailable=%s]" counts reason
  in
  String.concat "\n\n" [ head; marker; tail ]

(* What comes back of a page. A whole one is stored only when an answer has to
   cut it. *)
type shown =
  | Whole of { text : string; stored : stored_text option }
  | Window of stored_text

(* The answer about a page but for its text, and how the text is stored. *)
type fetched =
  { shown : shown
  ; requested_url : string
  ; source_url : string
  ; before_text : (string * Yojson.Safe.t) list
  ; after_text : (string * Yojson.Safe.t) list
  ; offload : string -> (Agent_core_sha256.t * (unit, string) result, string) result
  }

(* Fetching determines the source. Publication can write a blob, expose
   its address in the index, and put the answer in the workspace cache.
   A Keeper must first record all sources, including those of other pages
   in the same search, before any of those writes. *)
type 'a prepared = { source_urls : string list; publish : unit -> 'a }

let ready ?(source_urls = []) value = { source_urls; publish = Fun.const value }

let map_prepared f answer =
  { source_urls = answer.source_urls; publish = (fun () -> f (answer.publish ())) }

let with_full_text_stored fetched =
  match fetched.shown with
  | Whole { text; stored = None } ->
    let stored = stored_text ~offloaded:(fetched.offload text) text in
    { fetched with shown = Whole { text; stored = Some stored } }
  | Whole { text = _; stored = Some _ } | Window _ -> fetched

let answer_of fetched ~max_chars =
  let window stored =
    let stored = cut stored ~max_chars in
    window_text stored, true, Option.map fst (Result.to_option stored.offloaded)
  in
  let text, truncated, full_text_sha256 =
    match fetched.shown with
    | Window stored -> window stored
    | Whole { text = _; stored = Some stored } when stored.total_chars > max_chars ->
      window stored
    | Whole { text; stored = _ } -> text, false, None
  in
  Tool_args.ok_assoc
    (List.concat
       [ [ "url", `String fetched.requested_url; "final_url", `String fetched.source_url ]
       ; fetched.before_text
       ; [ "text", `String text
         ; "content_chars", `Int (String_util.utf8_length text)
         ; "truncated", `Bool truncated
         ]
       ; (match full_text_sha256 with
          | Some sha256 ->
            [ "full_text_sha256", `String (Agent_core_sha256.to_hex sha256) ]
          | None -> [])
       ; fetched.after_text
       ])

(* An answer above what its reader is sent whole is stored and seen through a
   short preview, or refused. An answer grows with the characters it may hold,
   but for the marker that a page loses once it comes back whole, so the number
   is found by halving. Cutting and rendering are CPU work and run on the domain
   pool; [store] writes files and stays on the fiber. *)
let widest_answer ~fits_ceiling ~max_chars ~store
    ~(answer : _ -> max_chars:int -> Yojson.Safe.t) pages =
  let on_pool job = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ job in
  let fits answer = fits_ceiling (Yojson.Safe.to_string answer) in
  let asked =
    on_pool (fun () ->
      let asked = answer pages ~max_chars in
      if fits asked then Some asked else None)
  in
  match asked with
  | Some asked -> asked
  | None ->
    let pages = store pages in
    on_pool (fun () ->
      let rec most low high =
        if low >= high then low
        else
          let middle = low + ((high - low + 1) / 2) in
          if fits (answer pages ~max_chars:middle)
          then most middle high
          else most low (middle - 1)
      in
      let max_chars =
        if fits (answer pages ~max_chars:1) then most 1 (max_chars - 1) else max_chars
      in
      answer pages ~max_chars)

(** Response cache. Authorization and admission belong to the Keeper Gate; this
    leaf does not maintain a second, process-local request limiter. *)
type cache_entry = {
  fetched : fetched;
  expires_at : float;
}

module Cache_by_key = Set_util.StringMap

let cache_entries = Atomic.make Cache_by_key.empty
let cache_ttl_sec () = Env_config.Tools.web_search_cache_ttl_sec ()

let cache_lookup key now =
  let ttl = cache_ttl_sec () in
  if Stdlib.Float.compare ttl 0.0 <= 0
  then None
  else (
    let rec publish_pruned_snapshot () =
      let current = Atomic.get cache_entries in
      let next =
        Cache_by_key.filter
          (fun _ entry -> Stdlib.Float.compare entry.expires_at now > 0)
          current
      in
      let fetched =
        Option.map (fun entry -> entry.fetched) (Cache_by_key.find_opt key next)
      in
      if Atomic.compare_and_set cache_entries current next
      then fetched
      else publish_pruned_snapshot ()
    in
    publish_pruned_snapshot ())

let max_cache_entries = 256

let cache_store key fetched now =
  let ttl = cache_ttl_sec () in
  if Stdlib.Float.compare ttl 0.0 > 0
  then
    Atomic_util.update cache_entries (fun current ->
      let pruned =
        Cache_by_key.filter
          (fun _ entry -> Stdlib.Float.compare entry.expires_at now > 0)
          current
      in
      let trimmed =
        if (not (Cache_by_key.mem key pruned))
           && Cache_by_key.cardinal pruned >= max_cache_entries
        then
          match
            Cache_by_key.fold
              (fun k entry acc ->
                 match acc with
                 | None -> Some (k, entry.expires_at)
                 | Some (_, min_exp)
                   when Stdlib.Float.compare entry.expires_at min_exp < 0 ->
                   Some (k, entry.expires_at)
                 | Some _ -> acc)
              pruned
              None
          with
          | Some (oldest_key, _) -> Cache_by_key.remove oldest_key pruned
          | None -> pruned
        else pruned
      in
      Cache_by_key.add key { fetched; expires_at = now +. ttl } trimmed)

(* Typed fetch-failure variant. Each arm carries
   the data needed to render an operator-facing message AND a
   [tool_failure_class] tag. This SSOT keeps message formatting (in
   [fetch_failure_to_string]) and class assignment (in
   [fetch_failure_class]) co-located with construction — no
   substring re-classification downstream. *)
type fetch_failure =
  | Transport_error of string   (* the transport cause, without the URL *)
  | Http_status of int          (* upstream returned a non-2xx HTTP status *)
  | No_http_status              (* protocol level: status line missing *)
  | Invalid_redirect of string  (* redirect target is not a typed HTTP(S) URL *)
  | Redirect_limit_exceeded
  | Unsupported_content_type of string
  | Unsupported_encoding of string
  | Destination_refused of Outbound_address.host_refusal
      (* the host's resolved addresses, or its lookup, did not admit it *)
  | Resolution_unavailable      (* no network context to resolve the host *)

(* HTTP semantics are supplied by the response status, never inferred from
   its body. A 404 also covers a server declining to disclose a resource;
   it cannot establish deletion or public visibility (RFC 9110 section15.5). *)
let http_failure_guidance = function
  | 401 ->
      "The upstream requires valid authentication. Use an authorized connector \
       or authenticated client for this resource; WebFetch does not add account credentials."
  | 403 ->
      "The upstream refused access. Check access with an authorized client; \
       repeating this request does not grant permission."
  | 404 ->
      "The upstream did not provide this resource. Verify the exact URL and \
       its visibility with an authorized client; this does not prove deletion."
  | 410 ->
      "The upstream reports that this resource is gone. Find its authoritative \
       replacement before requesting another URL."
  | 429 ->
      "The upstream rejected this request because of rate limiting. No reset \
       time was established by this fetch; check the service's retry guidance."
  | status when status >= 500 && status < 600 ->
      "The upstream could not fulfill this request. Check the service's state \
       before deciding whether another request is useful."
  | _ -> "The upstream did not return a successful representation. Check its HTTP status."

let address_unjudged =
  Destination_refused
    (Outbound_address.Refused_address Public_address.Own_addresses_unread)

let fetch_failure_to_string = function
  | Transport_error detail -> Printf.sprintf "fetch failed: %s" detail
  | Http_status status ->
      Printf.sprintf "Upstream HTTP %d. %s" status (http_failure_guidance status)
  | No_http_status -> "no HTTP status received"
  | Invalid_redirect reason -> "invalid redirect: " ^ reason
  | Redirect_limit_exceeded ->
      Printf.sprintf "redirect limit exceeded (max %d)" max_redirects
  | Unsupported_content_type content_type ->
      Printf.sprintf "unsupported content type: %s" content_type
  | Unsupported_encoding name ->
      Printf.sprintf "the page is in %s, a character encoding this tool does not read" name
  | Destination_refused refusal ->
      "destination refused: " ^ Outbound_address.host_refusal_to_string refusal
  | Resolution_unavailable -> "fetch failed: no network context to resolve the host"

let fetch_failure_class : fetch_failure -> Tool_result.tool_failure_class =
  function
  | Transport_error _ -> Tool_result.Dependency_unavailable
  | Http_status _ -> Tool_result.Dependency_unavailable
  | No_http_status -> Tool_result.Runtime_failure
  | Invalid_redirect _ -> Tool_result.Workflow_rejection
  | Redirect_limit_exceeded -> Tool_result.Runtime_failure
  (* The address answered, and what it holds is not text, or not text that can
     be read here. Another address or another tool can succeed. *)
  | Unsupported_content_type _ | Unsupported_encoding _ -> Tool_result.Workflow_rejection
  (* A name that resolves where the boundary forbids is the same caller-input
     violation as that address written as a literal. A name that does not
     resolve is what curl's own lookup reported as exit 6. *)
  (* This server could not judge the address, so the caller's URL is not at
     fault. *)
  | Destination_refused
      (Outbound_address.Refused_address Public_address.Own_addresses_unread) ->
      Tool_result.Runtime_failure
  | Destination_refused
      ( Outbound_address.Missing_host | Outbound_address.Local_host_name
      | Outbound_address.Refused_address
          Public_address.(
            ( Loopback | Unspecified | Private_network | Shared_address_space
            | Link_local | Multicast | Reserved | This_computer | Attached_network ))
      | Outbound_address.Non_ip_address ) ->
      Tool_result.Workflow_rejection
  | Destination_refused
      (Outbound_address.No_address | Outbound_address.Resolver_failed _) ->
      Tool_result.Dependency_unavailable
  | Resolution_unavailable -> Tool_result.Runtime_failure

type fetch_response =
  { http_status : int option
  ; final_url : string
  ; redirect_count : int
  ; content_type : string option
  ; downloaded_bytes : int option
  ; body : string
  }

let redirect_status = function
  | Some status -> status >= 300 && status < 400
  | None -> false

let fetch_response_of_http_response ~request_url ~redirect_count
    (response : Tool_local_runtime_http.http_get_response) =
  { http_status = response.http_status
  ; final_url =
      Option.value response.effective_url ~default:request_url.Http_url.text
      |> String.trim
  ; redirect_count
  ; content_type = response.content_type
  ; downloaded_bytes = response.downloaded_bytes
  ; body = response.body
  }

let validate_redirect_target = Destination.of_string ~what:"redirect target"

(* A DNS name is fetchable only at the addresses the
   outbound policy admitted for it, and curl is pinned to exactly those, so a
   second lookup inside curl cannot answer with a different address. *)
let pinned_resolution { Http_url.uri; host; text = _ } =
  match Ipaddr.of_string host with
  | Ok _ ->
      (* An IP literal names its own address and the literal check
         admitted it; curl makes no lookup for it. *)
      Ok None
  | Error _ -> (
      match Eio_context.get_net_opt () with
      | None -> Error Resolution_unavailable
      | Some net -> (
          match
            Eio_context.run_on_owner_domain (fun () ->
                Outbound_address.resolve_allowed_host ~net uri)
          with
          | Error refusal -> Error (Destination_refused refusal)
          | Ok [] -> Error (Destination_refused Outbound_address.No_address)
          | Ok (first :: rest) ->
              Ok
                (Some
                   { Tool_local_runtime_http.host
                   ; port = Outbound_address.port_of_uri uri
                   ; first_address = Public_address.of_eio first
                   ; other_addresses = List.map Public_address.of_eio rest
                   })))

let default_http_fetch ~timeout_sec ~headers ~max_response_bytes destination =
  let rec loop ~redirect_count (destination : Destination.t) =
    let request_url = (destination :> Http_url.t) in
    match pinned_resolution request_url with
    | Error failure -> Error failure
    | Ok pinned_resolution ->
    match
      Tool_local_runtime_http.http_get_text_response_with_headers
        ~timeout_sec
        ~headers
        ~follow_redirects:false
        ~compressed:true
        ~max_response_bytes
        ?pinned_resolution
        request_url
    with
    | Error failure ->
        (* The cause, not the first word of the operator text: a bare
           "curl" does not let the model tell a host that never resolves
           from a failure that passes. The URL stays out; the caller sent it. *)
        Error (Transport_error (Tool_local_runtime_http.transport_failure_cause failure))
    | Ok response when redirect_status response.http_status -> (
        match response.redirect_url with
        | None | Some "" ->
            Ok (fetch_response_of_http_response ~request_url ~redirect_count response)
        | Some redirect_url ->
            if redirect_count >= max_redirects then Error Redirect_limit_exceeded
            else
              let next =
                match Url_text.resolve ~base:request_url.Http_url.uri redirect_url with
                | None -> Error (Rejected "redirect target cannot be read")
                | Some target -> validate_redirect_target (Uri.to_string target)
              in
              match next with
              | Error (Rejected reason) -> Error (Invalid_redirect reason)
              | Error Address_unjudged -> Error address_unjudged
              | Ok next -> loop ~redirect_count:(redirect_count + 1) next)
    | Ok response ->
        Ok (fetch_response_of_http_response ~request_url ~redirect_count response)
  in
  loop ~redirect_count:0 destination

let http_fetch_cell = Atomic.make default_http_fetch

let current_http_fetch () = Atomic.get http_fetch_cell

let with_http_fetch_for_test http_fetch f =
  let http_fetch ~timeout_sec ~headers ~max_response_bytes destination =
    http_fetch ~timeout_sec ~headers ~max_response_bytes
      (destination : Destination.t :> Http_url.t).Http_url.text
  in
  let previous = Atomic.exchange http_fetch_cell http_fetch in
  Stdlib.Fun.protect
    ~finally:(fun () -> Atomic.set http_fetch_cell previous)
    f

let with_http_get_for_test http_get f =
  with_http_fetch_for_test
    (fun ~timeout_sec ~headers ~max_response_bytes url ->
      match http_get ~timeout_sec ~headers ~max_response_bytes url with
      | Ok (http_status, body) ->
          Ok
            { http_status
            ; final_url = url
            ; redirect_count = 0
            ; content_type = None
            ; downloaded_bytes = Some (String.length body)
            ; body
            }
      | Error failure ->
          Error (Transport_error (Tool_local_runtime_http.transport_failure_cause failure)))
    f

(** Main fetch implementation *)
let fetch_impl ~base_path ~destination ~timeout_sec ~extract_mode ~max_chars ~fetched_at_unix =
  let headers =
    [
      ( "User-Agent",
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 \
         (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 MASC-FetchWeb/1.0" );
      ("Accept", "text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.5");
      ("Accept-Language", "en-US,en;q=0.8,ko;q=0.7");
    ]
  in
  match (current_http_fetch ()) ~timeout_sec ~headers ~max_response_bytes destination with
  | Error failure -> Error failure
  | Ok response -> (
      match response.http_status with
      | Some status when status >= 200 && status < 300 -> (
          match content_kind_of_content_type response.content_type with
          | Error content_type -> Error (Unsupported_content_type content_type)
          | Ok content_kind ->
              (* Parsing and rendering are pure CPU over [response.body]. On the
                 calling fiber they held the main domain 430-625 ms per fetch
                 (2026-09-06 trace, label [tool masc_web_fetch]), so they run
                 as one job on the domain pool when one is installed, together
                 with the count of the characters, and the cut as another.
                 [offload] stays on the fiber: it writes the full text to a
                 file. *)
              let on_pool job =
                Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ job
              in
              match
                on_pool (fun () ->
                  read_page ~extract_mode ~content_kind ~content_type:response.content_type
                    ~url:response.final_url response.body
                  |> Result.map (fun page -> page, String_util.utf8_length page.text))
              with
              | Error name -> Error (Unsupported_encoding name)
              | Ok (page, total_chars) ->
                let offload =
                  offload_full_text ?base_path ~source_url:response.final_url
                    ~title:page.title ~fetched_at_unix
                in
                let show () =
                  if total_chars <= max_chars
                  then Whole { text = page.text; stored = None }
                  else
                    let offloaded = offload page.text in
                    on_pool (fun () ->
                      Window (cut (stored_text ~offloaded page.text) ~max_chars))
                in
                Ok (response, status, content_kind, page, show, offload))
      | Some status -> Error (Http_status status)
      | None -> Error No_http_status)

(* Typed result.
   Failure-class assignments live with construction:
   - [Workflow_rejection]: caller-input violation (invalid URL), or a URL
                           whose content is not text that can be read.
   - [Dependency_unavailable]: transport failure or an upstream HTTP response
                           without the requested representation. The class
                           does not establish that retry will succeed.
   - [Runtime_failure]: missing status, too many redirects, no network
                        context to resolve the host, or an address that this
                        server could not judge.

   Note: no substring classifier downstream. Each [fetch_failure]
   variant carries its own [fetch_failure_class], assigned at the
   call site that constructs it. Avoids string-based classification. *)

let max_chars_of args =
  max 1 (min max_chars_cap (get_int args Defaults.maxChars.key default_max_chars))

let fetch ?base_path ~tool_name ~start_time args : (fetched prepared, Tool_result.result) result =
  let url = String.trim (get_string args "url" "") in
  let timeout = max 1 (min 60 (get_int args Defaults.timeout.key default_timeout_sec)) in
  let max_chars = max_chars_of args in
  let extract_mode_raw =
    Tool_defaults.read get_string args Defaults.extractMode
  in
  let make_workflow_err message =
    Error
      (Tool_result.make_err
         ~tool_name
         ~class_:Tool_result.Workflow_rejection
         ~start_time
         message)
  in
  match Destination.of_string ~what:"url" url with
  | Error (Rejected reason) -> make_workflow_err reason
  | Error Address_unjudged ->
    Error
      (Tool_result.make_err
         ~tool_name
         ~class_:(fetch_failure_class address_unjudged)
         ~start_time
         (fetch_failure_to_string address_unjudged))
  | Ok destination ->
    match extract_mode_of_string extract_mode_raw with
    | None -> make_workflow_err "extractMode must be one of: markdown, text"
    | Some extract_mode ->
      let extract_mode_label = extract_mode_to_string extract_mode in
      let now = Unix.gettimeofday () in
      let cache_scope =
        match resolve_base_path base_path with
        | Ok base -> base
        | Error _ -> ""
      in
      let key =
        String.concat
          "|"
          [ cache_scope; url; Int.to_string timeout; extract_mode_label; Int.to_string max_chars ]
      in
      match cache_lookup key now with
      | Some cached -> Ok (ready ~source_urls:[cached.source_url] cached)
      | None ->
        (match fetch_impl ~base_path ~destination ~timeout_sec:timeout ~extract_mode ~max_chars
                 ~fetched_at_unix:(Tool_timing.started_at start_time) with
                    | Ok
                        ( response
                        , http_status
                        , content_kind
                        , page
                        , show
                        , offload ) ->
                        let before_text =
                          [
                            ("http_status", `Int http_status);
                            ("redirect_count", `Int response.redirect_count);
                            ("extract_mode", `String extract_mode_label);
                            ("content_kind", `String (content_kind_to_string content_kind));
                            ( "extraction_source",
                              `String (extraction_source_to_string page.source) );
                          ]
                        in
                        let after_text =
                          (match response.content_type with
                          | Some value -> [ ("content_type", `String value) ]
                          | None -> [])
                          @
                          (match response.downloaded_bytes with
                          | Some value -> [ ("downloaded_bytes", `Int value) ]
                          | None -> [])
                          @
                          (match page.title with
                          | Some t -> [ ("title", `String t) ]
                          | None -> [])
                          @
                          (match page.description with
                          | Some d -> [ ("description", `String d) ]
                          | None -> [])
                        in
                        let source_url = response.final_url in
                        let publish () =
                          let fetched =
                            { shown = show (); requested_url = url; source_url
                            ; before_text; after_text; offload }
                          in
                          cache_store key fetched now;
                          fetched
                        in
                        Ok { source_urls = [source_url]; publish }
         | Error failure ->
           let metadata =
             match failure with
             | Http_status status ->
                 Some (`Assoc [ "upstream_http_status", `Int status ])
             | Transport_error _ | No_http_status | Invalid_redirect _
             | Redirect_limit_exceeded | Unsupported_content_type _
             | Unsupported_encoding _ | Destination_refused _
             | Resolution_unavailable -> None
           in
           Error
             (Tool_result.make_err
                ~tool_name
                ~class_:(fetch_failure_class failure)
                ~start_time
                ?metadata
                (fetch_failure_to_string failure)))

let prepare ?base_path ~fits_ceiling ~tool_name ~start_time args =
  match fetch ?base_path ~tool_name ~start_time args with
  | Error failed -> ready failed
  | Ok page ->
    map_prepared (fun fetched ->
      let data =
        widest_answer ~fits_ceiling ~max_chars:(max_chars_of args)
          ~store:with_full_text_stored ~answer:answer_of fetched
      in
      Tool_result.make_ok ~tool_name ~start_time ~data ()) page

let handle ?base_path ~fits_ceiling ~tool_name ~start_time args =
  (prepare ?base_path ~fits_ceiling ~tool_name ~start_time args).publish ()
