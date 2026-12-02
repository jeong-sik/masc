module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Grapheme = Masc_tui_term.Grapheme
module Cell_grid = Masc_tui_term.Cell_grid
module Html = Markup_document

type image_source =
  | Embedded_data of { mime : string; bytes_len : int }
  | Embedded_svg of string
  | Workspace_media of { path : string }
  | Unavailable of string

type image = {
  label : string;
  source : image_source;
}

type cell = {
  text : string;
  heading : bool;
}

type block =
  | Paragraph of string
  | Heading of int * string
  | Preformatted of string
  | List_item of int * string
  | List_continuation of int * string
  | Table of cell list list
  | Image of image

type document = {
  blocks : block list;
  images : image list;
}

type workspace_image_anchor = {
  path : string;
  start_line : int;
  rows : int;
}

type rendered_line = {
  text : string;
  style : Style.t;
  is_search_match : bool;
  image_part : Cell_grid.document_image_part option;
}

let default_workspace_image_rows = 6
let min_workspace_image_width = 16
let sha256_hex_len = 64
let max_safe_query_px = 4096
let short_path_tail_max_len = 16
let workspace_api_prefix = "/api/v1/"
let workspace_rel_dot_api_prefix = "./api/v1/"
let workspace_rel_api_prefix = "api/v1/"
let workspace_attachments_prefix = "/api/v1/attachments/"
let workspace_media_prefix = "/api/v1/media/"
let attachment_id_prefix = "att_"

let equal_image_source a b =
  match (a, b) with
  | Embedded_data x, Embedded_data y ->
      String.equal x.mime y.mime && Int.equal x.bytes_len y.bytes_len
  | Embedded_svg x, Embedded_svg y -> String.equal x y
  | Workspace_media x, Workspace_media y -> String.equal x.path y.path
  | Unavailable x, Unavailable y -> String.equal x y
  | Embedded_data _, (Embedded_svg _ | Workspace_media _ | Unavailable _)
  | Embedded_svg _, (Embedded_data _ | Workspace_media _ | Unavailable _)
  | Workspace_media _, (Embedded_data _ | Embedded_svg _ | Unavailable _)
  | Unavailable _, (Embedded_data _ | Embedded_svg _ | Workspace_media _) ->
      false

type element =
  | Suppressed
  | Inline
  | Link
  | Break
  | Picture
  | Svg
  | Graphic
  | Heading_element of int
  | Preformatted_element
  | List_element
  | Table_element
  | Block

let element name =
  match String.lowercase_ascii name with
  | "head"
  | "script"
  | "style"
  | "template"
  | "iframe"
  | "object"
  | "embed"
  | "noscript" ->
      Suppressed
  | "a" -> Link
  | "br" -> Break
  | "img" -> Picture
  | "svg" -> Svg
  | "canvas" -> Graphic
  | "h1" -> Heading_element 1
  | "h2" -> Heading_element 2
  | "h3" -> Heading_element 3
  | "h4" -> Heading_element 4
  | "h5" -> Heading_element 5
  | "h6" -> Heading_element 6
  | "pre" -> Preformatted_element
  | "li" -> List_element
  | "table" -> Table_element
  | "abbr"
  | "b"
  | "bdi"
  | "bdo"
  | "cite"
  | "code"
  | "del"
  | "dfn"
  | "em"
  | "i"
  | "ins"
  | "kbd"
  | "mark"
  | "q"
  | "s"
  | "samp"
  | "small"
  | "span"
  | "strong"
  | "sub"
  | "sup"
  | "time"
  | "u"
  | "var"
  | "wbr" ->
      Inline
  | _ -> Block

let attribute key attributes = List.assoc_opt ("", key) attributes

let hidden attributes =
  List.mem_assoc ("", "hidden") attributes
  ||
  match attribute "aria-hidden" attributes with
  | Some v -> String.equal (String.lowercase_ascii (String.trim v)) "true"
  | None -> false

let words value =
  let out = Buffer.create (String.length value) in
  let space = ref false in
  String.iter
    (fun byte ->
      match byte with
      | ' ' | '\t' | '\n' | '\012' | '\r' -> space := Buffer.length out > 0
      | _ ->
          if !space then Buffer.add_char out ' ';
          space := false;
          Buffer.add_char out byte)
    value;
  Buffer.contents out

let rec text = function
  | Html.Text value -> value
  | Html.Element { name; attributes; children; _ } ->
      if hidden attributes then ""
      else
        match element name with
        | Suppressed -> ""
        | Break -> "\n"
        | Picture -> Option.value (attribute "alt" attributes) ~default:"Image"
        | Link -> (
            let body = String.concat "" (List.map text children) in
            match attribute "href" attributes with
            | Some href when not (String.equal (String.trim href) "") ->
                body ^ " (" ^ String.trim href ^ ")"
            | Some _ | None -> body)
        | Inline -> String.concat "" (List.map text children)
        | Svg
        | Graphic
        | Heading_element _
        | Preformatted_element
        | List_element
        | Table_element
        | Block ->
            "\n" ^ String.concat "" (List.map text children) ^ "\n"

let is_lower_hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false

let is_ascii_digit = function '0' .. '9' -> true | _ -> false

let is_hex64 s ~pos ~len =
  Int.equal len sha256_hex_len
  && pos >= 0
  && pos + sha256_hex_len <= String.length s
  &&
  let rec loop i =
    if i = sha256_hex_len then true
    else if is_lower_hex s.[pos + i] then loop (i + 1)
    else false
  in
  loop 0

let has_sub_prefix ~pos ~prefix s =
  let plen = String.length prefix in
  pos >= 0
  && pos + plen <= String.length s
  &&
  let rec loop i =
    if i = plen then true
    else if Char.equal s.[pos + i] prefix.[i] then loop (i + 1)
    else false
  in
  loop 0

let ascii_zero = Char.code '0'
let max_ascii_int_digits = 9

let parse_positive_ascii_int ~max_val raw =
  let len = String.length raw in
  if len = 0 || len > max_ascii_int_digits then None
  else if Char.equal raw.[0] '0' then None
  else
    let rec loop i acc =
      if i = len then if acc > 0 && acc <= max_val then Some acc else None
      else
        let c = raw.[i] in
        if not (is_ascii_digit c) then None
        else
          let next = (acc * 10) + (Char.code c - ascii_zero) in
          if next > max_val then None else loop (i + 1) next
    in
    loop 0 0

let has_unsafe_char s =
  let len = String.length s in
  let rec loop i =
    if i = len then false
    else
      let c = s.[i] in
      let code = Char.code c in
      if code <= 0x20 || code = 0x7F || Char.equal c '\\' then true
      else loop (i + 1)
  in
  loop 0

let contains_dot_dot s =
  let len = String.length s in
  let rec loop i =
    if i + 1 >= len then false
    else if Char.equal s.[i] '.' && Char.equal s.[i + 1] '.' then true
    else loop (i + 1)
  in
  loop 0

let is_safe_query_flag = function
  | "0" | "1" | "false" | "true" -> true
  | _ -> false

let validate_safe_query_param pair =
  match String.index_opt pair '=' with
  | None -> false
  | Some eq_idx ->
      let key = String.sub pair 0 eq_idx in
      let value =
        String.sub pair (eq_idx + 1) (String.length pair - eq_idx - 1)
      in
      if String.contains value '=' then false
      else
        match key with
        | "max_px" ->
            Option.is_some
              (parse_positive_ascii_int ~max_val:max_safe_query_px value)
        | "format" -> String.equal value "png"
        | "download" | "poster" -> is_safe_query_flag value
        | _ -> false

let validate_safe_query query =
  if String.equal query "" then false
  else
    List.for_all validate_safe_query_param (String.split_on_char '&' query)

let normalize_workspace_media_src raw =
  let trimmed = String.trim raw in
  if
    String.equal trimmed "" || has_unsafe_char trimmed
    || contains_dot_dot trimmed
  then None
  else
    let normalized =
      if String.starts_with ~prefix:workspace_api_prefix trimmed then Some trimmed
      else if String.starts_with ~prefix:workspace_rel_dot_api_prefix trimmed
      then Some (String.sub trimmed 1 (String.length trimmed - 1))
      else if String.starts_with ~prefix:workspace_rel_api_prefix trimmed then
        Some ("/" ^ trimmed)
      else None
    in
    match normalized with
    | None -> None
    | Some path_and_query ->
        let path, query_ok =
          match String.index_opt path_and_query '?' with
          | None -> (path_and_query, true)
          | Some q_idx ->
              let p = String.sub path_and_query 0 q_idx in
              let q =
                String.sub path_and_query (q_idx + 1)
                  (String.length path_and_query - q_idx - 1)
              in
              (p, validate_safe_query q)
        in
        if not query_ok then None
        else
          let att_plen = String.length attachment_id_prefix in
          if String.starts_with ~prefix:workspace_attachments_prefix path then
            let plen = String.length workspace_attachments_prefix in
            let rest_len = String.length path - plen in
            if
              Int.equal rest_len (att_plen + sha256_hex_len)
              && has_sub_prefix ~pos:plen ~prefix:attachment_id_prefix path
              && is_hex64 path ~pos:(plen + att_plen) ~len:sha256_hex_len
            then Some path
            else None
          else if String.starts_with ~prefix:workspace_media_prefix path then
            let plen = String.length workspace_media_prefix in
            let rest_len = String.length path - plen in
            if
              Int.equal rest_len sha256_hex_len
              && is_hex64 path ~pos:plen ~len:sha256_hex_len
            then Some path
            else if
              Int.equal rest_len (att_plen + sha256_hex_len)
              && has_sub_prefix ~pos:plen ~prefix:attachment_id_prefix path
              && is_hex64 path ~pos:(plen + att_plen) ~len:sha256_hex_len
            then Some path
            else None
          else None

let parse_data_uri uri =
  if not (String.starts_with ~prefix:"data:" uri) then
    Unavailable "external image source; use open in browser"
  else
    match String.index_opt uri ',' with
    | None -> Unavailable "malformed data URI"
    | Some comma ->
        let meta = String.sub uri 5 (comma - 5) in
        let payload_len = String.length uri - comma - 1 in
        let mime =
          match String.split_on_char ';' meta with
          | m :: _ when not (String.equal (String.trim m) "") -> String.trim m
          | [] | _ :: _ -> "application/octet-stream"
        in
        Embedded_data { mime; bytes_len = max 0 payload_len }

let parse_image_source raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then Unavailable "image has no source"
  else if String.starts_with ~prefix:"data:" trimmed then
    parse_data_uri trimmed
  else
    match normalize_workspace_media_src trimmed with
    | Some path -> Workspace_media { path }
    | None -> Unavailable "external image source; use open in browser"

let image attributes =
  let label =
    match attribute "alt" attributes with
    | Some value ->
        let cleaned = words (Grapheme.sanitize_controls value) in
        if String.equal cleaned "" then "Image" else cleaned
    | None -> "Image"
  in
  let source =
    match attribute "src" attributes with
    | None -> Unavailable "image has no source"
    | Some raw -> parse_image_source raw
  in
  { label; source }

let svg_image node =
  {
    label = "SVG";
    source =
      (match Html.to_xml node with
       | Ok source -> Embedded_svg source
       | Error detail -> Unavailable ("SVG serialization failed: " ^ detail));
  }

let rec table_parts nodes =
  List.concat_map
    (function
      | Html.Text _ -> []
      | Html.Element { name; attributes; children; _ } -> (
          let lname = String.lowercase_ascii name in
          if element lname = Suppressed || hidden attributes then []
          else if String.equal lname "caption" then [ `Caption children ]
          else if String.equal lname "tr" then
            let cells =
              List.filter_map
                (function
                  | Html.Element
                      ({ name = cname; attributes = cattrs; _ } as el) ->
                      let lc = String.lowercase_ascii cname in
                      if (String.equal lc "th" || String.equal lc "td")
                         && not (hidden cattrs)
                      then
                        Some
                          {
                            text =
                              Grapheme.sanitize_controls
                                (words (text (Html.Element el)));
                            heading = String.equal lc "th";
                          }
                      else None
                  | Html.Text _ -> None)
                children
            in
            if cells = [] then [] else [ `Row cells ]
          else if String.equal lname "table" then []
          else table_parts children))
    nodes

let rec flow depth nodes =
  let buffer = Buffer.create 64 in
  let blocks = ref [] in
  let emit block = blocks := block :: !blocks in
  let flush () =
    let value = words (Buffer.contents buffer) in
    Buffer.clear buffer;
    if not (String.equal value "") then emit (Paragraph value)
  in
  let rec walk depth node =
    match node with
    | Html.Text value -> Buffer.add_string buffer value
    | Html.Element { name; attributes; children; _ } -> (
        if hidden attributes then ()
        else
          match element name with
          | Suppressed -> ()
          | Inline -> List.iter (walk depth) children
          | Link ->
              List.iter (walk depth) children;
              Option.iter
                (fun href ->
                  let trimmed = String.trim href in
                  if not (String.equal trimmed "") then
                    Buffer.add_string buffer (" (" ^ trimmed ^ ")"))
                (attribute "href" attributes)
          | Break -> Buffer.add_char buffer ' '
          | ( Picture
            | Svg
            | Graphic
            | Heading_element _
            | Preformatted_element
            | List_element
            | Table_element
            | Block ) as kind ->
              flush ();
              let nested =
                match kind with
                | Heading_element level -> [ Heading (level, words (text node)) ]
                | Preformatted_element ->
                    [ Preformatted (String.concat "" (List.map text children)) ]
                | Picture -> [ Image (image attributes) ]
                | Svg -> [ Image (svg_image node) ]
                | Graphic ->
                    [
                      Image
                        {
                          label = "Graphic";
                          source =
                            Unavailable
                              "inline graphic markup; use source or browser";
                        };
                    ]
                | List_element ->
                    let first = ref true in
                    flow (depth + 1) children
                    |> List.map (function
                         | Paragraph value ->
                             if !first then begin
                               first := false;
                               List_item (depth, value)
                             end
                             else List_continuation (depth, value)
                         | ( Heading _
                           | Preformatted _
                           | List_item _
                           | List_continuation _
                           | Table _
                           | Image _ ) as b ->
                             b)
                | Table_element ->
                    let rows = ref [] in
                    let parts = ref [] in
                    let append b = parts := b :: !parts in
                    let flush_rows () =
                      match !rows with
                      | [] -> ()
                      | pending ->
                          rows := [];
                          append (Table (List.rev pending))
                    in
                    table_parts children
                    |> List.iter (function
                         | `Row cells -> rows := cells :: !rows
                         | `Caption cap ->
                             flush_rows ();
                             List.iter append (flow depth cap));
                    flush_rows ();
                    List.rev !parts
                | Block -> flow depth children
                | Suppressed | Inline | Link | Break -> []
              in
              List.iter emit nested)
  in
  List.iter (walk depth) nodes;
  flush ();
  List.rev !blocks

let rec collect_images nodes =
  List.concat_map
    (function
      | Html.Text _ -> []
      | Html.Element { name; attributes; children; _ } as node -> (
          if element name = Suppressed || hidden attributes then []
          else
            match element name with
            | Picture -> [ image attributes ]
            | Svg -> [ svg_image node ]
            | Graphic ->
                [
                  {
                    label = "Graphic";
                    source =
                      Unavailable "inline graphic markup; use source or browser";
                  };
                ]
            | Suppressed -> []
            | Inline
            | Link
            | Break
            | Heading_element _
            | Preformatted_element
            | List_element
            | Table_element
            | Block ->
                collect_images children))
    nodes

let project source =
  let nodes = Html.parse_html source in
  { blocks = flow 0 nodes; images = collect_images nodes }

let contains_ci ~needle ~haystack =
  let n = String.trim needle in
  not (String.equal n "") && Masc_tui_core.Text_util.contains_ci ~needle:n haystack

let split_long_word ~max_width word =
  let clusters = Grapheme.split_clusters word in
  let buf = Buffer.create (String.length word) in
  let rec loop cur_w acc = function
    | [] ->
        let acc =
          if Buffer.length buf > 0 then Buffer.contents buf :: acc else acc
        in
        List.rev acc
    | (g, gw) :: rest ->
        let gw = max 0 gw in
        if Buffer.length buf > 0 && cur_w + gw > max_width then (
          let piece = Buffer.contents buf in
          Buffer.clear buf;
          Buffer.add_string buf g;
          loop gw (piece :: acc) rest)
        else (
          Buffer.add_string buf g;
          loop (cur_w + gw) acc rest)
  in
  loop 0 [] clusters

let wrap_text ~width text =
  let w = max 1 width in
  let wrap_one_line raw =
    let normalized =
      String.map (function '\r' | '\t' -> ' ' | c -> c) raw
    in
    let clean = Grapheme.sanitize_controls normalized in
    let words = String.split_on_char ' ' clean in
    let rec loop cur cur_w acc = function
      | [] ->
          let acc = if cur <> "" || acc = [] then cur :: acc else acc in
          List.rev acc
      | word :: rest ->
          let ww = Grapheme.display_width word in
          if cur = "" then
            if ww <= w then loop word ww acc rest
            else
              match split_long_word ~max_width:w word with
              | [] -> loop "" 0 acc rest
              | [ single ] -> loop single (Grapheme.display_width single) acc rest
              | pieces -> (
                  match List.rev pieces with
                  | [] -> loop "" 0 acc rest
                  | last :: rev_init ->
                      let acc' = List.rev_append (List.rev rev_init) acc in
                      loop last (Grapheme.display_width last) acc' rest)
          else if cur_w + 1 + ww <= w then
            loop (cur ^ " " ^ word) (cur_w + 1 + ww) acc rest
          else loop "" 0 (cur :: acc) (word :: rest)
    in
    loop "" 0 [] words
  in
  let lines = List.concat_map wrap_one_line (String.split_on_char '\n' text) in
  if lines = [] then [ "" ] else lines

let wrap_prefixed ~width ~first_prefix ~cont_prefix text =
  let width = max 1 width in
  let fp_w = Grapheme.display_width first_prefix in
  let cp_w = Grapheme.display_width cont_prefix in
  let max_prefix_w = max 0 (width - 1) in
  let eff_first, eff_cont =
    if fp_w <= max_prefix_w && cp_w <= max_prefix_w then (first_prefix, cont_prefix)
    else
      ( Grapheme.truncate_to_width ~max_width:max_prefix_w ~ellipsis:"" first_prefix
      , Grapheme.truncate_to_width ~max_width:max_prefix_w ~ellipsis:"" cont_prefix )
  in
  let pw = max (Grapheme.display_width eff_first) (Grapheme.display_width eff_cont) in
  let inner_w = max 1 (width - pw) in
  match wrap_text ~width:inner_w text with
  | [] -> [ eff_first ]
  | first :: rest ->
      (eff_first ^ first) :: List.map (fun l -> eff_cont ^ l) rest

let wrap_preformatted_line ~width ~prefix line =
  let width = max 1 width in
  let max_prefix_w = max 0 (width - 1) in
  let eff_prefix =
    if Grapheme.display_width prefix <= max_prefix_w then prefix
    else Grapheme.truncate_to_width ~max_width:max_prefix_w ~ellipsis:"" prefix
  in
  let pw = Grapheme.display_width eff_prefix in
  let inner_w = max 1 (width - pw) in
  let expanded =
    if String.contains line '\t' then
      String.concat "    " (String.split_on_char '\t' line)
    else line
  in
  let clean = Grapheme.sanitize_controls expanded in
  if String.equal clean "" then [ eff_prefix ]
  else
    split_long_word ~max_width:inner_w clean
    |> List.map (fun piece -> eff_prefix ^ piece)

let compute_col_widths ~max_total rows =
  let ncols =
    List.fold_left (fun acc row -> max acc (List.length row)) 0 rows
  in
  if ncols = 0 then [||]
  else
    let sep_total = max 0 (ncols - 1) * 3 in
    if max_total < ncols + sep_total then [||]
    else
      let widths = Array.make ncols 1 in
      List.iter
        (fun row ->
          List.iteri
            (fun i (c : cell) ->
              if i < ncols then
                let clean = Grapheme.sanitize_controls c.text in
                widths.(i) <- max widths.(i) (Grapheme.display_width clean))
            row)
        rows;
      let content_widths =
        Array.to_list widths
        |> List.map (fun max_content ->
               { Layout.min_content = 1; max_content = max 1 max_content })
      in
      Array.of_list (Layout.fit_content ~total:max_total ~gap:3 content_widths)

let pad_cell ~width text =
  let clean = Grapheme.sanitize_controls text in
  let clipped = Grapheme.truncate_to_width ~max_width:width clean in
  let w = Grapheme.display_width clipped in
  if w >= width then clipped else clipped ^ String.make (width - w) ' '

let short_workspace_path path =
  let tail =
    match String.rindex_opt path '/' with
    | Some idx when idx + 1 < String.length path ->
        String.sub path (idx + 1) (String.length path - idx - 1)
    | Some _ | None -> path
  in
  if String.length tail > short_path_tail_max_len then
    String.sub tail 0 short_path_tail_max_len ^ "\xe2\x80\xa6"
  else tail

let html_render_cache_mu = Stdlib.Mutex.create ()
let html_render_cache :
    (Theme.preset * Theme.rgb * int * int * Say.lang * string * string, rendered_line list)
    Hashtbl.t =
  Hashtbl.create 32

let html_render_cache_bytes = ref 0
let max_html_render_cache_entries = 64
let max_html_render_cache_entry_bytes = 524_288
let max_html_render_cache_total_bytes = 4 * 1024 * 1024

let effective_workspace_image_rows ~width ~image_rows =
  if width >= min_workspace_image_width then max 0 image_rows else 0

let render_lines_uncached ~(theme : Theme.t) ~width ~lang ?(search_query = "")
    ~eff_image_rows source =
  let width = max 4 width in
  let bg = Color.of_rgb theme.surface_1 in
  let pre_bg = Color.of_rgb theme.surface_0 in
  let body_st = Typography.primary ~bg theme in
  let h1_st =
    Style.make ~fg:(Color.of_rgb theme.accent) ~bg
      ~attrs:(Attr.union Attr.bold Attr.underline)
      ()
  in
  let h2_st = Typography.anchor ~bg theme in
  let h3_st = Typography.accent ~bg ~bold:true theme in
  let pre_st = Style.make ~fg:(Color.of_rgb theme.text_secondary) ~bg:pre_bg () in
  let bullet_st = Typography.primary ~bg theme in
  let th_st = Typography.anchor ~bg theme in
  let img_st = Typography.accent ~bg theme in
  let whisper_st = Typography.whisper ~bg theme in
  let sep_st = Style.make ~fg:(Color.of_rgb theme.border_subtle) ~bg () in
  let mk style text =
    let is_search_match =
      if String.equal (String.trim search_query) "" then false
      else contains_ci ~needle:search_query ~haystack:text
    in
    { text; style; is_search_match; image_part = None }
  in
  let doc = project source in
  let render_block = function
    | Heading (level, txt) ->
        let st =
          if level <= 1 then h1_st
          else if level = 2 then h2_st
          else h3_st
        in
        let prefix =
          if level <= 1 then ""
          else String.make (min 6 (max 1 level)) '#' ^ " "
        in
        let lines =
          wrap_prefixed ~width ~first_prefix:prefix
            ~cont_prefix:(String.make (Grapheme.display_width prefix) ' ')
            txt
          |> List.map (mk st)
        in
        if level <= 1 then
          let rule =
            String.concat ""
              (List.init (min width 48) (fun _ -> "\xe2\x94\x80"))
          in
          lines @ [ mk sep_st rule ]
        else lines
    | Paragraph txt -> wrap_text ~width txt |> List.map (mk body_st)
    | Preformatted raw ->
        let raw_lines = String.split_on_char '\n' raw in
        List.concat_map
          (fun ln ->
            wrap_preformatted_line ~width ~prefix:"  " ln |> List.map (mk pre_st))
          raw_lines
    | List_item (depth, txt) ->
        let indent = String.make (min 12 (max 0 depth * 2)) ' ' in
        let first_prefix = indent ^ "\xe2\x80\xa2 " in
        let cont_prefix = indent ^ "  " in
        wrap_prefixed ~width ~first_prefix ~cont_prefix txt
        |> List.map (mk bullet_st)
    | List_continuation (depth, txt) ->
        let indent = String.make (min 12 ((max 0 depth * 2) + 2)) ' ' in
        wrap_prefixed ~width ~first_prefix:indent ~cont_prefix:indent txt
        |> List.map (mk bullet_st)
    | Table rows ->
        let widths = compute_col_widths ~max_total:width rows in
        let ncols = Array.length widths in
        if ncols = 0 then
          (* Too many columns for side-by-side table at [width]: stack each row's
             cells cleanly so no column clips past the right edge. *)
          let rule_str =
            String.concat "" (List.init (max 1 width) (fun _ -> "\xe2\x94\x80"))
          in
          List.concat_map
            (fun cells ->
              let is_hdr = List.exists (fun (c : cell) -> c.heading) cells in
              let st = if is_hdr then th_st else body_st in
              let cell_lines =
                List.concat_map
                  (fun (c : cell) ->
                    wrap_prefixed ~width ~first_prefix:"\xe2\x94\x82 "
                      ~cont_prefix:"  " c.text
                    |> List.map (mk st))
                  cells
              in
              mk sep_st rule_str :: cell_lines)
            rows
        else
          let sep = " \xe2\x94\x82 " in
          let rule_str =
            Array.to_list widths
            |> List.map (fun w ->
                   String.concat "" (List.init w (fun _ -> "\xe2\x94\x80")))
            |> String.concat "\xe2\x94\x80\xe2\x94\xbc\xe2\x94\x80"
          in
          List.concat_map
            (fun cells ->
              let is_hdr =
                List.exists (fun (c : cell) -> c.heading) cells
              in
              let padded =
                List.init ncols (fun i ->
                    let txt =
                      match List.nth_opt cells i with
                      | Some c -> c.text
                      | None -> ""
                    in
                    pad_cell ~width:widths.(i) txt)
              in
              let row_line =
                mk (if is_hdr then th_st else body_st) (String.concat sep padded)
              in
              if is_hdr then [ row_line; mk sep_st rule_str ] else [ row_line ])
            rows
    | Image img ->
        let ko = Say.equal_lang lang Say.Lang_ko in
        let lbl =
          if ko && String.equal img.label "Image" then "이미지"
          else if ko && String.equal img.label "Graphic" then "그래픽"
          else img.label
        in
        let detail =
          match img.source with
          | Embedded_data { mime; bytes_len } ->
              if ko then
                Printf.sprintf "내장 이미지 (%s, %dB)" mime bytes_len
              else Printf.sprintf "embedded image (%s, %dB)" mime bytes_len
          | Embedded_svg svg ->
              if ko then
                Printf.sprintf "내장 SVG (%dB)" (String.length svg)
              else Printf.sprintf "embedded SVG (%dB)" (String.length svg)
          | Workspace_media { path } ->
              let short = short_workspace_path path in
              if ko then Printf.sprintf "워크스페이스 이미지 (%s)" short
              else Printf.sprintf "workspace image (%s)" short
          | Unavailable reason -> reason
        in
        let caption_lines =
          wrap_text ~width (Printf.sprintf "\xe2\x96\xa7 %s \xc2\xb7 %s" lbl detail)
          |> List.map (mk img_st)
        in
        (match img.source with
        | Workspace_media { path } when eff_image_rows > 0 ->
            let rows : Cell_grid.document_image_rows =
              {
                Cell_grid.source =
                  Cell_grid.Retained_image { path; mime_type = None };
                count = eff_image_rows;
              }
            in
            let fallback_text =
              if ko then "이미지를 불러오는 중\xe2\x80\xa6"
              else "Loading image\xe2\x80\xa6"
            in
            let first_slot_text =
              Grapheme.truncate_to_width ~max_width:width fallback_text
            in
            let slot_lines =
              List.init eff_image_rows (fun index ->
                  {
                    text = (if index = 0 then first_slot_text else "");
                    style = whisper_st;
                    is_search_match = false;
                    image_part = Some { Cell_grid.rows; index; left_inset = 0 };
                  })
            in
            caption_lines @ slot_lines
        | Workspace_media _ | Embedded_data _ | Embedded_svg _ | Unavailable _ ->
            caption_lines)
  in
  let rendered =
    doc.blocks
    |> List.concat_map (fun b -> render_block b @ [ mk body_st "" ])
  in
  match rendered with
  | [] ->
      (* Do not fall back to raw source (which could leak stripped <script>/<style> markup). *)
      let empty_msg =
        Say.resolve lang
          (Say.make ~ko:"(표시할 HTML 본문이 없습니다)"
             ~en:"(No visible HTML content)")
      in
      [ mk sep_st empty_msg ]
  | _ -> rendered

let render_lines ~(theme : Theme.t) ~width ~lang ?(search_query = "")
    ?(image_rows = default_workspace_image_rows) source =
  let width = max 4 width in
  let eff_image_rows = effective_workspace_image_rows ~width ~image_rows in
  let src_bytes = String.length source in
  if src_bytes > max_html_render_cache_entry_bytes then
    render_lines_uncached ~theme ~width ~lang ~search_query ~eff_image_rows
      source
  else
    let key =
      ( theme.Theme.preset
      , theme.Theme.surface_1
      , width
      , eff_image_rows
      , lang
      , search_query
      , source )
    in
    match
      Stdlib.Mutex.protect html_render_cache_mu (fun () ->
          Hashtbl.find_opt html_render_cache key)
    with
    | Some hit -> hit
    | None ->
        let rendered =
          render_lines_uncached ~theme ~width ~lang ~search_query
            ~eff_image_rows source
        in
        Stdlib.Mutex.protect html_render_cache_mu (fun () ->
            if
              Hashtbl.length html_render_cache >= max_html_render_cache_entries
              || !html_render_cache_bytes + src_bytes
                 > max_html_render_cache_total_bytes
            then begin
              Hashtbl.clear html_render_cache;
              html_render_cache_bytes := 0
            end;
            if not (Hashtbl.mem html_render_cache key) then
              html_render_cache_bytes := !html_render_cache_bytes + src_bytes;
            Hashtbl.replace html_render_cache key rendered);
        rendered

let workspace_image_anchors (lines : rendered_line list) =
  let rec loop idx acc = function
    | [] -> List.rev acc
    | (ln : rendered_line) :: rest -> (
        match ln.image_part with
        | Some
            {
              rows =
                {
                  source = Cell_grid.Retained_image { path; mime_type = _ };
                  count;
                };
              index = 0;
              left_inset = _;
            } ->
            loop (idx + 1)
              ({ path; start_line = idx; rows = count } :: acc)
              rest
        | Some
            {
              rows =
                {
                  source =
                    ( Cell_grid.Mermaid _
                    | Cell_grid.Pele_scene _
                    | Cell_grid.Embedded_png _
                    | Cell_grid.Retained_png _
                    | Cell_grid.Retained_image _ );
                  count = _;
                };
              index = _;
              left_inset = _;
            }
        | None ->
            loop (idx + 1) acc rest)
  in
  loop 0 [] lines

let search_match_lines ~theme ~width ~lang
    ?(image_rows = default_workspace_image_rows) ~query source =
  let lines =
    render_lines ~theme ~width ~lang ~search_query:query ~image_rows source
  in
  let out = ref [] in
  List.iteri
    (fun idx (ln : rendered_line) ->
      if ln.is_search_match then out := idx :: !out)
    lines;
  List.rev !out

let draw_line grid ~(rect : Rect.t) ?style_override (ln : rendered_line) =
  if not (Rect.is_empty rect) then begin
    let row_rect = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:1 in
    let style = Option.value style_override ~default:ln.style in
    Cell_grid.fill_rect ~clip:row_rect grid ~rect:row_rect ~style ();
    ignore
      (Cell_grid.put_text ~clip:row_rect grid ~x:rect.x ~y:rect.y ~style
         (Grapheme.truncate_to_width ~max_width:rect.w ln.text));
    Option.iter
      (Cell_grid.register_document_image_part grid ~rect:row_rect)
      ln.image_part
  end

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang ?(scroll = 0)
    ?(clamp_scroll = true) ?(search_query = "") ?active_match_line
    ?(image_rows = default_workspace_image_rows) source =
  if Rect.is_empty rect then 0
  else
    let lines =
      render_lines ~theme ~width:rect.w ~lang ~search_query ~image_rows source
    in
    let total = List.length lines in
    let skip =
      if clamp_scroll then
        let max_scroll = max 0 (total - max 1 rect.h) in
        min max_scroll (max 0 scroll)
      else max 0 scroll
    in
    let arr = Array.of_list lines in
    let show = min rect.h (max 0 (total - skip)) in
    let match_bg = Color.of_rgb theme.selection_bg in
    let active_bg = Color.of_rgb theme.accent in
    let active_fg = Color.of_rgb theme.surface_0 in
    for i = 0 to show - 1 do
      let idx = skip + i in
      let ln = arr.(idx) in
      let y = rect.y + i in
      let row_rect = Rect.make ~x:rect.x ~y ~w:rect.w ~h:1 in
      let style =
        match active_match_line with
        | Some am when Int.equal am idx && ln.is_search_match ->
            Style.make ~fg:active_fg ~bg:active_bg ~attrs:Attr.bold ()
        | Some _ | None ->
            if ln.is_search_match then
              {
                ln.style with
                bg = match_bg;
                attrs = Attr.union ln.style.attrs Attr.bold;
              }
            else ln.style
      in
      draw_line grid ~rect:row_rect ~style_override:style ln
    done;
    total
