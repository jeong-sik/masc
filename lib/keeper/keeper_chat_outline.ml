(* See the interface. *)

type tone =
  | Info
  | Warn
  | Bad

type t =
  | Heading of string
  | Bullets of string list
  | Callout of
      { tone : tone
      ; text : string
      }

type span =
  { first : int
  ; stop : int
  ; part : t
  }

let byte_range text meta =
  let loc = Cmarkit.Meta.textloc meta in
  if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc
  then None
  else
    Some
      ( Cmarkit.Textloc.first_byte loc
      , Int.min (String.length text) (Cmarkit.Textloc.last_byte loc + 1) )
;;

let between text (first, stop) = String.sub text first (stop - first)

(* The parser leaves a quote's first marker and a heading's closing marks out
   of the block's range. A top-level block owns its whole lines. *)
let line_start meta = snd (Cmarkit.Textloc.first_line (Cmarkit.Meta.textloc meta))

let whole_lines text meta (_, stop) =
  let rec line_end i =
    if i >= String.length text || text.[i] = '\r' || text.[i] = '\n' then i
    else line_end (i + 1)
  in
  line_start meta, line_end stop
;;

let lines text =
  Cmarkit.Block_line.list_of_string text |> List.map Cmarkit.Block_line.to_string
;;

let drop count line = String.sub line count (String.length line - count)

let leading_blanks line =
  let rec count i =
    if i < String.length line && (line.[i] = ' ' || line.[i] = '\t') then count (i + 1) else i
  in
  count 0
;;

let item_text text meta =
  Option.bind (byte_range text meta) (fun ((first, _) as range) ->
    match lines (between text range) with
    | [] -> None
    | marked :: under ->
      (* A bullet is one character. *)
      let words = drop 1 marked in
      let indent = first - line_start meta + 1 + leading_blanks words in
      let unindent line = drop (Int.min indent (leading_blanks line)) line in
      String_util.trim_nonempty (String.concat "\n" (words :: List.map unindent under)))
;;

let bullets text list =
  match Cmarkit.Block.List'.type' list with
  | `Ordered _ -> None
  | `Unordered _ ->
    let items = Cmarkit.Block.List'.items list in
    let written = List.filter_map (fun (_, meta) -> item_text text meta) items in
    if List.compare_lengths written items = 0 then Some (Bullets written) else None
;;

(* A line that continues a quote may leave out its marker. *)
let unquoted line =
  let line = drop (leading_blanks line) line in
  if String.starts_with ~prefix:"> " line then drop 2 line
  else if String.starts_with ~prefix:">" line then drop 1 line
  else line
;;

let callout text meta =
  Option.bind (byte_range text meta) (fun range ->
    match List.map unquoted (lines (between text (whole_lines text meta range))) with
    | [] -> None
    | marker :: words ->
      let toned tone =
        Option.map (fun text -> Callout { tone; text })
          (String_util.trim_nonempty (String.concat "\n" words))
      in
      (match String.lowercase_ascii (String.trim marker) with
       | "[!note]" | "[!tip]" | "[!important]" -> toned Info
       | "[!warning]" -> toned Warn
       | "[!caution]" -> toned Bad
       | _ -> None))
;;

let heading text heading =
  byte_range text (Cmarkit.Inline.meta (Cmarkit.Block.Heading.inline heading))
  |> Option.map (fun range -> Heading (between text range))
;;

let holds_image =
  let inline _folder _found = function
    | Cmarkit.Inline.Image _ -> Cmarkit.Folder.ret true
    | _ -> Cmarkit.Folder.default
  in
  Cmarkit.Folder.fold_block (Cmarkit.Folder.make ~inline ()) false
;;

let of_block text block =
  let read =
    match block with
    | Cmarkit.Block.Heading (source, meta) -> Some (heading text source, meta)
    | Cmarkit.Block.List (list, meta) -> Some (bullets text list, meta)
    | Cmarkit.Block.Block_quote (_, meta) -> Some (callout text meta, meta)
    | _ -> None
  in
  match read with
  | Some (Some part, meta) when not (holds_image block) ->
    Option.map (fun range ->
      let first, stop = whole_lines text meta range in
      { first; stop; part })
      (byte_range text meta)
  | Some ((Some _ | None), _) | None -> None
;;
