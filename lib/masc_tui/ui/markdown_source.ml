module Block = Cmarkit.Block
module Folder = Cmarkit.Folder
module Inline = Cmarkit.Inline
module Labels = Cmarkit.Label.Map
module Cell_grid = Masc_tui_term.Cell_grid
module Grapheme = Masc_tui_term.Grapheme
module Graphics = Masc_tui_term.Graphics

type t = {
  raw : string;
  doc : Cmarkit.Doc.t;
  defs : Cmarkit.Label.defs;
  referenced : unit Labels.t Lazy.t;
}

(* Cmarkit 0.4.0 reparses each nested link label while looking for a valid
   destination. Deep bracket runs have exponential cost, even when the text
   has no link. Bound that recursion before using it on a live UI frame. *)
let links_are_shallow raw =
  let max_link_depth = 8 in
  let length = String.length raw in
  let rec backtick_run_end i =
    if i < length && raw.[i] = '`' then backtick_run_end (i + 1) else i
  in
  (* The next equal-width run closes a code span. Index it once so many
     unmatched runs take linear time too. Table cells parse independently. *)
  let code_closers = lazy (
    let closers = Hashtbl.create 16 in
    let previous = Hashtbl.create 8 in
    let rec index i =
      if i < length then
        match raw.[i] with
        | '\n' | '\r' | '|' ->
            Hashtbl.reset previous;
            index (i + 1)
        | '`' ->
            let next = backtick_run_end (i + 1) in
            let width = next - i in
            Option.iter
              (fun opener -> Hashtbl.add closers opener next)
              (Hashtbl.find_opt previous width);
            Hashtbl.replace previous width i;
            index next
        | _ -> index (i + 1)
    in
    index 0;
    closers)
  in
  let rec skip_indent i =
    if i < length && (raw.[i] = ' ' || raw.[i] = '\t') then skip_indent (i + 1)
    else i
  in
  let starts_item i =
    (i = 0 || raw.[i - 1] = '\n' || raw.[i - 1] = '\r')
    && i + 1 < length && (raw.[i + 1] = ' ' || raw.[i + 1] = '\t')
    && let content = skip_indent (i + 1) in
       content < length && raw.[content] <> '\n' && raw.[content] <> '\r'
  in
  let rec scan i depth blank opaque =
    if i >= length then true
    else
      match raw.[i] with
      | ('-' | '+' | '*') when starts_item i ->
          (* An unindented nonempty bullet interrupts the previous paragraph.
             Even adjacent tight-list items use independent inline parse state. *)
          scan (i + 1) 0 false false
      | '[' -> depth < max_link_depth && scan (i + 1) (depth + 1) false opaque
      | ']' ->
          (* These inline atoms may contain a literal closer. Count conservatively
             until the paragraph ends instead of trying to lex them twice. *)
          let depth = if opaque then depth else Int.max 0 (depth - 1) in
          scan (i + 1) depth false opaque
      | '`' ->
          (match Hashtbl.find_opt (Lazy.force code_closers) i with
          | Some next -> scan next depth false opaque
          | None -> scan (backtick_run_end (i + 1)) depth false (opaque || depth > 0))
      | '<' | '$' -> scan (i + 1) depth false (opaque || depth > 0)
      | '\\' when i + 1 < length ->
          (match raw.[i + 1] with
          | '[' | ']' | '\\' -> scan (i + 2) depth false opaque
          | '`' ->
              let next = backtick_run_end (i + 2) in
              (* An escaped run may open with a different width. Keep the
                 conservative paragraph fallback for that case. *)
              scan next depth false (opaque || (next > i + 2 && depth > 0))
          | _ -> scan (i + 1) depth false opaque)
      | '\n' | '\r' ->
          let next =
            if raw.[i] = '\r' && i + 1 < length && raw.[i + 1] = '\n' then i + 2
            else i + 1
          in
          if blank then scan next 0 true false else scan next depth true opaque
      | ' ' | '\t' -> scan (i + 1) depth blank opaque
      | _ -> scan (i + 1) depth false opaque
  in
  scan 0 0 true false

let referenced_labels doc =
  let inline folder used = function
    | Inline.Link (node, _) | Inline.Image (node, _) ->
        let used =
          match Inline.Link.referenced_label node with
          | None -> used
          | Some label -> Labels.add (Cmarkit.Label.key label) () used
        in
        Folder.ret (Folder.fold_inline folder used (Inline.Link.text node))
    | _ -> Folder.default
  in
  Folder.fold_doc (Folder.make ~inline ()) Labels.empty doc

let parse raw =
  if not (links_are_shallow raw) then None
  else
    let locs = String.contains raw '|' || String.contains raw '[' in
    let doc = Cmarkit.Doc.of_string ~strict:false ~locs raw in
    Some
      { raw; doc; defs = Cmarkit.Doc.defs doc; referenced = lazy (referenced_labels doc) }

let block source = Cmarkit.Doc.block source.doc

let lines { raw; _ } meta =
  let loc = Cmarkit.Meta.textloc meta in
  if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc then []
  else
    let first = Cmarkit.Textloc.first_byte loc in
    let last = Cmarkit.Textloc.last_byte loc in
    String.sub raw first (last - first + 1)
    |> String.split_on_char '\n'
    |> List.map (fun line ->
           if String.ends_with ~suffix:"\r" line then
             String.sub line 0 (String.length line - 1)
           else line)

let plain_text inline =
  Inline.to_plain_text ~break_on_soft:false inline
  |> List.map (String.concat "")
  |> String.concat " "

(* ------------------------------------------------------------------ *)
(* Links and images *)

let has_scheme ~name target =
  let length = String.length name in
  String.length target >= length
  &&
  let rec loop k =
    k >= length
    || (Char.equal
          (Char.lowercase_ascii (String.unsafe_get target k))
          (String.unsafe_get name k)
        && loop (k + 1))
  in
  loop 0

let safe_target target =
  not (String.equal target "")
  && not (has_scheme ~name:"data:" target)
  && String.equal (String.trim target) target
  && String.equal (Grapheme.sanitize_controls target) target
  && (not (Inline.Link.is_unsafe target)
      || has_scheme ~name:"file:" target)

let definition source node = Inline.Link.reference_definition source.defs node

let target source node =
  match definition source node with
  | Some (Cmarkit.Link_definition.Def (definition, _)) ->
      Option.map fst (Cmarkit.Link_definition.dest definition)
  | _ -> None

let is_referenced source definition =
  Cmarkit.Link_definition.defined_label definition
  |> Option.exists (fun label ->
         Labels.mem (Cmarkit.Label.key label) (Lazy.force source.referenced))

let embedded_png source inline =
  let image =
    match inline with
    | Inline.Link (node, _) -> Inline.Link.text node
    | other -> other
  in
  match image with
  | Inline.Image (node, _) ->
      Option.bind (target source node) Graphics.embedded_png_of_uri
  | _ -> None

(* ------------------------------------------------------------------ *)
(* Blocks *)

(* Cmarkit's table extension requires both outer pipes. Preserve tables with
   optional outer pipes by retrying just the paragraph, outside code/HTML. *)
let table_of_paragraph source meta =
  let has_pipe line = String.contains line '|' in
  let full_row line =
    String.starts_with ~prefix:"|" line && String.ends_with ~suffix:"|" line
  in
  let is_rule line =
    String.contains line '-'
    && String.for_all (function '|' | '-' | ':' | ' ' | '\t' -> true | _ -> false) line
  in
  let normalize line =
    let line = String.trim line in
    let line = if String.starts_with ~prefix:"|" line then line else "| " ^ line in
    if String.ends_with ~suffix:"|" line then line else line ^ " |"
  in
  match List.map String.trim (lines source meta) with
  | header :: rule :: rest when has_pipe header && is_rule rule
      && not (full_row header && full_row rule) ->
      let rec table_rows = function
        | row :: tail when has_pipe row -> normalize row :: table_rows tail
        | lines -> lines
      in
      let table = String.concat "\n" (normalize header :: normalize rule :: table_rows rest) in
      let parsed =
        Cmarkit.Doc.of_string ~defs:source.defs ~strict:false table |> Cmarkit.Doc.block
      in
      (match parsed with
      | Block.Ext_table _ | Block.Blocks (Block.Ext_table _ :: _, _) -> Some parsed
      | _ -> None)
  | _ -> None

type callout_kind =
  | Callout_note
  | Callout_tip
  | Callout_important
  | Callout_warning
  | Callout_caution

let callout_marker raw =
  match String.lowercase_ascii (String.trim raw) with
  | "[!note]" -> Some Callout_note
  | "[!tip]" -> Some Callout_tip
  | "[!important]" -> Some Callout_important
  | "[!warning]" -> Some Callout_warning
  | "[!caution]" -> Some Callout_caution
  | _ -> None

type callout = {
  kind : callout_kind;
  first : Inline.t option;
  rest : Block.t list;
}

let strip_callout_inline inline =
  let drop_leading_break = function
    | Inline.Break _ :: rest -> rest
    | xs -> xs
  in
  let split_first_line text =
    match String.index_opt text '\n' with
    | None -> (text, None)
    | Some idx ->
        let first = String.sub text 0 idx in
        let rest = String.sub text (idx + 1) (String.length text - idx - 1) in
        (first, if String.equal rest "" then None else Some rest)
  in
  match inline with
  | Inline.Text (text, meta) -> (
      let first, rest = split_first_line text in
      match callout_marker first with
      | None -> None
      | Some kind ->
          let rem = Option.map (fun r -> Inline.Text (r, meta)) rest in
          Some (kind, rem))
  | Inline.Inlines (Inline.Text (text, tmeta) :: tail, meta) -> (
      let first, rest = split_first_line text in
      match callout_marker first with
      | None -> None
      | Some kind ->
          let rem_nodes =
            match rest with
            | Some r -> Inline.Text (r, tmeta) :: tail
            | None -> drop_leading_break tail
          in
          let rem =
            match rem_nodes with
            | [] -> None
            | nodes -> Some (Inline.Inlines (nodes, meta))
          in
          Some (kind, rem))
  | _ -> None

let callout_of_quote quoted =
  let callout paragraph rest =
    strip_callout_inline (Block.Paragraph.inline paragraph)
    |> Option.map (fun (kind, first) -> { kind; first; rest })
  in
  match quoted with
  | Block.Paragraph (paragraph, _) -> callout paragraph []
  | Block.Blocks (Block.Paragraph (paragraph, _) :: rest, _) -> callout paragraph rest
  | _ -> None

let standalone_image_targets raw =
  let rec targets source = function
    | Block.Blocks (blocks, _) -> List.concat_map (targets source) blocks
    | Block.Paragraph (paragraph, meta) -> (
        match table_of_paragraph source meta, Block.Paragraph.inline paragraph with
        | Some table, _ -> targets source table
        | None, Inline.Image (node, _) -> Option.to_list (target source node)
        | None, _ -> [])
    | Block.Block_quote (quote, _) -> (
        let quoted = Block.Block_quote.block quote in
        match callout_of_quote quoted with
        | Some callout -> List.concat_map (targets source) callout.rest
        | None -> targets source quoted)
    | Block.List (items, _) ->
        List.concat_map
          (fun (item, _) -> targets source (Block.List_item.block item))
          (Block.List'.items items)
    | Block.Ext_footnote_definition (footnote, _) ->
        targets source (Block.Footnote.block footnote)
    | _ -> []
  in
  match parse raw with
  | Some source -> targets source (block source)
  | None -> []

type fence_kind =
  | Picture of Cell_grid.pele_format
  | Score of { rhythm : bool }
  | Code

type fence = { tag : string; kind : fence_kind; closed : bool; body : string list }

let fence_kind tag rest =
  if Diagram_fence.is_diagram tag then Picture Cell_grid.Pele_mermaid
  else
    match String.lowercase_ascii tag with
    | "chart" -> Picture Cell_grid.Pele_chart
    | "svg" -> Picture Cell_grid.Pele_svg
    | "graph" -> Picture Cell_grid.Pele_graph
    | "alphatex" | "atex" -> Score { rhythm = String.equal rest "rhythm" }
    | _ -> Code

let fence code =
  let tag, rest =
    Option.bind (Block.Code_block.info_string code) (fun (info, _) ->
        Block.Code_block.language_of_info_string info)
    |> Option.value ~default:("", "")
  in
  let closed =
    match Block.Code_block.layout code with
    | `Fenced { closing_fence; _ } -> Option.is_some closing_fence
    | `Indented -> false
  in
  let body = List.map Cmarkit.Block_line.to_string (Block.Code_block.code code) in
  { tag; kind = fence_kind tag rest; closed; body }

(* What [pick] finds in the blocks at any depth, in reading order. [Block.t] is
   extensible, so a block that it passes over folds as usual. *)
let pick_blocks raw pick =
  let block _folder found block =
    match pick block with
    | Some item -> Folder.ret (item :: found)
    | None -> Folder.default
  in
  match parse raw with
  | Some source -> Folder.fold_doc (Folder.make ~block ()) [] source.doc |> List.rev
  | None -> []

let alphatex_code_blocks raw =
  pick_blocks raw (function
    | Block.Code_block (code, _) -> (
        match fence code with
        | { kind = Score _; closed = true; body; tag = _ } ->
            Some (String.concat "\n" body)
        | { kind = Score _ | Picture _ | Code; _ } -> None)
    | _ -> None)

type heading = { level : int; text : string }

let headings raw =
  pick_blocks raw (function
    | Block.Heading (heading, _) ->
        Some
          {
            level = Block.Heading.level heading;
            text = String.trim (plain_text (Block.Heading.inline heading));
          }
    | _ -> None)
