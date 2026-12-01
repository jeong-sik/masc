let ( let* ) = Result.bind

module Block_id = struct
  type t = string

  let fresh () = Random_id.uuid_v7 ()

  let of_string s =
    let* canonical = Random_id.parse_uuid_v7 s in
    if String.equal canonical s
    then Ok s
    else Error "block id must be canonical lowercase UUIDv7"
  ;;

  let to_string s = s
  let equal = String.equal
  let compare = String.compare
end

module Draft_request_id = struct
  type t = string

  let fresh () = Random_id.uuid_v7 ()

  let of_string s =
    let* canonical = Random_id.parse_uuid_v7 s in
    if String.equal canonical s
    then Ok s
    else Error "draft request id must be canonical lowercase UUIDv7"
  ;;

  let to_string s = s
  let equal = String.equal
  let compare = String.compare
end

module Attachment_id = struct
  type t = string

  let of_string s =
    let* sha = Attachment_store.parse_id s in
    if String.equal s (Attachment_store.id_prefix ^ sha)
    then Ok s
    else Error "attachment id must be canonical att_<64hex>"
  ;;

  let to_string s = s

  let sha256 s =
    let plen = String.length Attachment_store.id_prefix in
    String.sub s plen (String.length s - plen)
  ;;

  let equal = String.equal
  let compare = String.compare
end

module Youtube_id = struct
  type t = string

  let is_valid_char = function
    | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
    | _ -> false
  ;;

  let of_string s =
    if String.length s = 11 && String.for_all is_valid_char s
    then Ok s
    else Error "youtube id must match [A-Za-z0-9_-]{11}"
  ;;

  let to_string s = s
  let equal = String.equal
  let compare = String.compare
end

type youtube_embed =
  { id : Youtube_id.t
  ; start_sec : int option
  }

let youtube_embed ?start_sec id =
  match start_sec with
  | None -> Ok { id; start_sec = None }
  | Some sec when sec >= 0 -> Ok { id; start_sec = Some sec }
  | Some _ -> Error "youtube start_sec must be non-negative"
;;

let equal_youtube_embed a b =
  Youtube_id.equal a.id b.id && Option.equal Int.equal a.start_sec b.start_sec
;;

type span =
  | Text of string
  | Mention of Keeper_id.Keeper_name.t

type inline = span list

let equal_span a b =
  match a, b with
  | Text x, Text y -> String.equal x y
  | Mention x, Mention y -> Keeper_id.Keeper_name.equal x y
  | Text _, Mention _ | Mention _, Text _ -> false
;;

let equal_inline = List.equal equal_span

let is_mention_boundary_blocker = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '.' | '-' | '@' -> true
  | _ -> false
;;

let is_name_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '.' | '-' -> true
  | _ -> false
;;

let push_text acc s =
  if String.equal s ""
  then acc
  else (
    match acc with
    | Text prev :: rest -> Text (prev ^ s) :: rest
    | [] | Mention _ :: _ -> Text s :: acc)
;;

let find_closing_backticks s ~from ~count =
  let len = String.length s in
  let rec loop i =
    if i >= len
    then None
    else if s.[i] = '`'
    then (
      let j = ref i in
      while !j < len && s.[!j] = '`' do
        incr j
      done;
      if !j - i = count then Some !j else loop !j)
    else loop (i + 1)
  in
  loop from
;;

let resolve_keeper_prefix ~is_keeper s ~start ~stop =
  let rec try_end e =
    if e <= start
    then None
    else (
      let candidate = String.sub s start (e - start) in
      match Keeper_id.Keeper_name.of_string candidate with
      | Ok name when is_keeper name -> Some (name, e)
      | Ok _ | Error _ ->
        if s.[e - 1] = '.' then try_end (e - 1) else None)
  in
  try_end stop
;;

let parse_inline ~is_keeper s =
  let len = String.length s in
  let flush_slice acc from upto =
    if upto > from then push_text acc (String.sub s from (upto - from)) else acc
  in
  let rec loop acc plain_start i =
    if i >= len
    then List.rev (flush_slice acc plain_start len)
    else (
      match s.[i] with
      | '`' ->
        let j = ref i in
        while !j < len && s.[!j] = '`' do
          incr j
        done;
        let ticks = !j - i in
        (match find_closing_backticks s ~from:!j ~count:ticks with
         | Some after_close -> loop acc plain_start after_close
         | None -> loop acc plain_start !j)
      | '@' ->
        let prev_blocks = i > 0 && is_mention_boundary_blocker s.[i - 1] in
        if prev_blocks
        then loop acc plain_start (i + 1)
        else (
          let j = ref (i + 1) in
          while !j < len && is_name_char s.[!j] do
            incr j
          done;
          match resolve_keeper_prefix ~is_keeper s ~start:(i + 1) ~stop:!j with
          | Some (keeper, consumed_end) ->
            let acc = flush_slice acc plain_start i in
            loop (Mention keeper :: acc) consumed_end consumed_end
          | None -> loop acc plain_start (i + 1))
      | _ -> loop acc plain_start (i + 1))
  in
  loop [] 0 0
;;

let inline_to_string spans =
  let buf = Buffer.create 64 in
  List.iter
    (function
      | Text s -> Buffer.add_string buf s
      | Mention k ->
        Buffer.add_char buf '@';
        Buffer.add_string buf (Keeper_id.Keeper_name.to_string k))
    spans;
  Buffer.contents buf
;;

let mentions_of_inline spans =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | Text _ :: rest -> loop seen acc rest
    | Mention k :: rest ->
      if List.exists (Keeper_id.Keeper_name.equal k) seen
      then loop seen acc rest
      else loop (k :: seen) (k :: acc) rest
  in
  loop [] [] spans
;;

type heading_level = H1 | H2 | H3
type callout_tone = Note | Warning | Decision
type check_item = { checked : bool; text : inline }

let equal_heading_level a b =
  match a, b with
  | H1, H1 | H2, H2 | H3, H3 -> true
  | H1, (H2 | H3) | H2, (H1 | H3) | H3, (H1 | H2) -> false
;;

let equal_callout_tone a b =
  match a, b with
  | Note, Note | Warning, Warning | Decision, Decision -> true
  | Note, (Warning | Decision)
  | Warning, (Note | Decision)
  | Decision, (Note | Warning) -> false
;;

let equal_check_item a b =
  Bool.equal a.checked b.checked && equal_inline a.text b.text
;;

type kind =
  | K_heading
  | K_paragraph
  | K_bullets
  | K_numbered
  | K_checklist
  | K_table
  | K_code
  | K_quote
  | K_callout
  | K_toggle
  | K_media
  | K_youtube
  | K_math
  | K_divider

let kind_rank = function
  | K_heading -> 0
  | K_paragraph -> 1
  | K_bullets -> 2
  | K_numbered -> 3
  | K_checklist -> 4
  | K_table -> 5
  | K_code -> 6
  | K_quote -> 7
  | K_callout -> 8
  | K_toggle -> 9
  | K_media -> 10
  | K_youtube -> 11
  | K_math -> 12
  | K_divider -> 13
;;

let equal_kind a b = Int.equal (kind_rank a) (kind_rank b)

let kind_to_string = function
  | K_heading -> "heading"
  | K_paragraph -> "paragraph"
  | K_bullets -> "bullets"
  | K_numbered -> "numbered"
  | K_checklist -> "checklist"
  | K_table -> "table"
  | K_code -> "code"
  | K_quote -> "quote"
  | K_callout -> "callout"
  | K_toggle -> "toggle"
  | K_media -> "media"
  | K_youtube -> "youtube"
  | K_math -> "math"
  | K_divider -> "divider"
;;

type body =
  | Heading of { level : heading_level; text : inline }
  | Paragraph of inline
  | Bullets of inline list
  | Numbered of inline list
  | Checklist of check_item list
  | Table of { header : inline list; rows : inline list list }
  | Code of { language : string option; text : string }
  | Quote of inline
  | Callout of { tone : callout_tone; text : inline }
  | Toggle of { summary : inline }
  | Media of { attachment : Attachment_id.t; caption : inline }
  | Youtube of youtube_embed
  | Math of string
  | Divider

type body_error =
  | Empty_list
  | No_columns
  | Column_count_mismatch of { row : int; expected : int; actual : int }
  | Invalid_utf8 of string
  | Invalid_language of string

let body_error_to_string = function
  | Empty_list -> "list block must contain at least one item"
  | No_columns -> "table must contain at least one column"
  | Column_count_mismatch { row; expected; actual } ->
    Printf.sprintf
      "table row %d has %d columns, expected %d"
      row
      actual
      expected
  | Invalid_utf8 field -> field ^ " must be valid UTF-8"
  | Invalid_language lang -> "invalid code block language: " ^ lang
;;

let validate_utf8 field s =
  if String.is_valid_utf_8 s then Ok () else Error (Invalid_utf8 field)
;;

let validate_inline field spans =
  let rec loop = function
    | [] -> Ok ()
    | Text s :: rest ->
      let* () = validate_utf8 field s in
      loop rest
    | Mention _ :: rest -> loop rest
  in
  loop spans
;;

let normalize_inline spans =
  List.rev
    (List.fold_left
       (fun acc span ->
          match span with
          | Text s -> push_text acc s
          | Mention _ as m -> m :: acc)
       []
       spans)
;;

let heading ~level ~text =
  let* () = validate_inline "heading" text in
  Ok (Heading { level; text = normalize_inline text })
;;

let paragraph text =
  let* () = validate_inline "paragraph" text in
  Ok (Paragraph (normalize_inline text))
;;

let validate_inline_list field items =
  match items with
  | [] -> Error Empty_list
  | _ :: _ ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        let* () = validate_inline field item in
        loop (normalize_inline item :: acc) rest
    in
    loop [] items
;;

let bullets items =
  let* items = validate_inline_list "bullets" items in
  Ok (Bullets items)
;;

let numbered items =
  let* items = validate_inline_list "numbered" items in
  Ok (Numbered items)
;;

let checklist items =
  match items with
  | [] -> Error Empty_list
  | _ :: _ ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | { checked; text } :: rest ->
        let* () = validate_inline "checklist" text in
        loop ({ checked; text = normalize_inline text } :: acc) rest
    in
    let* items = loop [] items in
    Ok (Checklist items)
;;

let table ~header ~rows =
  let expected = List.length header in
  if expected = 0
  then Error No_columns
  else (
    let rec validate_cells field acc = function
      | [] -> Ok (List.rev acc)
      | cell :: rest ->
        let* () = validate_inline field cell in
        validate_cells field (normalize_inline cell :: acc) rest
    in
    let* header = validate_cells "table header" [] header in
    let rec validate_rows idx acc = function
      | [] -> Ok (List.rev acc)
      | row :: rest ->
        let actual = List.length row in
        if actual <> expected
        then Error (Column_count_mismatch { row = idx; expected; actual })
        else (
          let* row = validate_cells "table cell" [] row in
          validate_rows (idx + 1) (row :: acc) rest)
    in
    let* rows = validate_rows 0 [] rows in
    Ok (Table { header; rows }))
;;

let is_valid_language_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '.' | '+' | '#' -> true
  | _ -> false
;;

let code ?language text =
  let* () = validate_utf8 "code" text in
  let* language =
    match language with
    | None -> Ok None
    | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed ""
      then Ok None
      else if String.for_all is_valid_language_char trimmed
      then Ok (Some trimmed)
      else Error (Invalid_language raw)
  in
  Ok (Code { language; text })
;;

let quote text =
  let* () = validate_inline "quote" text in
  Ok (Quote (normalize_inline text))
;;

let callout ~tone ~text =
  let* () = validate_inline "callout" text in
  Ok (Callout { tone; text = normalize_inline text })
;;

let toggle ~summary =
  let* () = validate_inline "toggle" summary in
  Ok (Toggle { summary = normalize_inline summary })
;;

let media ~attachment ~caption =
  let* () = validate_inline "media caption" caption in
  Ok (Media { attachment; caption = normalize_inline caption })
;;

let youtube embed = Youtube embed

let math text =
  let* () = validate_utf8 "math" text in
  Ok (Math text)
;;

let divider = Divider

let kind_of_body = function
  | Heading _ -> K_heading
  | Paragraph _ -> K_paragraph
  | Bullets _ -> K_bullets
  | Numbered _ -> K_numbered
  | Checklist _ -> K_checklist
  | Table _ -> K_table
  | Code _ -> K_code
  | Quote _ -> K_quote
  | Callout _ -> K_callout
  | Toggle _ -> K_toggle
  | Media _ -> K_media
  | Youtube _ -> K_youtube
  | Math _ -> K_math
  | Divider -> K_divider
;;

let equal_body a b =
  match a with
  | Heading x ->
    (match b with
     | Heading y ->
       equal_heading_level x.level y.level && equal_inline x.text y.text
     | Paragraph _ | Bullets _ | Numbered _ | Checklist _ | Table _ | Code _
     | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider
       -> false)
  | Paragraph x ->
    (match b with
     | Paragraph y -> equal_inline x y
     | Heading _ | Bullets _ | Numbered _ | Checklist _ | Table _ | Code _
     | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider
       -> false)
  | Bullets x ->
    (match b with
     | Bullets y -> List.equal equal_inline x y
     | Heading _ | Paragraph _ | Numbered _ | Checklist _ | Table _ | Code _
     | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider
       -> false)
  | Numbered x ->
    (match b with
     | Numbered y -> List.equal equal_inline x y
     | Heading _ | Paragraph _ | Bullets _ | Checklist _ | Table _ | Code _
     | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider
       -> false)
  | Checklist x ->
    (match b with
     | Checklist y -> List.equal equal_check_item x y
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Table _ | Code _
     | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider
       -> false)
  | Table x ->
    (match b with
     | Table y ->
       List.equal equal_inline x.header y.header
       && List.equal (List.equal equal_inline) x.rows y.rows
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _ | Code _
     | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _ | Divider
       -> false)
  | Code x ->
    (match b with
     | Code y ->
       Option.equal String.equal x.language y.language
       && String.equal x.text y.text
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _
     | Divider -> false)
  | Quote x ->
    (match b with
     | Quote y -> equal_inline x y
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Callout _ | Toggle _ | Media _ | Youtube _ | Math _
     | Divider -> false)
  | Callout x ->
    (match b with
     | Callout y ->
       equal_callout_tone x.tone y.tone && equal_inline x.text y.text
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Quote _ | Toggle _ | Media _ | Youtube _ | Math _
     | Divider -> false)
  | Toggle x ->
    (match b with
     | Toggle y -> equal_inline x.summary y.summary
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Quote _ | Callout _ | Media _ | Youtube _ | Math _
     | Divider -> false)
  | Media x ->
    (match b with
     | Media y ->
       Attachment_id.equal x.attachment y.attachment
       && equal_inline x.caption y.caption
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Quote _ | Callout _ | Toggle _ | Youtube _ | Math _
     | Divider -> false)
  | Youtube x ->
    (match b with
     | Youtube y -> equal_youtube_embed x y
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Quote _ | Callout _ | Toggle _ | Media _ | Math _
     | Divider -> false)
  | Math x ->
    (match b with
     | Math y -> String.equal x y
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _
     | Divider -> false)
  | Divider ->
    (match b with
     | Divider -> true
     | Heading _ | Paragraph _ | Bullets _ | Numbered _ | Checklist _
     | Table _ | Code _ | Quote _ | Callout _ | Toggle _ | Media _ | Youtube _
     | Math _ -> false)
;;

let attachments_of_body = function
  | Media { attachment; _ } -> [ attachment ]
  | Heading _
  | Paragraph _
  | Bullets _
  | Numbered _
  | Checklist _
  | Table _
  | Code _
  | Quote _
  | Callout _
  | Toggle _
  | Youtube _
  | Math _
  | Divider -> []
;;

let dedupe_keepers lists =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | [] :: rest -> loop seen acc rest
    | (k :: ks) :: rest ->
      if List.exists (Keeper_id.Keeper_name.equal k) seen
      then loop seen acc (ks :: rest)
      else loop (k :: seen) (k :: acc) (ks :: rest)
  in
  loop [] [] lists
;;

let mentions_of_body = function
  | Heading { text; _ } -> mentions_of_inline text
  | Paragraph text -> mentions_of_inline text
  | Bullets items | Numbered items ->
    dedupe_keepers (List.map mentions_of_inline items)
  | Checklist items ->
    dedupe_keepers (List.map (fun item -> mentions_of_inline item.text) items)
  | Table { header; rows } ->
    dedupe_keepers
      (List.map mentions_of_inline (header @ List.concat rows))
  | Quote text -> mentions_of_inline text
  | Callout { text; _ } -> mentions_of_inline text
  | Toggle { summary } -> mentions_of_inline summary
  | Media { caption; _ } -> mentions_of_inline caption
  | Code _ | Youtube _ | Math _ | Divider -> []
;;

(* JSON codecs *)

let expect_fields allowed = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if
      List.length names <> List.length (List.sort_uniq String.compare names)
      || List.exists (fun name -> not (List.mem name allowed)) names
    then Error "duplicate or unknown block field"
    else Ok fields
  | _ -> Error "expected JSON object"
;;

let field_opt name fields = List.assoc_opt name fields

let req_string name fields =
  match field_opt name fields with
  | Some (`String s) when String.is_valid_utf_8 s -> Ok s
  | Some _ | None -> Error ("invalid or missing string field " ^ name)
;;

let heading_level_to_string = function
  | H1 -> "h1"
  | H2 -> "h2"
  | H3 -> "h3"
;;

let heading_level_of_string = function
  | "h1" -> Ok H1
  | "h2" -> Ok H2
  | "h3" -> Ok H3
  | _ -> Error "heading level must be h1, h2, or h3"
;;

let callout_tone_to_string = function
  | Note -> "note"
  | Warning -> "warning"
  | Decision -> "decision"
;;

let callout_tone_of_string = function
  | "note" -> Ok Note
  | "warning" -> Ok Warning
  | "decision" -> Ok Decision
  | _ -> Error "callout tone must be note, warning, or decision"
;;

let span_to_json = function
  | Text s -> `Assoc [ "kind", `String "text"; "text", `String s ]
  | Mention k ->
    `Assoc
      [ "kind", `String "mention"
      ; "keeper", `String (Keeper_id.Keeper_name.to_string k)
      ]
;;

let span_of_json json =
  let* fields = expect_fields [ "kind"; "text"; "keeper" ] json in
  let* kind = req_string "kind" fields in
  match kind with
  | "text" ->
    let* fields = expect_fields [ "kind"; "text" ] json in
    let* text = req_string "text" fields in
    Ok (Text text)
  | "mention" ->
    let* fields = expect_fields [ "kind"; "keeper" ] json in
    let* raw = req_string "keeper" fields in
    let* keeper = Keeper_id.Keeper_name.of_string raw in
    Ok (Mention keeper)
  | _ -> Error "unknown inline span kind"
;;

let inline_to_json spans = `List (List.map span_to_json spans)

let inline_of_json = function
  | `List items ->
    let rec loop acc = function
      | [] -> Ok (normalize_inline (List.rev acc))
      | item :: rest ->
        let* span = span_of_json item in
        loop (span :: acc) rest
    in
    loop [] items
  | _ -> Error "expected inline span array"
;;

let author_inline_of_json ~is_keeper = function
  | `String s when String.is_valid_utf_8 s -> Ok (parse_inline ~is_keeper s)
  | `String _ -> Error "inline text must be valid UTF-8"
  | (`List _ as json) -> inline_of_json json
  | _ -> Error "expected inline string or span array"
;;

let body_to_json = function
  | Heading { level; text } ->
    `Assoc
      [ "kind", `String "heading"
      ; "level", `String (heading_level_to_string level)
      ; "text", inline_to_json text
      ]
  | Paragraph text ->
    `Assoc [ "kind", `String "paragraph"; "text", inline_to_json text ]
  | Bullets items ->
    `Assoc
      [ "kind", `String "bullets"
      ; "items", `List (List.map inline_to_json items)
      ]
  | Numbered items ->
    `Assoc
      [ "kind", `String "numbered"
      ; "items", `List (List.map inline_to_json items)
      ]
  | Checklist items ->
    `Assoc
      [ "kind", `String "checklist"
      ; ( "items"
        , `List
            (List.map
               (fun item ->
                  `Assoc
                    [ "checked", `Bool item.checked
                    ; "text", inline_to_json item.text
                    ])
               items) )
      ]
  | Table { header; rows } ->
    `Assoc
      [ "kind", `String "table"
      ; "header", `List (List.map inline_to_json header)
      ; ( "rows"
        , `List
            (List.map (fun row -> `List (List.map inline_to_json row)) rows) )
      ]
  | Code { language; text } ->
    `Assoc
      [ "kind", `String "code"
      ; ( "language"
        , match language with
          | None -> `Null
          | Some l -> `String l )
      ; "text", `String text
      ]
  | Quote text ->
    `Assoc [ "kind", `String "quote"; "text", inline_to_json text ]
  | Callout { tone; text } ->
    `Assoc
      [ "kind", `String "callout"
      ; "tone", `String (callout_tone_to_string tone)
      ; "text", inline_to_json text
      ]
  | Toggle { summary } ->
    `Assoc [ "kind", `String "toggle"; "summary", inline_to_json summary ]
  | Media { attachment; caption } ->
    `Assoc
      [ "kind", `String "media"
      ; "attachment", `String (Attachment_id.to_string attachment)
      ; "caption", inline_to_json caption
      ]
  | Youtube { id; start_sec } ->
    `Assoc
      [ "kind", `String "youtube"
      ; "id", `String (Youtube_id.to_string id)
      ; ( "start_sec"
        , match start_sec with
          | None -> `Null
          | Some s -> `Int s )
      ]
  | Math text -> `Assoc [ "kind", `String "math"; "text", `String text ]
  | Divider -> `Assoc [ "kind", `String "divider" ]
;;

let map_body_err res = Result.map_error body_error_to_string res

let decode_inline_list decode_inline = function
  | `List items ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        let* decoded = decode_inline item in
        loop (decoded :: acc) rest
    in
    loop [] items
  | _ -> Error "expected list of inline values"
;;

let decode_body ~decode_inline json =
  let* kind_fields =
    match json with
    | `Assoc fields -> Ok fields
    | _ -> Error "expected block body object"
  in
  let* kind = req_string "kind" kind_fields in
  match kind with
  | "heading" ->
    let* fields = expect_fields [ "kind"; "level"; "text" ] json in
    let* level_s = req_string "level" fields in
    let* level = heading_level_of_string level_s in
    let* text =
      match field_opt "text" fields with
      | Some j -> decode_inline j
      | None -> Error "missing heading text"
    in
    heading ~level ~text |> map_body_err
  | "paragraph" ->
    let* fields = expect_fields [ "kind"; "text" ] json in
    let* text =
      match field_opt "text" fields with
      | Some j -> decode_inline j
      | None -> Error "missing paragraph text"
    in
    paragraph text |> map_body_err
  | "bullets" ->
    let* fields = expect_fields [ "kind"; "items" ] json in
    let* items =
      match field_opt "items" fields with
      | Some j -> decode_inline_list decode_inline j
      | None -> Error "missing bullets items"
    in
    bullets items |> map_body_err
  | "numbered" ->
    let* fields = expect_fields [ "kind"; "items" ] json in
    let* items =
      match field_opt "items" fields with
      | Some j -> decode_inline_list decode_inline j
      | None -> Error "missing numbered items"
    in
    numbered items |> map_body_err
  | "checklist" ->
    let* fields = expect_fields [ "kind"; "items" ] json in
    let* raw_items =
      match field_opt "items" fields with
      | Some (`List xs) -> Ok xs
      | Some _ | None -> Error "missing checklist items array"
    in
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | item_json :: rest ->
        let* item_fields = expect_fields [ "checked"; "text" ] item_json in
        let* checked =
          match field_opt "checked" item_fields with
          | Some (`Bool b) -> Ok b
          | Some _ | None -> Error "checklist item checked must be boolean"
        in
        let* text =
          match field_opt "text" item_fields with
          | Some j -> decode_inline j
          | None -> Error "missing checklist item text"
        in
        loop ({ checked; text } :: acc) rest
    in
    let* items = loop [] raw_items in
    checklist items |> map_body_err
  | "table" ->
    let* fields = expect_fields [ "kind"; "header"; "rows" ] json in
    let* header =
      match field_opt "header" fields with
      | Some j -> decode_inline_list decode_inline j
      | None -> Error "missing table header"
    in
    let* rows =
      match field_opt "rows" fields with
      | Some (`List raw_rows) ->
        let rec loop acc = function
          | [] -> Ok (List.rev acc)
          | row_json :: rest ->
            let* row = decode_inline_list decode_inline row_json in
            loop (row :: acc) rest
        in
        loop [] raw_rows
      | Some _ | None -> Error "missing table rows"
    in
    table ~header ~rows |> map_body_err
  | "code" ->
    let* fields = expect_fields [ "kind"; "language"; "text" ] json in
    let* language =
      match field_opt "language" fields with
      | None | Some `Null -> Ok None
      | Some (`String l) when String.is_valid_utf_8 l -> Ok (Some l)
      | Some _ -> Error "code language must be null or UTF-8 string"
    in
    let* text = req_string "text" fields in
    code ?language text |> map_body_err
  | "quote" ->
    let* fields = expect_fields [ "kind"; "text" ] json in
    let* text =
      match field_opt "text" fields with
      | Some j -> decode_inline j
      | None -> Error "missing quote text"
    in
    quote text |> map_body_err
  | "callout" ->
    let* fields = expect_fields [ "kind"; "tone"; "text" ] json in
    let* tone_s = req_string "tone" fields in
    let* tone = callout_tone_of_string tone_s in
    let* text =
      match field_opt "text" fields with
      | Some j -> decode_inline j
      | None -> Error "missing callout text"
    in
    callout ~tone ~text |> map_body_err
  | "toggle" ->
    let* fields = expect_fields [ "kind"; "summary" ] json in
    let* summary =
      match field_opt "summary" fields with
      | Some j -> decode_inline j
      | None -> Error "missing toggle summary"
    in
    toggle ~summary |> map_body_err
  | "media" ->
    let* fields = expect_fields [ "kind"; "attachment"; "caption" ] json in
    let* raw_att = req_string "attachment" fields in
    let* attachment = Attachment_id.of_string raw_att in
    let* caption =
      match field_opt "caption" fields with
      | Some j -> decode_inline j
      | None -> Ok []
    in
    media ~attachment ~caption |> map_body_err
  | "youtube" ->
    let* fields = expect_fields [ "kind"; "id"; "start_sec" ] json in
    let* raw_id = req_string "id" fields in
    let* id = Youtube_id.of_string raw_id in
    let* start_sec =
      match field_opt "start_sec" fields with
      | None | Some `Null -> Ok None
      | Some (`Int n) -> Ok (Some n)
      | Some _ -> Error "youtube start_sec must be null or integer"
    in
    let* embed = youtube_embed ?start_sec id in
    Ok (youtube embed)
  | "math" ->
    let* fields = expect_fields [ "kind"; "text" ] json in
    let* text = req_string "text" fields in
    math text |> map_body_err
  | "divider" ->
    let* _ = expect_fields [ "kind" ] json in
    Ok divider
  | _ -> Error ("unknown block body kind: " ^ kind)
;;

let body_of_json json = decode_body ~decode_inline:inline_of_json json

let body_of_author_json ~is_keeper json =
  decode_body ~decode_inline:(author_inline_of_json ~is_keeper) json
;;
