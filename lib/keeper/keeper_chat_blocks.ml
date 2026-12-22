(** Parser of assistant reply text into rich chat blocks, and their JSON
    codec. The interface says who reads the blocks. *)

type reasoning_visibility_field = Content_withheld | Redacted
type reasoning_visibility_error = Invalid_visibility_flag | Duplicate_visibility_flag

let reasoning_visibility_of_fields field fields =
  let key = match field with Content_withheld -> "content_withheld" | Redacted -> "redacted" in
  match List.filter_map (fun (name, value) -> if String.equal name key then Some value else None) fields with
  | [] -> Ok false
  | [`Bool value] -> Ok value
  | [_] -> Error Invalid_visibility_flag
  | _ :: _ :: _ -> Error Duplicate_visibility_flag
;;

type image_block = {
  src : string;
  cap : string option;
  mime_type : string option;
}

type link_block = {
  url : string;
  title : string;
  meta : string;
}

type text_block = { html : string }

type list_block = { items : string list }

type callout_severity =
  | Severity_info
  | Severity_warn
  | Severity_bad

let callout_severity_to_string = function
  | Severity_info -> "info"
  | Severity_warn -> "warn"
  | Severity_bad -> "bad"

let callout_severity_of_string = function
  | "info" -> Some Severity_info
  | "warn" -> Some Severity_warn
  | "bad" -> Some Severity_bad
  | _ -> None

type callout_block = {
  severity : callout_severity option;
  html : string;
}

type table_cell =
  | Cell_text of string
  | Cell_value of {
      v : string;
      num : bool option;
      muted : bool option;
    }

type table_block = {
  head : table_cell list;
  rows : table_cell list list;
}

type code_block = {
  cap : string option;
  html : string;
  source : string option;
}

type mermaid_block = {
  source : string;
  caption : string option;
}

type svg_block = {
  svg : string;
  cap : string option;
}

type voice_block = {
  secs : float option;
  wave : float list option;
  via : string option;
  size : string option;
  transcript : string option;
  src : string option;
}

type attach_block = {
  name : string;
  dims : string option;
  src : string option;
  svg : string option;
  ph : string option;
  via : string option;
  size : string option;
  data : string option;
  mime_type : string option;
  size_bytes : int option;
  kind : string option;
}

type fusion_block = {
  board_post_id : string;
  run_id : string;
}

type status_kind =
  | Continuation_checkpoint
  | Awaiting_gate_approval
[@@deriving enumerate]

type status_block = { kind : status_kind }

let status_kind_connector_text = function
  | Continuation_checkpoint ->
    "작업이 체크포인트에 저장되었습니다. 다음 주기에 이어서 처리합니다."
  | Awaiting_gate_approval ->
    "승인 대기: 외부 작업을 실행하기 전에 확인이 필요합니다."
;;

type connector_projection =
  | Connector_text of string
  | Connector_status of status_block
  | Connector_no_visible_reply

let connector_delivery ~turn_outcome ~reply =
  let text =
    match reply with
    | Some body when String.trim body <> "" -> reply
    | Some _ | None -> None
  in
  let body, media = Connector_laws.reply_plan turn_outcome text in
  let projection =
    match body with
    | Connector_laws.Answer_text value -> Connector_text value
    | Show_checkpoint -> Connector_status { kind = Continuation_checkpoint }
    | Show_approval -> Connector_status { kind = Awaiting_gate_approval }
    | No_body -> Connector_no_visible_reply
  in
  projection, media
;;

let connector_projection ~turn_outcome ~reply =
  fst (connector_delivery ~turn_outcome ~reply)
;;

type trace_tool_status =
  | Trace_tool_pending
  | Trace_tool_ok
  | Trace_tool_err
[@@deriving enumerate]

type trace_step =
  | Trace_think of {
      text : string;
      content_withheld : bool;
      ts : string option;
      agent_core_block_index : int option;
    }
  | Trace_reason of {
      text : string;
      detail : string option;
      ts : string option;
    }
  | Trace_tool of {
      name : string;
      tool_call_id : string option;
      execution_id : Ids.Execution_id.t option;
      status : trace_tool_status option;
      dur : string option;
      args : Yojson.Safe.t option;
      result : Yojson.Safe.t option;
      ts : string option;
      agent_core_block_index : int option;
    }

type trace_block =
  { trace : trace_step list
  ; omitted : int
  }

type thinking_block = {
  content : string;
  redacted : bool;
}

type chart_kind =
  | Chart_line
  | Chart_bar
  | Chart_area
  | Chart_pie

let chart_kind_to_string = function
  | Chart_line -> "line"
  | Chart_bar -> "bar"
  | Chart_area -> "area"
  | Chart_pie -> "pie"
;;

let chart_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "line" -> Some Chart_line
  | "bar" -> Some Chart_bar
  | "area" -> Some Chart_area
  | "pie" -> Some Chart_pie
  | _ -> None
;;

type chart_series = {
  label : string;
  color : string option;
  values : float list;
}

type chart_block = {
  chart_type : chart_kind option;
  title : string;
  series : chart_series list;
  labels : string list option;
  x_label : string option;
  y_label : string option;
  y_max : float option;
}

let unlabelled index = Printf.sprintf "#%d" (index + 1)

let chart_categories (chart : chart_block) =
  match chart.labels with
  | Some labels -> labels
  | None ->
    let count = List.fold_left (fun n (s : chart_series) ->
      Int.max n (List.length s.values)) 0 chart.series in
    List.init count unlabelled
;;

let pie_slices (chart : chart_block) =
  let slices =
    match chart.series with
    | [ { values = (_ :: _ :: _) as values; _ } ] ->
      let labels = Array.of_list (Option.value chart.labels ~default:[]) in
      List.mapi (fun i value ->
        (if i < Array.length labels then labels.(i) else unlabelled i), value) values
    | series ->
      List.map (fun (s : chart_series) ->
        s.label, List.fold_left (fun sum point -> sum +. Float.max 0. point) 0. s.values)
        series
  in
  List.filter (fun (_, value) -> value > 0.) slices
;;

type chat_block =
  | Text of text_block
  | Heading of text_block
  | Unordered_list of list_block
  | Callout of callout_block
  | Table of table_block
  | Code of code_block
  | Mermaid of mermaid_block
  | Chart of chart_block
  | Svg of svg_block
  | Voice of voice_block
  | Attach of attach_block
  | Image of image_block
  | Link of link_block
  | Fusion of fusion_block
  | Status of status_block
  | Trace of trace_block
  | Thinking of thinking_block

let escape_html raw =
  raw
  |> String.split_on_char '&'
  |> String.concat "&amp;"
  |> String.split_on_char '<'
  |> String.concat "&lt;"
  |> String.split_on_char '>'
  |> String.concat "&gt;"
  |> String.split_on_char '"'
  |> String.concat "&quot;"
  |> String.split_on_char '\''
  |> String.concat "&#39;"
;;

let redact_escaped_text ~redact html =
  let stored = redact html in
  if not (String.contains stored '&') then stored
  else
    (* Reverse [escape_html] in order, ampersand last: [&amp;lt;] is
       the literal text [&lt;] on the timeline. Never parse tags. *)
    let text =
      let open String_util in
      stored
      |> replace_substring ~needle:"&#39;" ~by:"'"
      |> replace_substring ~needle:"&quot;" ~by:"\""
      |> replace_substring ~needle:"&gt;" ~by:">"
      |> replace_substring ~needle:"&lt;" ~by:"<"
      |> replace_substring ~needle:"&amp;" ~by:"&"
    in
    if String.equal text stored then stored
    else
      let masked = redact text in
      if String.equal text masked then stored else escape_html masked
;;

let image_extensions = [ "png"; "jpg"; "jpeg"; "gif"; "webp"; "svg" ];;

let path_extension pathname =
  match String.rindex_opt pathname '.' with
  | None -> ""
  | Some i ->
    let ext = String.sub pathname (i + 1) (String.length pathname - i - 1) in
    String.lowercase_ascii ext
;;

(* [Uri.of_string], [Uri.path], [Uri.host] and [path_extension] are total —
   Uri parses arbitrary strings without raising — so the previous [try]
   wrappers around these helpers guarded nothing they could name. *)
let is_image_url url =
  let uri = Uri.of_string url in
  let path = Uri.path uri in
  List.mem (path_extension path) image_extensions
;;

let hostname_title url =
  let uri = Uri.of_string url in
  let host = Option.value (Uri.host uri) ~default:url in
  let host =
    if String.length host > 4 && String.starts_with ~prefix:"www." host
    then String.sub host 4 (String.length host - 4)
    else host
  in
  if host = "" then url else host
;;

let standalone_url_re =
  Re.Pcre.re ~flags:[ `CASELESS ] "^https?://\\S+$" |> Re.compile |> Re.execp
;;

let is_http_url url =
  match Uri.scheme (Uri.of_string url) with
  | Some "http" | Some "https" -> true
  | _ -> false
;;

type dropped_http_url_reason =
  | Missing_scheme
  | Unsupported_scheme of string
  | Invalid_authority

let dropped_http_url_reason_to_string = function
  | Missing_scheme -> "missing_scheme"
  | Invalid_authority -> "invalid_authority"
  | Unsupported_scheme scheme -> "unsupported_scheme:" ^ scheme
;;

let redacted_http_url_opt ?on_drop url =
  let url = Observability_redact.redact_text url in
  let drop reason =
    Option.iter (fun f -> f reason) on_drop;
    None
  in
  let parsed = Uri.of_string url in
  match Uri.scheme parsed with
  | Some ("http" | "https") ->
    (match Uri.host parsed, Uri.userinfo parsed with
     | Some host, None when String.trim host <> "" -> Some url
     | (Some _ | None), (Some _ | None) -> drop Invalid_authority)
  | Some scheme -> drop (Unsupported_scheme scheme)
  | None -> drop Missing_scheme
;;

let opt_bool_field key = function
  | None -> []
  | Some value -> [ (key, `Bool value) ]
;;

let opt_float_field key = function
  | None -> []
  | Some value -> [ (key, `Float value) ]
;;

let opt_int_field key = function
  | None -> []
  | Some value -> [ (key, `Int value) ]
;;

let opt_json_field key = function
  | None -> []
  | Some value -> [ (key, value) ]
;;

let table_cell_text = function Cell_text text | Cell_value { v = text; _ } -> text

let table_cell_to_yojson = function
  | Cell_text value -> `String value
  | Cell_value { v; num; muted } ->
    `Assoc
      ([ ("v", `String v) ] @ opt_bool_field "num" num @ opt_bool_field "muted" muted)
;;

let trace_tool_status_to_label = function
  | Trace_tool_pending -> "pending"
  | Trace_tool_ok -> "ok"
  | Trace_tool_err -> "err"
;;

let status_kind_to_label = function
  | Continuation_checkpoint -> "continuation_checkpoint"
  | Awaiting_gate_approval -> "external_effect_pending"
;;

let status_kind_of_label s = List.find_opt (fun v -> String.equal (status_kind_to_label v) s) all_of_status_kind
;;

let trace_tool_status_of_label s = List.find_opt (fun v -> String.equal (trace_tool_status_to_label v) s) all_of_trace_tool_status
;;

let trace_status_to_yojson = function
  | None -> []
  | Some status -> [ ("status", `String (trace_tool_status_to_label status)) ]
;;

let trace_step_to_yojson = function
  | Trace_think { text; content_withheld; ts; agent_core_block_index } ->
    (* Mirrors the [Thinking { redacted }] wire rule: the flag is only emitted
       when true, and [text] is forced to "" at the boundary regardless of the
       in-memory record, so a caller-side bug cannot ship reasoning text behind
       a flag that claims the content was not carried. *)
    let wire_text = if content_withheld then "" else text in
    `Assoc
      ([ ("kind", `String "think"); ("text", `String wire_text) ]
       @ (if content_withheld then [ ("content_withheld", `Bool true) ] else [])
       @ Json_util.string_field_if_present "ts" ts
       @ opt_int_field "agent_core_block_index" agent_core_block_index)
  | Trace_reason { text; detail; ts } ->
    `Assoc
      ([ ("kind", `String "reason"); ("text", `String text) ]
       @ Json_util.string_field_if_present "detail" detail
       @ Json_util.string_field_if_present "ts" ts)
  | Trace_tool
      { name
      ; tool_call_id
      ; execution_id
      ; status
      ; dur
      ; args
      ; result
      ; ts
      ; agent_core_block_index
      } ->
    `Assoc
      ([ ("kind", `String "tool"); ("name", `String name) ]
       @ Json_util.string_field_if_present "tool_call_id" tool_call_id
       @ Json_util.string_field_if_present "execution_id"
           (Option.map Ids.Execution_id.to_string execution_id)
       @ trace_status_to_yojson status
       @ Json_util.string_field_if_present "dur" dur
       @ opt_json_field "args" args
       @ opt_json_field "result" result
       @ Json_util.string_field_if_present "ts" ts
       @ opt_int_field "agent_core_block_index" agent_core_block_index)
;;

let table_cell_of_yojson = function
  | `String value -> Some (Cell_text value)
  | `Assoc fields ->
    (match List.assoc_opt "v" fields with
     | Some (`String v) ->
       let bool_field key =
         match List.assoc_opt key fields with
         | Some (`Bool b) -> Some b
         | _ -> None
       in
       Some (Cell_value { v; num = bool_field "num"; muted = bool_field "muted" })
     | _ -> None)
  | _ -> None
;;

let list_all_map f items =
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | item :: rest ->
      (match f item with
       | None -> None
       | Some value -> loop (value :: acc) rest)
  in
  loop [] items
;;

let string_list_of_yojson = function
  | `List items ->
    list_all_map
      (function
        | `String value -> Some value
        | _ -> None)
      items
  | _ -> None
;;

let table_cells_of_yojson = function
  | `List items -> list_all_map table_cell_of_yojson items
  | _ -> None
;;

let table_rows_of_yojson = function
  | `List rows -> list_all_map table_cells_of_yojson rows
  | _ -> None
;;

let float_list_of_yojson = function
  | `List items ->
    list_all_map
      (function
        | `Float value -> Some value
        | `Int value -> Some (float_of_int value)
        | _ -> None)
      items
  | _ -> None
;;

(* A line of its own that is drawn as a link or an image. *)
let is_address trimmed = standalone_url_re trimmed && is_http_url trimmed

let line_to_block line : chat_block option =
  let trimmed = String.trim line in
  if trimmed = ""
  then None
  else if is_address trimmed
  then (
    if is_image_url trimmed
    then Some (Image { src = trimmed; cap = None; mime_type = None })
    else
      Some
        (Link
           { url = trimmed
           ; title = hostname_title trimmed
           ; meta = hostname_title trimmed
           }))
  else Some (Text { html = escape_html line })
;;

let push_text_fragment acc fragment =
  fragment
  |> String.split_on_char '\n'
  |> List.fold_left
       (fun acc line ->
          match line_to_block line with
          | None -> acc
          | Some block -> block :: acc)
       acc
;;

type markdown_replacement =
  | Inline_image of { alt : string; url : string }
  | Code_fence of { lang : string option; source : string }
  | Chart_in_progress
  | Table_rows of table_block option
  | Outline of chat_block

type markdown_span =
  { first : int
  ; stop : int
  ; replacement : markdown_replacement
  }

let markdown_span ~length meta replacement =
  let loc = Cmarkit.Meta.textloc meta in
  if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc
  then None
  else
    Some
      { first = Cmarkit.Textloc.first_byte loc
      ; stop = Int.min length (Cmarkit.Textloc.last_byte loc + 1)
      ; replacement
      }
;;

let collect_inline_images ~length doc =
  let defs = Cmarkit.Doc.defs doc in
  let inline _folder acc = function
    | Cmarkit.Inline.Image (link, meta) ->
      let url =
        match Cmarkit.Inline.Link.reference_definition defs link with
        | Some (Cmarkit.Link_definition.Def (definition, _)) ->
          Option.map fst (Cmarkit.Link_definition.dest definition)
        | Some _ | None -> None
      in
      let acc =
        match url with
        | Some url ->
          let alt =
            Cmarkit.Inline.to_plain_text
              ~break_on_soft:false
              (Cmarkit.Inline.Link.text link)
            |> List.map (String.concat "")
            |> String.concat "\n"
          in
          (match markdown_span ~length meta (Inline_image { alt; url }) with
           | Some span -> span :: acc
           | None -> acc)
        | None -> acc
      in
      Cmarkit.Folder.ret acc
    | _ -> Cmarkit.Folder.default
  in
  Cmarkit.Folder.fold_doc (Cmarkit.Folder.make ~inline ()) [] doc
;;

(* The fence's language, lower-cased: [chart] for a fence opened with
   [```Chart x]. *)
let fence_language code =
  match
    Option.bind (Cmarkit.Block.Code_block.info_string code) (fun (info, _) ->
      Cmarkit.Block.Code_block.language_of_info_string info)
  with
  | Some (tag, _) ->
    let trimmed = String.trim tag in
    if trimmed = "" then None else Some (String.lowercase_ascii trimmed)
  | None -> None
;;

let fence_source code =
  Cmarkit.Block.Code_block.code code
  |> List.map Cmarkit.Block_line.to_string
  |> String.concat "\n"
;;

let fence_is_closed code =
  match Cmarkit.Block.Code_block.layout code with
  | `Fenced { closing_fence; _ } -> Option.is_some closing_fence
  | `Indented -> false
;;

(* This cell type stores text. Preserve source Markdown whenever flattening
   it would lose a URL, an image or inline markup with its own semantics. *)
let text_cell =
  let inline _folder _acc = function
    | Cmarkit.Inline.Link _ | Cmarkit.Inline.Image _ | Cmarkit.Inline.Autolink _
    | Cmarkit.Inline.Raw_html _ | Cmarkit.Inline.Ext_math_span _
    | Cmarkit.Inline.Ext_strikethrough _ -> Cmarkit.Folder.ret false
    | _ -> Cmarkit.Folder.default
  in
  let folder = Cmarkit.Folder.make ~inline () in
  fun (value, _) ->
    if Cmarkit.Folder.fold_inline folder true value then
      Some (Cell_text (Cmarkit.Inline.to_plain_text ~break_on_soft:false value
                      |> List.map (String.concat "") |> String.concat "\n"))
    else None
;;

let table_of_markdown source =
  let width = Cmarkit.Block.Table.col_count source in
  let row cells =
    if List.length cells = width then list_all_map text_cell cells else None
  in
  let data = function
    | ((`Data cells, _), _) -> row cells
    | ((`Header _ | `Sep _), _), _ -> None
  in
  match Cmarkit.Block.Table.rows source with
  | ((`Header head, _), _) :: ((`Sep sep, _), _) :: (_ :: _ as body)
    when width > 0 && List.length sep = width ->
      Option.bind (row head) (fun head ->
        Option.map (fun rows -> { head; rows }) (list_all_map data body))
  | _ -> None
;;

let outline_block : Keeper_chat_outline.t -> chat_block = function
  | Keeper_chat_outline.Heading text -> Heading { html = escape_html text }
  | Bullets items -> Unordered_list { items = List.map escape_html items }
  | Callout { tone; text } ->
    let severity =
      match tone with
      | Info -> Severity_info
      | Warn -> Severity_warn
      | Bad -> Severity_bad
    in
    Callout { severity = Some severity; html = escape_html text }
;;

let top_level_spans ?(outline = fun _ -> None) ~length doc =
  let add acc meta replacement =
    match markdown_span ~length meta replacement with
    | Some span -> span :: acc
    | None -> acc
  in
  let rec walk acc = function
    | Cmarkit.Block.Blocks (blocks, _) -> List.fold_left walk acc blocks
    | Cmarkit.Block.Ext_table (table, meta) ->
      add acc meta (Table_rows (table_of_markdown table))
    | Cmarkit.Block.Code_block (code, meta)
    | Cmarkit.Block.Ext_math_block (code, meta) ->
      let lang = fence_language code in
      if fence_is_closed code
      then add acc meta (Code_fence { lang; source = fence_source code })
      else
        (match lang, Cmarkit.Block.Code_block.layout code with
         | Some "chart", `Fenced _ -> add acc meta Chart_in_progress
         | (Some _ | None), (`Fenced _ | `Indented) -> acc)
    | block ->
      (match outline block with
       | Some { Keeper_chat_outline.first; stop; part } ->
         { first; stop; replacement = Outline (outline_block part) } :: acc
       | None -> acc)
  in
  walk [] (Cmarkit.Doc.block doc) |> List.rev
;;

let chart_number = function
  | `Float value when Float.is_finite value -> Some value
  | `Int value ->
    let point = float_of_int value in
    (* A rounded [max_int] can exceed the native int range. *)
    if Int64.equal (Int64.of_float point) (Int64.of_int value) then Some point else None
  | _ -> None
;;

let finite_float_list_of_yojson = function
  | `List items -> list_all_map chart_number items
  | _ -> None
;;

let chart_series_of_yojson = function
  | `Assoc fields ->
    let label_opt =
      match List.assoc_opt "label" fields with
      | Some (`String s) -> Some s
      | _ -> None
    in
    let color =
      match List.assoc_opt "color" fields with
      | Some (`String s) when String.trim s <> "" -> Some s
      | _ -> None
    in
    Option.bind label_opt (fun label ->
      Option.bind (List.assoc_opt "values" fields) (fun values_json ->
        Option.bind (finite_float_list_of_yojson values_json) (fun values ->
          if values = [] then None else Some { label; color; values })))
  | _ -> None
;;

let chart_block_of_fields fields =
  let get_str key =
    match List.assoc_opt key fields with
    | Some (`String s) -> Some s
    | _ -> None
  in
  let get_first_str keys = List.find_map get_str keys in
  let y_max =
    match List.find_map (fun key -> List.assoc_opt key fields) [ "yMax"; "y_max" ] with
    | None -> Some None
    | Some value -> Option.map Option.some (chart_number value)
  in
  let chart_type_res =
    match get_first_str [ "chart_type"; "type"; "kind" ] with
    | None -> Ok None
    | Some raw ->
      (match chart_kind_of_string raw with
       | Some k -> Ok (Some k)
       | None -> Error ())
  in
  match chart_type_res, y_max with
  | Error (), _ | Ok _, None -> None
  | Ok chart_type, Some y_max ->
    Option.bind (get_str "title") (fun title ->
      Option.bind (List.assoc_opt "series" fields) (fun series_json ->
        match series_json with
        | `List items ->
          Option.bind (list_all_map chart_series_of_yojson items) (fun series ->
            if series = []
            then None
            else (
              let labels =
                match List.assoc_opt "labels" fields with
                | None -> Ok None
                | Some json ->
                  (match string_list_of_yojson json with
                   | Some xs -> Ok (Some xs)
                   | None -> Error ())
              in
              match labels with
              | Error () -> None
              | Ok labels ->
                Some
                  { chart_type
                  ; title
                  ; series
                  ; labels
                  ; x_label = get_first_str [ "xLabel"; "x_label" ]
                  ; y_label = get_first_str [ "yLabel"; "y_label" ]
                  ; y_max
                  }))
        | _ -> None))
;;

let parse_chart_fence_json source =
  match Yojson.Safe.from_string source with
  | `Assoc fields -> chart_block_of_fields fields
  | _ -> None
  | exception Yojson.Json_error _ -> None
;;

let chart_series_to_yojson { label; color; values } =
  `Assoc
    ([ ("label", `String label) ]
     @ Json_util.string_field_if_present "color" color
     @ [ ("values", `List (List.map (fun v -> `Float v) values)) ])
;;

let fenced_chat_block lang source =
  match lang with
  | Some "chart" ->
    (match parse_chart_fence_json source with
     | Some chart -> Chart chart
     | None -> Code { cap = lang; html = escape_html source; source = Some source })
  | Some tag when Diagram_fence.is_diagram tag -> Mermaid { source; caption = None }
  | Some _ | None -> Code { cap = lang; html = escape_html source; source = Some source }
;;

type visual_span =
  | Closed_chart of { first : int; stop : int; chart : chart_block option }
  | Open_chart of { first : int }
  | Pipe_table of { first : int; stop : int; table : table_block option }

let visual_spans text =
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:true text in
  top_level_spans ~length:(String.length text) doc
  |> List.filter_map (fun { first; stop; replacement } ->
    match replacement with
    | Chart_in_progress -> Some (Open_chart { first })
    | Code_fence { lang = Some "chart"; source } ->
      Some (Closed_chart { first; stop; chart = parse_chart_fence_json source })
    | Table_rows table -> Some (Pipe_table { first; stop; table })
    | Inline_image _ | Code_fence _ | Outline _ -> None)
;;

let parse ?outline text : chat_block list =
  let length = String.length text in
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:true text in
  (* Definitions and byte offsets belong to the same complete document. *)
  let spans =
    List.rev_append
      (collect_inline_images ~length doc)
      (top_level_spans ?outline ~length doc |> List.filter (fun { replacement; _ } ->
         match replacement with
         | Chart_in_progress | Table_rows None -> false
         | Inline_image _ | Table_rows (Some _) | Code_fence _ | Outline _ -> true))
    |> List.sort (fun a b -> Int.compare a.first b.first)
  in
  let acc, cursor =
    List.fold_left
      (fun (acc, cursor) { first; stop; replacement } ->
         if first < cursor || stop < first
         then acc, cursor
         else (
           let acc = push_text_fragment acc (String.sub text cursor (first - cursor)) in
           let acc =
             match replacement with
             | Inline_image { alt; url } when is_http_url url ->
               let cap = if String.trim alt = "" then None else Some alt in
               Image { src = url; cap; mime_type = None } :: acc
             | Table_rows (Some table) -> Table table :: acc
             | Outline block -> block :: acc
             | Inline_image _ | Chart_in_progress | Table_rows None ->
               push_text_fragment acc (String.sub text first (stop - first))
             | Code_fence { lang; source } -> fenced_chat_block lang source :: acc
           in
           acc, stop))
      ([], 0)
      spans
  in
  List.rev (push_text_fragment acc (String.sub text cursor (length - cursor)))
;;

let parse_text_to_blocks text = parse text

(* An address right under a list item belongs to the item, and one line of
   text cannot show it as a link. Such a part keeps its lines. *)
let parse_document text =
  let holds_address { Keeper_chat_outline.first; stop; part = _ } =
    String.sub text first (stop - first)
    |> String.split_on_char '\n'
    |> List.exists (fun line -> is_address (String.trim line))
  in
  let outline block =
    match Keeper_chat_outline.of_block text block with
    | Some span when holds_address span -> None
    | (Some _ | None) as span -> span
  in
  parse ~outline text
;;

let block_to_yojson = function
  | Text { html } ->
    `Assoc [ ("t", `String "p"); ("html", `String html) ]
  | Heading { html } ->
    `Assoc [ ("t", `String "h4"); ("html", `String html) ]
  | Unordered_list { items } ->
    `Assoc
      [ ("t", `String "ul")
      ; ("items", `List (List.map (fun item -> `String item) items))
      ]
  | Callout { severity; html } ->
    `Assoc ([ ("t", `String "callout"); ("html", `String html) ]
            @ Json_util.string_field_if_present
                "severity"
                (Option.map callout_severity_to_string severity))
  | Table { head; rows } ->
    `Assoc
      [ ("t", `String "table")
      ; ("head", `List (List.map table_cell_to_yojson head))
      ; ( "rows"
        , `List
            (List.map
               (fun row -> `List (List.map table_cell_to_yojson row))
               rows) )
      ]
  | Code { cap; html; source } ->
    let fields = [ ("t", `String "code"); ("html", `String html) ] in
    let fields =
      match cap with
      | None -> fields
      | Some c -> fields @ [ ("cap", `String c) ]
    in
    let fields =
      match source with
      | None -> fields
      | Some s -> fields @ [ ("source", `String s) ]
    in
    `Assoc fields
  | Mermaid { source; caption } ->
    `Assoc
      ([ ("t", `String "mermaid"); ("source", `String source) ]
       @ Json_util.string_field_if_present "caption" caption)
  | Chart { chart_type; title; series; labels; x_label; y_label; y_max } ->
    `Assoc
      ([ ("t", `String "chart")
       ; ("title", `String title)
       ; ("series", `List (List.map chart_series_to_yojson series))
       ]
       @ (match chart_type with
          | None -> []
          | Some kind ->
            let s = chart_kind_to_string kind in
            [ ("type", `String s) ])
       @ (match labels with
          | None -> []
          | Some xs -> [ ("labels", `List (List.map (fun s -> `String s) xs)) ])
       @ Json_util.string_field_if_present "xLabel" x_label
       @ Json_util.string_field_if_present "yLabel" y_label
       @ opt_float_field "yMax" y_max)
  | Svg { svg; cap } ->
    `Assoc ([ ("t", `String "svg"); ("svg", `String svg) ] @ Json_util.string_field_if_present "cap" cap)
  | Voice { secs; wave; via; size; transcript; src } ->
    let fields =
      [ ("t", `String "voice") ]
      @ opt_float_field "secs" secs
      @ (match wave with
         | None -> []
         | Some values -> [ ("wave", `List (List.map (fun v -> `Float v) values)) ])
      @ Json_util.string_field_if_present "via" via
      @ Json_util.string_field_if_present "size" size
      @ Json_util.string_field_if_present "transcript" transcript
      @ Json_util.string_field_if_present "src" src
    in
    `Assoc fields
  | Attach { name; dims; src; svg; ph; via; size; data; mime_type; size_bytes; kind } ->
    `Assoc
      ([ ("t", `String "attach"); ("name", `String name) ]
       @ Json_util.string_field_if_present "dims" dims
       @ Json_util.string_field_if_present "src" src
       @ Json_util.string_field_if_present "svg" svg
       @ Json_util.string_field_if_present "ph" ph
       @ Json_util.string_field_if_present "via" via
       @ Json_util.string_field_if_present "size" size
       @ Json_util.string_field_if_present "data" data
       @ Json_util.string_field_if_present "mimeType" mime_type
       @ opt_int_field "sizeBytes" size_bytes
       @ Json_util.string_field_if_present "kind" kind)
  | Image { src; cap; mime_type } ->
    `Assoc
      ([ ("t", `String "image"); ("src", `String src) ]
       @ Json_util.string_field_if_present "cap" cap
       @ Json_util.string_field_if_present "mimeType" mime_type)
  | Link { url; title; meta } ->
    `Assoc
      [ ("t", `String "link")
      ; ("url", `String url)
      ; ("title", `String title)
      ; ("meta", `String meta)
      ]
  | Fusion { board_post_id; run_id } ->
    `Assoc
      [ ("t", `String "fusion")
      ; ("board_post_id", `String board_post_id)
      ; ("run_id", `String run_id)
      ]
  | Status { kind } ->
    `Assoc
      [ ("t", `String "status")
      ; ("kind", `String (status_kind_to_label kind))
      ]
  | Trace { trace; omitted } ->
    (* [omitted] is emitted only when non-zero, so a normal turn's wire shape
       is unchanged. It states how many steps this surface did not carry — a
       shorter [trace] with no count would read as a shorter turn. *)
    `Assoc
      ([ ("t", `String "trace")
       ; ("trace", `List (List.map trace_step_to_yojson trace))
       ]
       @ (if omitted > 0 then [ ("omitted", `Int omitted) ] else []))
  | Thinking { content; redacted } ->
    (* redacted defaults to false (omitted); only emit when true so the
       common non-redacted case stays minimal and legacy decoders that do
       not know "thinking" still parse the rest of the list.

       [redacted = true] is a signature-only marker: force [content] to ""
       at the wire boundary regardless of what the in-memory record holds,
       so a caller-side bug that builds [Thinking { content = <real text>;
       redacted = true }] can never persist or transmit the reasoning text
       behind a flag that claims it was scrubbed. *)
    let wire_content = if redacted then "" else content in
    let base = [ ("t", `String "thinking"); ("content", `String wire_content) ] in
    `Assoc (if redacted then base @ [ ("redacted", `Bool true) ] else base)
;;

let blocks_to_yojson blocks = `List (List.map block_to_yojson blocks)

let block_of_yojson json : chat_block option =
  match json with
  | `Assoc fields ->
    let get_string key =
      match List.assoc_opt key fields with
      | Some (`String s) -> Some s
      | _ -> None
    in
    let get_float key =
      match List.assoc_opt key fields with
      | Some (`Float f) -> Some f
      | Some (`Int i) -> Some (float_of_int i)
      | _ -> None
    in
    let get_int key =
      match List.assoc_opt key fields with
      | Some (`Int i) -> Some i
      | _ -> None
    in
    let trace_step_of_yojson = function
      | `Assoc step_fields ->
        let get_step_string key =
          match List.assoc_opt key step_fields with
          | Some (`String s) -> Some s
          | _ -> None
        in
        let get_step_int key =
          match List.assoc_opt key step_fields with
          | Some (`Int i) -> Some i
          | _ -> None
        in
        (match get_step_string "kind" with
          | Some "think" ->
            (* "text" stays required so a payload that merely omits it is
               rejected rather than silently read as a withheld step. The
               in-memory record cannot hold text alongside the flag: a payload
               carrying both loses the text here, matching the encoder. *)
            Option.bind (get_step_string "text") (fun text ->
              match reasoning_visibility_of_fields Content_withheld step_fields with
              | Error _ -> None
              | Ok content_withheld -> Some
                (Trace_think
                   { text = (if content_withheld then "" else text)
                   ; content_withheld
                   ; ts = get_step_string "ts"
                   ; agent_core_block_index =
                       (match get_step_int "agent_core_block_index" with
                        | Some _ as v -> v
                        | None -> get_step_int "agent_coreBlockIndex")
                   }))
         | Some "reason" ->
           Option.bind (get_step_string "text") (fun text ->
             Some
               (Trace_reason
                  { text
                  ; detail = get_step_string "detail"
                  ; ts = get_step_string "ts"
                  }))
          | Some "tool" ->
            Option.bind (get_step_string "name") (fun name ->
             let status =
                match get_step_string "status" with
                | None -> None
                | Some status -> trace_tool_status_of_label status
              in
             Some
               (Trace_tool
                  { name
                  ; tool_call_id =
                      (match get_step_string "tool_call_id" with
                       | Some _ as v -> v
                       | None -> get_step_string "toolCallId")
                  ; execution_id =
                      (match get_step_string "execution_id" with
                       | Some raw when String.trim raw <> "" ->
                         Some (Ids.Execution_id.of_string raw)
                       | Some _ | None -> None)
                  ; status
                  ; dur = get_step_string "dur"
                  ; args = List.assoc_opt "args" step_fields
                  ; result = List.assoc_opt "result" step_fields
                  ; ts = get_step_string "ts"
                  ; agent_core_block_index =
                      (match get_step_int "agent_core_block_index" with
                       | Some _ as v -> v
                       | None -> get_step_int "agent_coreBlockIndex")
                  }))
         | _ -> None)
      | _ -> None
    in
    let trace_steps_of_yojson = function
      | `List items -> list_all_map trace_step_of_yojson items
      | _ -> None
    in
    (match get_string "t" with
     | Some "p" ->
       Option.map (fun html -> Text { html }) (get_string "html")
     | Some "h4" ->
       Option.map (fun html -> Heading { html }) (get_string "html")
     | Some "ul" ->
       Option.bind (List.assoc_opt "items" fields) (fun items ->
         Option.bind (string_list_of_yojson items) (fun items ->
           if items = [] then None else Some (Unordered_list { items })))
     | Some "callout" ->
       Option.bind (get_string "html") (fun html ->
         let severity =
           Option.bind (get_string "severity") callout_severity_of_string
         in
         Some (Callout { severity; html }))
     | Some "table" ->
       Option.bind (List.assoc_opt "head" fields) (fun head_json ->
         Option.bind (table_cells_of_yojson head_json) (fun head ->
           Option.bind (List.assoc_opt "rows" fields) (fun rows_json ->
             Option.map (fun rows -> Table { head; rows }) (table_rows_of_yojson rows_json))))
     | Some "code" ->
       Option.bind (get_string "html") (fun html ->
         let cap = get_string "cap" in
         let source = get_string "source" in
         Some (Code { cap; html; source }))
     | Some "mermaid" ->
       Option.bind (get_string "source") (fun source ->
         Some (Mermaid { source; caption = get_string "caption" }))
     | Some "chart" ->
       Option.map (fun chart -> Chart chart) (chart_block_of_fields fields)
     | Some "svg" ->
       Option.bind (get_string "svg") (fun svg ->
         Some (Svg { svg; cap = get_string "cap" }))
     | Some "voice" ->
       let wave =
         match List.assoc_opt "wave" fields with
         | None -> None
         | Some json -> float_list_of_yojson json
       in
       Some
         (Voice
            { secs = get_float "secs"
            ; wave
            ; via = get_string "via"
            ; size = get_string "size"
            ; transcript = get_string "transcript"
            ; src = get_string "src"
            })
     | Some "attach" ->
       Option.bind (get_string "name") (fun name ->
         Some
           (Attach
              { name
              ; dims = get_string "dims"
              ; src = get_string "src"
              ; svg = get_string "svg"
              ; ph = get_string "ph"
              ; via = get_string "via"
              ; size = get_string "size"
              ; data = get_string "data"
              ; mime_type = get_string "mimeType"
              ; size_bytes = get_int "sizeBytes"
              ; kind = get_string "kind"
              }))
     | Some "image" ->
       Option.bind (get_string "src") (fun src ->
         let cap = get_string "cap" in
         let mime_type = get_string "mimeType" in
         Some (Image { src; cap; mime_type }))
     | Some "link" ->
       Option.bind (get_string "url") (fun url ->
         Option.bind (get_string "title") (fun title ->
           let meta = Option.value (get_string "meta") ~default:title in
           Some (Link { url; title; meta })))
     | Some "fusion" ->
       (* board_post_id is the lazy-fetch key and is required (Option.bind
          rejects its absence); run_id is a display/cross-reference convenience.
          NDT-OK / sound-partial: allow — a missing run_id degrades only the
          card's run label, not identity, so "" is sound rather than a
          permissive default over unknown input (mirrors the link arm above). *)
       Option.bind (get_string "board_post_id") (fun board_post_id ->
         let run_id = Option.value (get_string "run_id") ~default:"" in
         Some (Fusion { board_post_id; run_id }))
     | Some "status" ->
       Option.bind (get_string "kind") (fun label ->
         Option.map (fun kind -> Status { kind }) (status_kind_of_label label))
     | Some "trace" ->
       Option.bind (List.assoc_opt "trace" fields) (fun trace_json ->
         Option.bind (trace_steps_of_yojson trace_json) (fun trace ->
           if trace = []
           then None
           else (
             let omitted =
               match List.assoc_opt "omitted" fields with
               | Some (`Int n) when n > 0 -> n
               | _ -> 0
             in
             Some (Trace { trace; omitted }))))
     | Some "thinking" ->
       Option.bind (get_string "content") (fun content ->
         match reasoning_visibility_of_fields Redacted fields with
         | Error _ -> None
         | Ok redacted ->
           let content = if redacted then "" else content in
           Some (Thinking { content; redacted }))
     | _ -> None)
  | _ -> None
;;

let blocks_of_yojson = function
  | `List items ->
    let blocks = List.filter_map block_of_yojson items in
    if blocks = [] then None else Some blocks
  | _ -> None

let sent_file ~name ~mime_type ~size_bytes =
  Attach
    { name; dims = None; src = None; svg = None; ph = None; via = None;
      size = None; data = None; mime_type = Some mime_type;
      size_bytes = Some size_bytes; kind = None }

let with_sent_files ?(attachment_ids = []) content = function
  | [] -> None
  | files ->
    let text = if String.trim content = "" then [] else parse_text_to_blocks content in
    let ids = Array.of_list attachment_ids in
    let reference index file =
      match file with
      | Attach data when index < Array.length ids && Result.is_ok (Attachment_store.parse_id ids.(index)) ->
        Attach { data with src = Some (Attachment_store.url_of_id ids.(index)) }
      | Attach _ | Image _ | Text _ | Heading _ | Unordered_list _ | Callout _ | Table _
      | Chart _ | Code _ | Mermaid _ | Link _ | Voice _ | Status _ | Fusion _ | Svg _
      | Trace _ | Thinking _ -> file
    in
    Some (text @ List.mapi reference files)
