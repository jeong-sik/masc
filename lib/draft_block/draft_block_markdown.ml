let ( let* ) = Result.bind

type doc_node =
  { body : Draft_block.body
  ; children : doc_node list
  }

let rec equal_doc_node a b =
  Draft_block.equal_body a.body b.body
  && List.equal equal_doc_node a.children b.children
;;

type unsupported_structure =
  | Html_block
  | Inline_html
  | Footnote_definition
  | Nested_list
  | Nested_blockquote
  | Link_reference_definition
  | Heading_level of int
  | Mixed_list
  | Unsupported_task_marker
  | Unbalanced_toggle
  | Malformed_toggle
  | Malformed_table
  | Multiple_blocks_in_list_item
  | Lossy_roundtrip
  | Unknown_cmarkit_block

let unsupported_structure_to_string = function
  | Html_block -> "html_block"
  | Inline_html -> "inline_html"
  | Footnote_definition -> "footnote_definition"
  | Nested_list -> "nested_list"
  | Nested_blockquote -> "nested_blockquote"
  | Link_reference_definition -> "link_reference_definition"
  | Heading_level n -> Printf.sprintf "heading_level_%d" n
  | Mixed_list -> "mixed_list"
  | Unsupported_task_marker -> "unsupported_task_marker"
  | Unbalanced_toggle -> "unbalanced_toggle"
  | Malformed_toggle -> "malformed_toggle"
  | Malformed_table -> "malformed_table"
  | Multiple_blocks_in_list_item -> "multiple_blocks_in_list_item"
  | Lossy_roundtrip -> "lossy_roundtrip"
  | Unknown_cmarkit_block -> "unknown_cmarkit_block"
;;

type parse_error =
  | Unsupported_markdown of { line : int; structure : unsupported_structure }
  | Invalid_body of { line : int; error : Draft_block.body_error }
  | Invalid_utf8

let parse_error_to_string = function
  | Unsupported_markdown { line; structure } ->
    Printf.sprintf
      "unsupported Markdown structure (%s) at line %d"
      (unsupported_structure_to_string structure)
      line
  | Invalid_body { line; error } ->
    Printf.sprintf
      "invalid block at line %d: %s"
      line
      (Draft_block.body_error_to_string error)
  | Invalid_utf8 -> "Markdown document must be valid UTF-8"
;;

let line_of_meta ~line_offset meta =
  let loc = Cmarkit.Meta.textloc meta in
  if Cmarkit.Textloc.is_none loc
  then line_offset + 1
  else fst (Cmarkit.Textloc.first_line loc) + line_offset
;;

let raw_source_of_meta ~source meta =
  let loc = Cmarkit.Meta.textloc meta in
  if Cmarkit.Textloc.is_none loc
  then None
  else (
    let first = Cmarkit.Textloc.first_byte loc in
    let last = Cmarkit.Textloc.last_byte loc in
    if first >= 0 && last >= first && last < String.length source
    then Some (String.sub source first (last - first + 1))
    else None)
;;

let normalize_newlines s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len
    then Buffer.contents buf
    else (
      match s.[i] with
      | '\r' ->
        Buffer.add_char buf '\n';
        if i + 1 < len && s.[i + 1] = '\n' then loop (i + 2) else loop (i + 1)
      | c ->
        Buffer.add_char buf c;
        loop (i + 1))
  in
  loop 0
;;

(* ASCII classification and CommonMark escaping helpers *)

let is_ascii_letter c = ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z')
let is_ascii_digit c = '0' <= c && c <= '9'
let is_ascii_alnum c = is_ascii_letter c || is_ascii_digit c

let is_ascii_control c =
  let code = Char.code c in
  code < 0x20 || code = 0x7f
;;

let starts_entity_ref s ~from =
  let len = String.length s in
  if from >= len || s.[from] <> '&'
  then false
  else (
    let i = from + 1 in
    if i >= len
    then false
    else if s.[i] = '#'
    then (
      let j = ref (i + 1) in
      if !j < len && (s.[!j] = 'x' || s.[!j] = 'X')
      then (
        incr j;
        let start = !j in
        while
          !j < len
          && (is_ascii_digit s.[!j]
              || ('a' <= s.[!j] && s.[!j] <= 'f')
              || ('A' <= s.[!j] && s.[!j] <= 'F'))
        do
          incr j
        done;
        !j > start && !j < len && s.[!j] = ';')
      else (
        let start = !j in
        while !j < len && is_ascii_digit s.[!j] do
          incr j
        done;
        !j > start && !j < len && s.[!j] = ';'))
    else if is_ascii_letter s.[i]
    then (
      let j = ref (i + 1) in
      while !j < len && is_ascii_alnum s.[!j] do
        incr j
      done;
      !j < len && s.[!j] = ';')
    else false)
;;

let is_all_spaces s =
  let len = String.length s in
  let rec loop i = i >= len || (s.[i] = ' ' && loop (i + 1)) in
  loop 0
;;

let buffer_add_dec_esc buf c =
  Buffer.add_string buf "&#";
  Buffer.add_string buf (Int.to_string (Char.code c));
  Buffer.add_char buf ';'
;;

let buffer_add_bslash_esc buf c =
  Buffer.add_char buf '\\';
  Buffer.add_char buf c
;;

let only_leading_spaces s upto =
  let rec loop i = i >= upto || (s.[i] = ' ' && loop (i + 1)) in
  loop 0
;;

let esc_item_marker s max i next =
  (next > max || s.[next] = ' ' || s.[next] = '\t')
  &&
  let k = ref (i - 1) in
  while !k >= 0 && is_ascii_digit s.[!k] do
    decr k
  done;
  let digits = i - 1 - !k in
  digits >= 1 && digits <= 9 && only_leading_spaces s (!k + 1)
;;

let escape_markdown_text s =
  let len = String.length s in
  let max = len - 1 in
  let buf = Buffer.create len in
  let rec loop prev i =
    if i > max
    then Buffer.contents buf
    else (
      let next = i + 1 in
      let c = s.[i] in
      if is_ascii_control c
      then buffer_add_dec_esc buf c
      else (
        match c with
        | '-' | '+' | '=' when only_leading_spaces s i ->
          buffer_add_bslash_esc buf c
        | '#'
          when only_leading_spaces s i
               || next > max
               || s.[next] = ' '
               || s.[next] = '\t' -> buffer_add_bslash_esc buf c
        | ':'
          when prev <> ':'
               && i + 2 <= max
               && s.[i + 1] = ':'
               && s.[i + 2] = ':' -> buffer_add_bslash_esc buf c
        | '~' when prev <> '~' && (next > max || s.[next] = '~') ->
          buffer_add_bslash_esc buf c
        | '&' when starts_entity_ref s ~from:i ->
          buffer_add_bslash_esc buf c
        | '!' when next > max || s.[next] = '[' -> buffer_add_bslash_esc buf c
        | '.' | ')' when esc_item_marker s max i next ->
          buffer_add_bslash_esc buf c
        | '_'
          when not
                 (i > 0
                  && next <= max
                  && is_ascii_alnum prev
                  && is_ascii_alnum s.[next]) -> buffer_add_bslash_esc buf c
        | '`' | '\\' | '<' | '>' | '[' | ']' | '*' | '$' | '|' ->
          buffer_add_bslash_esc buf c
        | _ -> Buffer.add_char buf c);
      loop c next)
  in
  loop '\x00' 0
;;

let find_closing_ticks s ~len ~from ~count =
  let rec scan k =
    if k >= len
    then None
    else if s.[k] = '`'
    then (
      let m = ref k in
      while !m < len && s.[!m] = '`' do
        incr m
      done;
      if !m - k = count then Some !m else scan !m)
    else scan (k + 1)
  in
  scan from
;;

let find_closing_dollars s ~len ~from ~count =
  let rec scan k bs =
    if k >= len
    then None
    else (
      match s.[k] with
      | '\\' -> scan (k + 1) (bs + 1)
      | '$' when bs mod 2 = 0 ->
        let m = ref k in
        while !m < len && s.[!m] = '$' do
          incr m
        done;
        if !m - k = count then Some !m else scan !m 0
      | _ -> scan (k + 1) 0)
  in
  scan from 0
;;

let find_autolink_end s ~len ~from =
  let rec scan k saw_sep =
    if k >= len
    then None
    else (
      match s.[k] with
      | '>' -> if saw_sep && k > from + 1 then Some (k + 1) else None
      | ' ' | '\t' | '\n' | '\r' | '<' -> None
      | ':' | '@' -> scan (k + 1) true
      | _ -> scan (k + 1) saw_sep)
  in
  scan (from + 1) false
;;

let copy_flat_slice buf s ~from ~upto =
  for idx = from to upto - 1 do
    let c = s.[idx] in
    Buffer.add_char buf (if c = '\n' then ' ' else c)
  done
;;

(* Escape unescaped pipes outside code spans, math spans, and autolinks so
   table cells roundtrip without growing backslashes inside [`x\|y`]. *)
let escape_table_cell s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i backslashes =
    if i >= len
    then Buffer.contents buf
    else (
      match s.[i] with
      | '`' when backslashes mod 2 = 0 ->
        let j = ref i in
        while !j < len && s.[!j] = '`' do
          incr j
        done;
        let count = !j - i in
        (match find_closing_ticks s ~len ~from:!j ~count with
         | Some after_close ->
           copy_flat_slice buf s ~from:i ~upto:after_close;
           loop after_close 0
         | None ->
           Buffer.add_substring buf s i count;
           loop !j 0)
      | '$' when backslashes mod 2 = 0 ->
        let j = ref i in
        while !j < len && s.[!j] = '$' do
          incr j
        done;
        let count = !j - i in
        if count = 1 || count = 2
        then (
          match find_closing_dollars s ~len ~from:!j ~count with
          | Some after_close ->
            copy_flat_slice buf s ~from:i ~upto:after_close;
            loop after_close 0
          | None ->
            Buffer.add_substring buf s i count;
            loop !j 0)
        else (
          Buffer.add_substring buf s i count;
          loop !j 0)
      | '<' when backslashes mod 2 = 0 ->
        (match find_autolink_end s ~len ~from:i with
         | Some after_close ->
           copy_flat_slice buf s ~from:i ~upto:after_close;
           loop after_close 0
         | None ->
           Buffer.add_char buf '<';
           loop (i + 1) 0)
      | '\\' ->
        Buffer.add_char buf '\\';
        loop (i + 1) (backslashes + 1)
      | '|' ->
        if backslashes mod 2 = 0
        then Buffer.add_string buf "\\|"
        else Buffer.add_char buf '|';
        loop (i + 1) 0
      | '\n' ->
        Buffer.add_char buf ' ';
        loop (i + 1) 0
      | c ->
        Buffer.add_char buf c;
        loop (i + 1) 0)
  in
  loop 0 0
;;

let render_inline_text inline = Draft_block.inline_to_string inline

let fence_for_text text =
  let len = String.length text in
  let rec scan i cur best =
    if i >= len
    then Int.max 3 (Int.max cur best + 1)
    else if text.[i] = '`'
    then scan (i + 1) (cur + 1) best
    else scan (i + 1) 0 (Int.max cur best)
  in
  let count =
    if String.contains text '`' then scan 0 0 0 else 3
  in
  String.make count '`'
;;

let render_quoted_lines text =
  String.split_on_char '\n' text
  |> List.map (fun line -> if String.equal line "" then ">" else "> " ^ line)
  |> String.concat "\n"
;;

let escape_md_alt s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i backslashes =
    if i >= len
    then Buffer.contents buf
    else (
      match s.[i] with
      | '`' when backslashes mod 2 = 0 ->
        let j = ref i in
        while !j < len && s.[!j] = '`' do
          incr j
        done;
        let count = !j - i in
        (match find_closing_ticks s ~len ~from:!j ~count with
         | Some after_close ->
           copy_flat_slice buf s ~from:i ~upto:after_close;
           loop after_close 0
         | None ->
           Buffer.add_substring buf s i count;
           loop !j 0)
      | '\\' ->
        Buffer.add_char buf '\\';
        loop (i + 1) (backslashes + 1)
      | ('[' | ']') as c ->
        if backslashes mod 2 = 0
        then buffer_add_bslash_esc buf c
        else Buffer.add_char buf c;
        loop (i + 1) 0
      | '\n' ->
        Buffer.add_char buf ' ';
        loop (i + 1) 0
      | c ->
        Buffer.add_char buf c;
        loop (i + 1) 0)
  in
  loop 0 0
;;

let render_body (body : Draft_block.body) =
  match body with
  | Draft_block.Heading { level; text } ->
    let prefix =
      match level with
      | Draft_block.H1 -> "# "
      | Draft_block.H2 -> "## "
      | Draft_block.H3 -> "### "
    in
    prefix ^ render_inline_text text
  | Draft_block.Paragraph text -> render_inline_text text
  | Draft_block.Bullets items ->
    List.map (fun item -> "- " ^ render_inline_text item) items
    |> String.concat "\n"
  | Draft_block.Numbered items ->
    List.mapi
      (fun idx item ->
         Printf.sprintf "%d. %s" (idx + 1) (render_inline_text item))
      items
    |> String.concat "\n"
  | Draft_block.Checklist items ->
    List.map
      (fun (item : Draft_block.check_item) ->
         let box = if item.checked then "[x]" else "[ ]" in
         Printf.sprintf "- %s %s" box (render_inline_text item.text))
      items
    |> String.concat "\n"
  | Draft_block.Table { header; rows } ->
    let render_row cells =
      "| "
      ^ String.concat
          " | "
          (List.map (fun c -> escape_table_cell (render_inline_text c)) cells)
      ^ " |"
    in
    let sep =
      "| " ^ String.concat " | " (List.map (fun _ -> "---") header) ^ " |"
    in
    String.concat "\n" (render_row header :: sep :: List.map render_row rows)
  | Draft_block.Code { language; text } ->
    let fence = fence_for_text text in
    let info =
      match language with
      | None -> ""
      | Some l -> l
    in
    if String.equal text ""
    then fence ^ info ^ "\n" ^ fence
    else fence ^ info ^ "\n" ^ text ^ "\n" ^ fence
  | Draft_block.Quote text -> render_quoted_lines (render_inline_text text)
  | Draft_block.Callout { tone; text } ->
    let tag =
      match tone with
      | Draft_block.Note -> "[!NOTE]"
      | Draft_block.Warning -> "[!WARNING]"
      | Draft_block.Decision -> "[!DECISION]"
    in
    let body_text = render_inline_text text in
    if String.equal body_text ""
    then "> " ^ tag
    else "> " ^ tag ^ "\n" ^ render_quoted_lines body_text
  | Draft_block.Toggle { summary } ->
    ":::toggle " ^ render_inline_text summary ^ "\n:::"
  | Draft_block.Media { attachment; caption } ->
    Printf.sprintf
      "![%s](/api/v1/attachments/%s)"
      (escape_md_alt (render_inline_text caption))
      (Draft_block.Attachment_id.to_string attachment)
  | Draft_block.Youtube { id; start_sec } ->
    let base_url =
      "https://www.youtube.com/watch?v=" ^ Draft_block.Youtube_id.to_string id
    in
    let url =
      match start_sec with
      | None -> base_url
      | Some sec -> Printf.sprintf "%s&t=%d" base_url sec
    in
    Printf.sprintf "![youtube](%s)" url
  | Draft_block.Math text ->
    let fence = fence_for_text text in
    if String.equal text ""
    then fence ^ "math\n" ^ fence
    else fence ^ "math\n" ^ text ^ "\n" ^ fence
  | Draft_block.Divider -> "---"
;;

let rec render_node node =
  match node.body with
  | Draft_block.Toggle { summary } ->
    let header = ":::toggle " ^ render_inline_text summary in
    (match node.children with
     | [] -> header ^ "\n:::"
     | children -> header ^ "\n" ^ render children ^ "\n:::")
  | Draft_block.Heading _
  | Draft_block.Paragraph _
  | Draft_block.Bullets _
  | Draft_block.Numbered _
  | Draft_block.Checklist _
  | Draft_block.Table _
  | Draft_block.Code _
  | Draft_block.Quote _
  | Draft_block.Callout _
  | Draft_block.Media _
  | Draft_block.Youtube _
  | Draft_block.Math _
  | Draft_block.Divider -> render_body node.body

and render nodes = List.map render_node nodes |> String.concat "\n\n"

let render_flat bodies = List.map render_body bodies |> String.concat "\n\n"

(* Parsing helpers *)

let render_code_span cs =
  let code = Cmarkit.Inline.Code_span.code cs in
  let ticks = String.make (Cmarkit.Inline.Code_span.backtick_count cs) '`' in
  let needs_pad =
    String.length code > 0
    && (code.[0] = '`'
        || code.[String.length code - 1] = '`'
        || (code.[0] = ' '
            && code.[String.length code - 1] = ' '
            && not (is_all_spaces code)))
  in
  if needs_pad then ticks ^ " " ^ code ^ " " ^ ticks else ticks ^ code ^ ticks
;;

let has_balanced_parens s =
  let len = String.length s in
  let rec loop i depth =
    if i >= len
    then depth = 0
    else (
      match s.[i] with
      | '(' -> if depth >= 32 then false else loop (i + 1) (depth + 1)
      | ')' -> if depth = 0 then false else loop (i + 1) (depth - 1)
      | _ -> loop (i + 1) depth)
  in
  loop 0 0
;;

let needs_angled_dest s =
  let len = String.length s in
  let rec scan i =
    if i >= len
    then false
    else (
      let c = s.[i] in
      if c = ' ' || c = '\t' || c = '\n' || c = '\r'
         || c = '<' || c = '>' || is_ascii_control c
      then true
      else scan (i + 1))
  in
  scan 0 || not (has_balanced_parens s)
;;

let render_link_dest ~has_title dest =
  let angled =
    needs_angled_dest dest || (String.equal dest "" && has_title)
  in
  let len = String.length dest in
  let max = len - 1 in
  let buf = Buffer.create len in
  if angled then Buffer.add_char buf '<';
  for i = 0 to max do
    let c = dest.[i] in
    if is_ascii_control c
    then buffer_add_dec_esc buf c
    else (
      match c with
      | '\\' -> Buffer.add_string buf "\\\\"
      | '<' | '>' when angled -> buffer_add_bslash_esc buf c
      | '&' when starts_entity_ref dest ~from:i ->
        Buffer.add_string buf "\\&"
      | _ -> Buffer.add_char buf c)
  done;
  if angled then Buffer.add_char buf '>';
  Buffer.contents buf
;;

let render_link_title s =
  let len = String.length s in
  let max = len - 1 in
  let buf = Buffer.create len in
  Buffer.add_char buf '"';
  for i = 0 to max do
    let c = s.[i] in
    if c = '\n'
    then Buffer.add_char buf '\n'
    else if is_ascii_control c
    then buffer_add_dec_esc buf c
    else (
      match c with
      | '\\' -> Buffer.add_string buf "\\\\"
      | '"' -> Buffer.add_string buf "\\\""
      | '&' when starts_entity_ref s ~from:i ->
        Buffer.add_string buf "\\&"
      | _ -> Buffer.add_char buf c)
  done;
  Buffer.add_char buf '"';
  Buffer.contents buf
;;

let rec render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space (inline : Cmarkit.Inline.t) =
  let module I = Cmarkit.Inline in
  match inline with
  | I.Inlines (items, _) ->
    let buf = Buffer.create 64 in
    let rec loop = function
      | [] -> Ok (Buffer.contents buf)
      | item :: rest ->
        let* part = render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space item in
        Buffer.add_string buf part;
        loop rest
    in
    loop items
  | I.Text (text, meta) ->
    (match raw_source_of_meta ~source meta with
     | Some raw
       when not (String.contains raw '\n')
            && not (String.contains raw '\r')
            && not (String.contains raw '\x00') -> Ok raw
     | Some _ | None -> Ok (escape_markdown_text text))
  | I.Code_span (cs, _) -> Ok (render_code_span cs)
  | I.Emphasis (em, _) ->
    let delim = String.make 1 (I.Emphasis.delim em) in
    let* inner =
      render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space (I.Emphasis.inline em)
    in
    Ok (delim ^ inner ^ delim)
  | I.Strong_emphasis (em, _) ->
    let c = I.Emphasis.delim em in
    let delim = String.make 2 c in
    let* inner =
      render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space (I.Emphasis.inline em)
    in
    Ok (delim ^ inner ^ delim)
  | I.Ext_strikethrough (st, _) ->
    let* inner =
      render_cmarkit_inline
        ~source
        ~defs
        ~line_offset
        ~soft_as_space
        (I.Strikethrough.inline st)
    in
    Ok ("~~" ^ inner ^ "~~")
  | I.Ext_math_span (ms, _) ->
    let tex = I.Math_span.tex ms in
    let delim = if I.Math_span.display ms then "$$" else "$" in
    Ok (delim ^ tex ^ delim)
  | I.Autolink (al, _) -> Ok ("<" ^ fst (I.Autolink.link al) ^ ">")
  | I.Break (br, _) ->
    (match I.Break.type' br with
     | `Hard -> Ok "  \n"
     | `Soft -> Ok (if soft_as_space then " " else "\n"))
  | I.Link (lk, meta) ->
    render_link ~source ~defs ~line_offset ~soft_as_space ~is_image:false lk meta
  | I.Image (lk, meta) ->
    render_link ~source ~defs ~line_offset ~soft_as_space ~is_image:true lk meta
  | I.Raw_html (_, meta) ->
    Error
      (Unsupported_markdown
         { line = line_of_meta ~line_offset meta; structure = Inline_html })
  | _ ->
    Error
      (Unsupported_markdown
         { line = line_offset + 1; structure = Unknown_cmarkit_block })

and render_link ~source ~defs ~line_offset ~soft_as_space ~is_image lk meta =
  let module I = Cmarkit.Inline in
  let* label =
    render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space (I.Link.text lk)
  in
  let prefix = if is_image then "![" else "[" in
  match I.Link.reference lk with
  | `Inline (ld, _) ->
    let title_opt =
      match Cmarkit.Link_definition.title ld with
      | None -> None
      | Some lines ->
        let sep = if soft_as_space then " " else "\n" in
        Some
          (List.map Cmarkit.Block_line.tight_to_string lines
           |> String.concat sep)
    in
    let dest =
      match Cmarkit.Link_definition.dest ld with
      | Some (d, _) -> d
      | None -> ""
    in
    let rendered_dest =
      render_link_dest ~has_title:(Option.is_some title_opt) dest
    in
    let rendered_title =
      match title_opt with
      | None -> ""
      | Some t -> " " ^ render_link_title t
    in
    Ok (Printf.sprintf "%s%s](%s%s)" prefix label rendered_dest rendered_title)
  | `Ref _ ->
    let structure =
      match I.Link.reference_definition defs lk with
      | Some (Cmarkit.Block.Footnote.Def _) -> Footnote_definition
      | Some _ | None -> Link_reference_definition
    in
    Error (Unsupported_markdown { line = line_of_meta ~line_offset meta; structure })
;;

(* Semantic cmarkit AST projection for strict roundtrip verification *)

type semantic_inline =
  | SI_text of string
  | SI_code_span of string
  | SI_emphasis of semantic_inline list
  | SI_strong of semantic_inline list
  | SI_strikethrough of semantic_inline list
  | SI_math_span of bool * string
  | SI_autolink of string
  | SI_break of [ `Soft | `Hard ]
  | SI_link of
      { is_image : bool
      ; text : semantic_inline list
      ; dest : string
      ; title : string option
      }

type semantic_list_kind =
  | SL_unordered
  | SL_ordered
  | SL_checklist

type semantic_block =
  | SB_heading of int * semantic_inline list
  | SB_paragraph of semantic_inline list
  | SB_code_block of string option * string
  | SB_math_block of string
  | SB_thematic_break
  | SB_block_quote of semantic_inline list
  | SB_callout of Draft_block.callout_tone * semantic_inline list
  | SB_list of semantic_list_kind * (bool option * semantic_inline list) list
  | SB_table of semantic_inline list list * semantic_inline list list list

type semantic_node =
  | S_block of int * semantic_block
  | S_toggle of
      { line : int
      ; summary : semantic_block list
      ; children : semantic_node list
      }

let coalesce_semantic_inlines items =
  let rec loop acc = function
    | [] -> List.rev acc
    | SI_text "" :: rest -> loop acc rest
    | SI_text s2 :: rest ->
      (match acc with
       | SI_text s1 :: tl -> loop (SI_text (s1 ^ s2) :: tl) rest
       | []
       | (SI_code_span _ | SI_emphasis _ | SI_strong _ | SI_strikethrough _
         | SI_math_span _ | SI_autolink _ | SI_break _ | SI_link _) :: _ ->
         loop (SI_text s2 :: acc) rest)
    | ((SI_code_span _ | SI_emphasis _ | SI_strong _ | SI_strikethrough _
       | SI_math_span _ | SI_autolink _ | SI_break _ | SI_link _) as item)
      :: rest ->
      loop (item :: acc) rest
  in
  loop [] items
;;

let rec equal_semantic_inline a b =
  match a, b with
  | SI_text x, SI_text y -> String.equal x y
  | SI_code_span x, SI_code_span y -> String.equal x y
  | SI_emphasis xs, SI_emphasis ys -> List.equal equal_semantic_inline xs ys
  | SI_strong xs, SI_strong ys -> List.equal equal_semantic_inline xs ys
  | SI_strikethrough xs, SI_strikethrough ys -> List.equal equal_semantic_inline xs ys
  | SI_math_span (d1, t1), SI_math_span (d2, t2) -> d1 = d2 && String.equal t1 t2
  | SI_autolink x, SI_autolink y -> String.equal x y
  | SI_break x, SI_break y -> x = y
  | ( SI_link { is_image = i1; text = tx1; dest = d1; title = ti1 }
    , SI_link { is_image = i2; text = tx2; dest = d2; title = ti2 } ) ->
    i1 = i2
    && List.equal equal_semantic_inline tx1 tx2
    && String.equal d1 d2
    && Option.equal String.equal ti1 ti2
  | ( (SI_text _ | SI_code_span _ | SI_emphasis _ | SI_strong _
      | SI_strikethrough _ | SI_math_span _ | SI_autolink _ | SI_break _
      | SI_link _)
    , _ ) -> false
;;

let equal_semantic_inlines = List.equal equal_semantic_inline

let equal_callout_tone a b =
  match a, b with
  | Draft_block.Note, Draft_block.Note -> true
  | Draft_block.Warning, Draft_block.Warning -> true
  | Draft_block.Decision, Draft_block.Decision -> true
  | (Draft_block.Note | Draft_block.Warning | Draft_block.Decision), _ -> false
;;

let equal_semantic_block a b =
  match a, b with
  | SB_heading (l1, i1), SB_heading (l2, i2) ->
    l1 = l2 && equal_semantic_inlines i1 i2
  | SB_paragraph i1, SB_paragraph i2 -> equal_semantic_inlines i1 i2
  | SB_code_block (lang1, t1), SB_code_block (lang2, t2) ->
    Option.equal String.equal lang1 lang2 && String.equal t1 t2
  | SB_math_block t1, SB_math_block t2 -> String.equal t1 t2
  | SB_thematic_break, SB_thematic_break -> true
  | SB_block_quote i1, SB_block_quote i2 -> equal_semantic_inlines i1 i2
  | SB_callout (t1, i1), SB_callout (t2, i2) ->
    equal_callout_tone t1 t2 && equal_semantic_inlines i1 i2
  | SB_list (k1, xs), SB_list (k2, ys) ->
    k1 = k2
    && List.equal
         (fun (c1, i1) (c2, i2) ->
            Option.equal Bool.equal c1 c2 && equal_semantic_inlines i1 i2)
         xs
         ys
  | SB_table (h1, r1), SB_table (h2, r2) ->
    List.equal equal_semantic_inlines h1 h2
    && List.equal (List.equal equal_semantic_inlines) r1 r2
  | ( (SB_heading _ | SB_paragraph _ | SB_code_block _ | SB_math_block _
      | SB_thematic_break | SB_block_quote _ | SB_callout _ | SB_list _
      | SB_table _)
    , _ ) -> false
;;

let rec equal_semantic_node a b =
  match a, b with
  | S_block (_, b1), S_block (_, b2) -> equal_semantic_block b1 b2
  | ( S_toggle { summary = s1; children = c1; _ }
    , S_toggle { summary = s2; children = c2; _ } ) ->
    List.equal equal_semantic_block s1 s2
    && List.equal equal_semantic_node c1 c2
  | (S_block _ | S_toggle _), _ -> false
;;

let line_of_semantic_node = function
  | S_block (line, _) -> line
  | S_toggle { line; _ } -> line
;;

let rec first_mismatch_line xs ys =
  match xs, ys with
  | [], [] -> 1
  | x :: _, [] -> line_of_semantic_node x
  | [], _ :: _ -> 1
  | x :: xr, y :: yr ->
    if equal_semantic_node x y
    then first_mismatch_line xr yr
    else (
      match x, y with
      | ( S_toggle { children = cx; summary = sx; line }
        , S_toggle { children = cy; summary = sy; _ } )
        when List.equal equal_semantic_block sx sy ->
        let sub = first_mismatch_line cx cy in
        if sub > 1 then sub else line
      | (S_block _ | S_toggle _), (S_block _ | S_toggle _) ->
        line_of_semantic_node x)
;;

let rec semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space (inline : Cmarkit.Inline.t) =
  let module I = Cmarkit.Inline in
  let rec go = function
    | I.Inlines (items, _) ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc |> List.concat)
        | item :: rest ->
          let* parts = go item in
          loop (parts :: acc) rest
      in
      loop [] items
    | I.Text (text, _) -> Ok [ SI_text text ]
    | I.Code_span (cs, _) -> Ok [ SI_code_span (I.Code_span.code cs) ]
    | I.Emphasis (em, _) ->
      let* inner =
        semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space (I.Emphasis.inline em)
      in
      Ok [ SI_emphasis inner ]
    | I.Strong_emphasis (em, _) ->
      let* inner =
        semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space (I.Emphasis.inline em)
      in
      Ok [ SI_strong inner ]
    | I.Ext_strikethrough (st, _) ->
      let* inner =
        semantic_inlines_of_cmarkit
          ~defs
          ~line_offset
          ~soft_as_space
          (I.Strikethrough.inline st)
      in
      Ok [ SI_strikethrough inner ]
    | I.Ext_math_span (ms, _) ->
      Ok [ SI_math_span (I.Math_span.display ms, I.Math_span.tex ms) ]
    | I.Autolink (al, _) -> Ok [ SI_autolink (fst (I.Autolink.link al)) ]
    | I.Break (br, _) ->
      (match I.Break.type' br with
       | `Hard -> Ok [ SI_break `Hard ]
       | `Soft -> Ok [ (if soft_as_space then SI_text " " else SI_break `Soft) ])
    | I.Link (lk, meta) ->
      semantic_link ~defs ~line_offset ~soft_as_space ~is_image:false lk meta
    | I.Image (lk, meta) ->
      semantic_link ~defs ~line_offset ~soft_as_space ~is_image:true lk meta
    | I.Raw_html (_, meta) ->
      Error
        (Unsupported_markdown
           { line = line_of_meta ~line_offset meta; structure = Inline_html })
    | _ ->
      Error
        (Unsupported_markdown
           { line = line_offset + 1; structure = Unknown_cmarkit_block })
  in
  let* raw = go inline in
  Ok (coalesce_semantic_inlines raw)

and semantic_link ~defs ~line_offset ~soft_as_space ~is_image lk meta =
  let module I = Cmarkit.Inline in
  let* text =
    semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space (I.Link.text lk)
  in
  match I.Link.reference lk with
  | `Inline (ld, _) ->
    let dest =
      match Cmarkit.Link_definition.dest ld with
      | Some (d, _) -> d
      | None -> ""
    in
    let title =
      match Cmarkit.Link_definition.title ld with
      | None -> None
      | Some lines ->
        let sep = if soft_as_space then " " else "\n" in
        Some
          (List.map Cmarkit.Block_line.tight_to_string lines
           |> String.concat sep)
    in
    Ok [ SI_link { is_image; text; dest; title } ]
  | `Ref _ ->
    let structure =
      match I.Link.reference_definition defs lk with
      | Some (Cmarkit.Block.Footnote.Def _) -> Footnote_definition
      | Some _ | None -> Link_reference_definition
    in
    Error (Unsupported_markdown { line = line_of_meta ~line_offset meta; structure })
;;

let rec inline_contains_break (inline : Cmarkit.Inline.t) =
  let module I = Cmarkit.Inline in
  match inline with
  | I.Break _ -> true
  | I.Inlines (items, _) -> List.exists inline_contains_break items
  | I.Emphasis (em, _) | I.Strong_emphasis (em, _) ->
    inline_contains_break (I.Emphasis.inline em)
  | I.Ext_strikethrough (st, _) ->
    inline_contains_break (I.Strikethrough.inline st)
  | I.Link (lk, _) | I.Image (lk, _) ->
    inline_contains_break (I.Link.text lk)
  | I.Text _ | I.Code_span _ | I.Ext_math_span _ | I.Autolink _ | I.Raw_html _ ->
    false
  | _ -> false
;;

let parse_youtube_url url =
  let prefix = "https://www.youtube.com/watch?v=" in
  if not (String.starts_with ~prefix url)
  then None
  else (
    let rest =
      String.sub url (String.length prefix) (String.length url - String.length prefix)
    in
    let raw_id, query =
      match String.index_opt rest '&' with
      | None -> rest, None
      | Some idx ->
        ( String.sub rest 0 idx
        , Some (String.sub rest (idx + 1) (String.length rest - idx - 1)) )
    in
    match Draft_block.Youtube_id.of_string raw_id with
    | Error _ -> None
    | Ok id ->
      (match query with
       | None ->
         (match Draft_block.youtube_embed id with
          | Ok embed -> Some embed
          | Error _ -> None)
       | Some q when String.starts_with ~prefix:"t=" q ->
         let sec_str = String.sub q 2 (String.length q - 2) in
         (match int_of_string_opt sec_str with
          | Some sec when sec >= 0 && String.equal (Int.to_string sec) sec_str ->
            (match Draft_block.youtube_embed ~start_sec:sec id with
             | Ok embed -> Some embed
             | Error _ -> None)
          | Some _ | None -> None)
       | Some _ -> None))
;;

let try_standalone_media_or_youtube ~source ~defs ~line_offset ~is_keeper inline =
  let module I = Cmarkit.Inline in
  let normalized = I.normalize inline in
  match normalized with
  | I.Image (lk, _) ->
    (match I.Link.reference lk with
     | `Inline (ld, _) when Option.is_none (Cmarkit.Link_definition.title ld) ->
       let link_text = I.Link.text lk in
       if inline_contains_break link_text
       then Ok None
       else (
         match Cmarkit.Link_definition.dest ld with
         | Some (dest, _) ->
           let att_prefix = Attachment_store.url_prefix in
           if String.starts_with ~prefix:att_prefix dest
           then (
             let raw_att =
               String.sub
                 dest
                 (String.length att_prefix)
                 (String.length dest - String.length att_prefix)
             in
             match Draft_block.Attachment_id.of_string raw_att with
             | Ok attachment ->
               let* caption_str =
                 render_cmarkit_inline
                   ~source
                   ~defs
                   ~line_offset
                   ~soft_as_space:true
                   link_text
               in
               let caption =
                 Draft_block.parse_inline ~is_keeper (escape_md_alt caption_str)
               in
               Ok (Some (`Media (attachment, caption)))
             | Error _ -> Ok None)
           else (
             match parse_youtube_url dest with
             | Some embed ->
               let* alt =
                 render_cmarkit_inline
                   ~source
                   ~defs
                   ~line_offset
                   ~soft_as_space:true
                   link_text
               in
               if String.equal alt "youtube"
               then Ok (Some (`Youtube embed))
               else Ok None
             | None -> Ok None)
         | None -> Ok None)
     | `Inline _ | `Ref _ -> Ok None)
  | _ -> Ok None
;;

let flatten_blocks block =
  let module B = Cmarkit.Block in
  let rec loop acc = function
    | B.Blocks (bs, _) -> List.fold_left loop acc bs
    | B.Blank_line _ -> acc
    | other -> other :: acc
  in
  List.rev (loop [] block)
;;

let parse_callout_marker s =
  match String.trim s with
  | "[!NOTE]" -> Some Draft_block.Note
  | "[!WARNING]" -> Some Draft_block.Warning
  | "[!DECISION]" -> Some Draft_block.Decision
  | _ -> None
;;

let callout_tone_of_text_node ~source text meta =
  match parse_callout_marker text with
  | None -> None
  | Some tone ->
    (match raw_source_of_meta ~source meta with
     | Some raw when not (String.equal (String.trim raw) (String.trim text)) ->
       (* Backslash-escaped or entity-encoded marker such as \[[!NOTE]] is plain quote text *)
       None
     | Some _ | None -> Some tone)
;;

let split_callout_inline ~source (inline : Cmarkit.Inline.t) =
  let module I = Cmarkit.Inline in
  match inline with
  | I.Text (t, meta) ->
    Option.map (fun tone -> tone, None) (callout_tone_of_text_node ~source t meta)
  | I.Inlines ([ I.Text (t, meta) ], _) ->
    Option.map (fun tone -> tone, None) (callout_tone_of_text_node ~source t meta)
  | I.Inlines (I.Text (t, meta) :: I.Break _ :: rest, _) ->
    Option.map
      (fun tone ->
         let body =
           match rest with
           | [] -> None
           | _ -> Some (I.Inlines (rest, Cmarkit.Meta.none))
         in
         tone, body)
      (callout_tone_of_text_node ~source t meta)
  | _ -> None
;;

let wrap_body_result ~line = function
  | Ok body -> Ok body
  | Error error -> Error (Invalid_body { line; error })
;;

let parse_cmarkit_block ~source ~defs ~line_offset ~is_keeper block =
  let module B = Cmarkit.Block in
  let parse_text s = Draft_block.parse_inline ~is_keeper s in
  match block with
  | B.Heading (h, meta) ->
    let line = line_of_meta ~line_offset meta in
    let lvl = B.Heading.level h in
    let* level =
      match lvl with
      | 1 -> Ok Draft_block.H1
      | 2 -> Ok Draft_block.H2
      | 3 -> Ok Draft_block.H3
      | n -> Error (Unsupported_markdown { line; structure = Heading_level n })
    in
    let inline = B.Heading.inline h in
    let* sem_inlines =
      semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space:true inline
    in
    let* raw =
      render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space:true inline
    in
    let* body = Draft_block.heading ~level ~text:(parse_text raw) |> wrap_body_result ~line in
    Ok (body, S_block (line, SB_heading (lvl, sem_inlines)))
  | B.Paragraph (p, meta) ->
    let line = line_of_meta ~line_offset meta in
    let inline = B.Paragraph.inline p in
    let* sem_inlines =
      semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space:false inline
    in
    let* special =
      try_standalone_media_or_youtube ~source ~defs ~line_offset ~is_keeper inline
    in
    let* body =
      match special with
      | Some (`Media (attachment, caption)) ->
        Draft_block.media ~attachment ~caption |> wrap_body_result ~line
      | Some (`Youtube embed) -> Ok (Draft_block.youtube embed)
      | None ->
        let* raw =
          render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space:false inline
        in
        Draft_block.paragraph (parse_text raw) |> wrap_body_result ~line
    in
    Ok (body, S_block (line, SB_paragraph sem_inlines))
  | B.Code_block (cb, meta) ->
    let line = line_of_meta ~line_offset meta in
    let language =
      match B.Code_block.info_string cb with
      | None -> None
      | Some (info, _) ->
        Option.map fst (B.Code_block.language_of_info_string (String.trim info))
    in
    let text =
      List.map Cmarkit.Block_line.to_string (B.Code_block.code cb)
      |> String.concat "\n"
    in
    (match language with
     | Some "math" ->
       let* body = Draft_block.math text |> wrap_body_result ~line in
       Ok (body, S_block (line, SB_math_block text))
     | Some _ | None ->
       let* body = Draft_block.code ?language text |> wrap_body_result ~line in
       Ok (body, S_block (line, SB_code_block (language, text))))
  | B.Ext_math_block (cb, meta) ->
    let line = line_of_meta ~line_offset meta in
    let text =
      List.map Cmarkit.Block_line.to_string (B.Code_block.code cb)
      |> String.concat "\n"
    in
    let* body = Draft_block.math text |> wrap_body_result ~line in
    Ok (body, S_block (line, SB_math_block text))
  | B.Thematic_break (_, meta) ->
    let line = line_of_meta ~line_offset meta in
    Ok (Draft_block.divider, S_block (line, SB_thematic_break))
  | B.Block_quote (bq, meta) ->
    let line = line_of_meta ~line_offset meta in
    (match flatten_blocks (B.Block_quote.block bq) with
     | [ B.Paragraph (p, _) ] ->
       let inline = B.Paragraph.inline p in
       (match split_callout_inline ~source inline with
        | Some (tone, body_opt) ->
          let* body_str, sem_body =
            match body_opt with
            | None -> Ok ("", [])
            | Some body_inline ->
              let* raw =
                render_cmarkit_inline
                  ~source
                  ~defs
                  ~line_offset
                  ~soft_as_space:false
                  body_inline
              in
              let* sem =
                semantic_inlines_of_cmarkit
                  ~defs
                  ~line_offset
                  ~soft_as_space:false
                  body_inline
              in
              Ok (raw, sem)
          in
          let* body =
            Draft_block.callout ~tone ~text:(parse_text body_str)
            |> wrap_body_result ~line
          in
          Ok (body, S_block (line, SB_callout (tone, sem_body)))
        | None ->
          let* raw =
            render_cmarkit_inline
              ~source
              ~defs
              ~line_offset
              ~soft_as_space:false
              inline
          in
          let* sem =
            semantic_inlines_of_cmarkit
              ~defs
              ~line_offset
              ~soft_as_space:false
              inline
          in
          let* body = Draft_block.quote (parse_text raw) |> wrap_body_result ~line in
          Ok (body, S_block (line, SB_block_quote sem)))
     | [ B.Paragraph (p1, _); B.Paragraph (p2, _) ] ->
       (match split_callout_inline ~source (B.Paragraph.inline p1) with
        | Some (tone, None) ->
          let body_inline = B.Paragraph.inline p2 in
          let* body_str =
            render_cmarkit_inline
              ~source
              ~defs
              ~line_offset
              ~soft_as_space:false
              body_inline
          in
          let* sem_body =
            semantic_inlines_of_cmarkit
              ~defs
              ~line_offset
              ~soft_as_space:false
              body_inline
          in
          let* body =
            Draft_block.callout ~tone ~text:(parse_text body_str)
            |> wrap_body_result ~line
          in
          Ok (body, S_block (line, SB_callout (tone, sem_body)))
        | Some (_, Some _) | None ->
          Error
            (Unsupported_markdown { line; structure = Nested_blockquote }))
     | _ ->
       Error (Unsupported_markdown { line; structure = Nested_blockquote }))
  | B.List (lst, meta) ->
    let line = line_of_meta ~line_offset meta in
    let items = B.List'.items lst in
    let extract_item (item, item_meta) =
      let item_line = line_of_meta ~line_offset item_meta in
      let inner = flatten_blocks (B.List_item.block item) in
      let has_nested_list =
        List.exists (function B.List _ -> true | _ -> false) inner
      in
      if has_nested_list
      then Error (Unsupported_markdown { line = item_line; structure = Nested_list })
      else (
        match inner with
        | [ B.Paragraph (p, _) ] ->
          let inline = B.Paragraph.inline p in
          let* raw =
            render_cmarkit_inline
              ~source
              ~defs
              ~line_offset
              ~soft_as_space:true
              inline
          in
          let* sem =
            semantic_inlines_of_cmarkit
              ~defs
              ~line_offset
              ~soft_as_space:true
              inline
          in
          let task_marker = B.List_item.ext_task_marker item in
          Ok (item_line, task_marker, parse_text raw, sem)
        | _ ->
          Error
            (Unsupported_markdown
               { line = item_line; structure = Multiple_blocks_in_list_item }))
    in
    let rec extract_all acc = function
      | [] -> Ok (List.rev acc)
      | it :: rest ->
        let* decoded = extract_item it in
        extract_all (decoded :: acc) rest
    in
    let* decoded_items = extract_all [] items in
    let any_task =
      List.exists (fun (_, m, _, _) -> Option.is_some m) decoded_items
    in
    let all_task =
      List.for_all (fun (_, m, _, _) -> Option.is_some m) decoded_items
    in
    if any_task && not all_task
    then Error (Unsupported_markdown { line; structure = Mixed_list })
    else if all_task
    then (
      match B.List'.type' lst with
      | `Ordered _ ->
        Error (Unsupported_markdown { line; structure = Mixed_list })
      | `Unordered _ ->
        let rec to_checks acc sem_acc = function
          | [] -> Ok (List.rev acc, List.rev sem_acc)
          | (item_line, Some (u, _), text, sem) :: rest ->
            (match B.List_item.task_status_of_task_marker u with
             | `Unchecked ->
               to_checks
                 ({ Draft_block.checked = false; text } :: acc)
                 ((Some false, sem) :: sem_acc)
                 rest
             | `Checked ->
               to_checks
                 ({ Draft_block.checked = true; text } :: acc)
                 ((Some true, sem) :: sem_acc)
                 rest
             | `Cancelled | `Other _ ->
               Error
                 (Unsupported_markdown
                    { line = item_line; structure = Unsupported_task_marker }))
          | (item_line, None, _, _) :: _ ->
            Error (Unsupported_markdown { line = item_line; structure = Mixed_list })
        in
        let* check_items, sem_items = to_checks [] [] decoded_items in
        let* body = Draft_block.checklist check_items |> wrap_body_result ~line in
        Ok (body, S_block (line, SB_list (SL_checklist, sem_items))))
    else (
      let inlines = List.map (fun (_, _, t, _) -> t) decoded_items in
      let sem_items = List.map (fun (_, _, _, sem) -> None, sem) decoded_items in
      match B.List'.type' lst with
      | `Unordered _ ->
        let* body = Draft_block.bullets inlines |> wrap_body_result ~line in
        Ok (body, S_block (line, SB_list (SL_unordered, sem_items)))
      | `Ordered _ ->
        let* body = Draft_block.numbered inlines |> wrap_body_result ~line in
        Ok (body, S_block (line, SB_list (SL_ordered, sem_items))))
  | B.Ext_table (tbl, meta) ->
    let line = line_of_meta ~line_offset meta in
    let rows = B.Table.rows tbl in
    let decode_cells cells =
      let rec loop acc sem_acc = function
        | [] -> Ok (List.rev acc, List.rev sem_acc)
        | (inline, _) :: rest ->
          let* raw =
            render_cmarkit_inline ~source ~defs ~line_offset ~soft_as_space:true inline
          in
          let* sem =
            semantic_inlines_of_cmarkit ~defs ~line_offset ~soft_as_space:true inline
          in
          loop (parse_text raw :: acc) (sem :: sem_acc) rest
      in
      loop [] [] cells
    in
    (match rows with
     | ((`Header header_cells, _), _) :: ((`Sep _, _), _) :: data_rows ->
       let* header, sem_header = decode_cells header_cells in
       let expected_cols = List.length header in
       let rec loop acc sem_acc = function
         | [] -> Ok (List.rev acc, List.rev sem_acc)
         | ((`Data cells, row_meta), _) :: rest ->
           let row_line = line_of_meta ~line_offset row_meta in
           let* decoded, sem_decoded = decode_cells cells in
           if List.length decoded <> expected_cols
           then
             Error
               (Unsupported_markdown
                  { line = row_line; structure = Malformed_table })
           else loop (decoded :: acc) (sem_decoded :: sem_acc) rest
         | ((`Header _, row_meta), _) :: _ | ((`Sep _, row_meta), _) :: _ ->
           Error
             (Unsupported_markdown
                { line = line_of_meta ~line_offset row_meta
                ; structure = Malformed_table
                })
       in
       let* body_rows, sem_rows = loop [] [] data_rows in
       let* body = Draft_block.table ~header ~rows:body_rows |> wrap_body_result ~line in
       Ok (body, S_block (line, SB_table (sem_header, sem_rows)))
     | [] | [ _ ]
     | (((`Sep _ | `Data _), _), _) :: _
     | ((`Header _, _), _) :: (((`Header _ | `Data _), _), _) :: _ ->
       Error (Unsupported_markdown { line; structure = Malformed_table }))
  | B.Html_block (_, meta) ->
    Error
      (Unsupported_markdown
         { line = line_of_meta ~line_offset meta; structure = Html_block })
  | B.Ext_footnote_definition (_, meta) ->
    Error
      (Unsupported_markdown
         { line = line_of_meta ~line_offset meta
         ; structure = Footnote_definition
         })
  | B.Link_reference_definition (_, meta) ->
    Error
      (Unsupported_markdown
         { line = line_of_meta ~line_offset meta
         ; structure = Link_reference_definition
         })
  | _ ->
    Error
      (Unsupported_markdown
         { line = line_offset + 1; structure = Unknown_cmarkit_block })
;;

let parse_cmarkit_segment ~line_offset ~is_keeper text =
  if String.equal (String.trim text) ""
  then Ok ([], [])
  else (
    let doc = Cmarkit.Doc.of_string ~strict:false ~locs:true text in
    let defs = Cmarkit.Doc.defs doc in
    let blocks = flatten_blocks (Cmarkit.Doc.block doc) in
    let rec loop nodes_acc sem_acc = function
      | [] -> Ok (List.rev nodes_acc, List.rev sem_acc)
      | b :: rest ->
        let* body, sem =
          parse_cmarkit_block ~source:text ~defs ~line_offset ~is_keeper b
        in
        loop ({ body; children = [] } :: nodes_acc) (sem :: sem_acc) rest
    in
    loop [] [] blocks)
;;

(* Fence-aware toggle container parser *)

let opening_fence_of_line line =
  let len = String.length line in
  let i = ref 0 in
  while !i < len && !i < 3 && line.[!i] = ' ' do
    incr i
  done;
  if !i < len && (line.[!i] = '`' || line.[!i] = '~')
  then (
    let ch = line.[!i] in
    let j = ref !i in
    while !j < len && line.[!j] = ch do
      incr j
    done;
    let count = !j - !i in
    if count >= 3
    then (
      let rest = String.sub line !j (len - !j) in
      if ch = '`' && String.contains rest '`' then None else Some (ch, count))
    else None)
  else None
;;

let is_closing_fence ~ch ~count line =
  let len = String.length line in
  let i = ref 0 in
  while !i < len && !i < 3 && line.[!i] = ' ' do
    incr i
  done;
  let j = ref !i in
  while !j < len && line.[!j] = ch do
    incr j
  done;
  let found = !j - !i in
  if found < count
  then false
  else (
    let k = ref !j in
    while !k < len && (line.[!k] = ' ' || line.[!k] = '\t') do
      incr k
    done;
    !k = len)
;;

let parse_toggle_open line =
  let trimmed = String.trim line in
  if String.equal trimmed ":::toggle"
  then Some (Error Malformed_toggle)
  else if String.starts_with ~prefix:":::toggle " line
  then (
    let summary =
      String.trim (String.sub line 10 (String.length line - 10))
    in
    if String.equal summary ""
    then Some (Error Malformed_toggle)
    else Some (Ok summary))
  else None
;;

let is_toggle_close line = String.equal (String.trim line) ":::"

type frame =
  { start_line : int
  ; summary : string
  ; nodes_rev : doc_node list
  ; sem_rev : semantic_node list
  ; plain_start : int
  ; plain_rev : string list
  }

let flush_plain ~is_keeper plain_start plain_rev nodes_rev sem_rev =
  match plain_rev with
  | [] -> Ok (nodes_rev, sem_rev)
  | _ :: _ ->
    let text = String.concat "\n" (List.rev plain_rev) in
    let* parsed, sem =
      parse_cmarkit_segment ~line_offset:(plain_start - 1) ~is_keeper text
    in
    Ok (List.rev_append parsed nodes_rev, List.rev_append sem sem_rev)
;;

let parse_with_semantic ~is_keeper source =
  if not (String.is_valid_utf_8 source)
  then Error Invalid_utf8
  else (
    let normalized = normalize_newlines source in
    let lines = String.split_on_char '\n' normalized in
    let rec loop line_no fence stack nodes_rev sem_rev plain_start plain_rev = function
      | [] ->
        (match stack with
         | top :: _ ->
           Error
             (Unsupported_markdown
                { line = top.start_line; structure = Unbalanced_toggle })
         | [] ->
           let* nodes_rev, sem_rev =
             flush_plain ~is_keeper plain_start plain_rev nodes_rev sem_rev
           in
           Ok (List.rev nodes_rev, List.rev sem_rev))
      | line :: rest ->
        let next_line = line_no + 1 in
        (match fence with
         | Some (ch, count) ->
           let next_fence =
             if is_closing_fence ~ch ~count line then None else fence
           in
           let ps = if plain_rev = [] then line_no else plain_start in
           loop
             next_line
             next_fence
             stack
             nodes_rev
             sem_rev
             ps
             (line :: plain_rev)
             rest
         | None ->
           (match opening_fence_of_line line with
            | Some opened ->
              let ps = if plain_rev = [] then line_no else plain_start in
              loop
                next_line
                (Some opened)
                stack
                nodes_rev
                sem_rev
                ps
                (line :: plain_rev)
                rest
            | None ->
              (match parse_toggle_open line with
               | Some (Error structure) ->
                 Error (Unsupported_markdown { line = line_no; structure })
               | Some (Ok summary) ->
                 let* nodes_rev, sem_rev =
                   flush_plain ~is_keeper plain_start plain_rev nodes_rev sem_rev
                 in
                 let frame =
                   { start_line = line_no
                   ; summary
                   ; nodes_rev
                   ; sem_rev
                   ; plain_start = next_line
                   ; plain_rev = []
                   }
                 in
                 loop next_line None (frame :: stack) [] [] next_line [] rest
               | None ->
                 if is_toggle_close line
                 then (
                   match stack with
                   | [] ->
                     Error
                       (Unsupported_markdown
                          { line = line_no; structure = Unbalanced_toggle })
                   | top :: rest_stack ->
                     let* children_rev, children_sem_rev =
                       flush_plain ~is_keeper plain_start plain_rev nodes_rev sem_rev
                     in
                     let* _, summary_sem_nodes =
                       parse_cmarkit_segment
                         ~line_offset:(top.start_line - 1)
                         ~is_keeper
                         top.summary
                     in
                     let summary_sem =
                       List.filter_map
                         (function S_block (_, blk) -> Some blk | S_toggle _ -> None)
                         summary_sem_nodes
                     in
                     let summary_inline =
                       Draft_block.parse_inline ~is_keeper top.summary
                     in
                     let* body =
                       Draft_block.toggle ~summary:summary_inline
                       |> wrap_body_result ~line:top.start_line
                     in
                     let toggle_node =
                       { body; children = List.rev children_rev }
                     in
                     let toggle_sem =
                       S_toggle
                         { line = top.start_line
                         ; summary = summary_sem
                         ; children = List.rev children_sem_rev
                         }
                     in
                     loop
                       next_line
                       None
                       rest_stack
                       (toggle_node :: top.nodes_rev)
                       (toggle_sem :: top.sem_rev)
                       top.plain_start
                       top.plain_rev
                       rest)
                 else (
                   let ps = if plain_rev = [] then line_no else plain_start in
                   loop
                     next_line
                     None
                     stack
                     nodes_rev
                     sem_rev
                     ps
                     (line :: plain_rev)
                     rest))))
    in
    loop 1 None [] [] [] 1 [] lines)
;;

let parse ?(is_keeper = fun _ -> false) source =
  let* nodes, original_sem = parse_with_semantic ~is_keeper source in
  let rendered = render nodes in
  match parse_with_semantic ~is_keeper rendered with
  | Error _ ->
    let line =
      match original_sem with
      | first :: _ -> line_of_semantic_node first
      | [] -> 1
    in
    Error (Unsupported_markdown { line; structure = Lossy_roundtrip })
  | Ok (reparsed_nodes, roundtripped_sem) ->
    if List.equal equal_doc_node nodes reparsed_nodes
       && List.equal equal_semantic_node original_sem roundtripped_sem
    then Ok nodes
    else
      Error
        (Unsupported_markdown
           { line = first_mismatch_line original_sem roundtripped_sem
           ; structure = Lossy_roundtrip
           })
;;

let parse_flat ?is_keeper source =
  let* nodes = parse ?is_keeper source in
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | { body; children = [] } :: rest -> loop (body :: acc) rest
    | { children = _ :: _; _ } :: _ ->
      Error (Unsupported_markdown { line = 1; structure = Malformed_toggle })
  in
  loop [] nodes
;;
