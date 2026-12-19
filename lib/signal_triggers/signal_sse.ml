let max_line_bytes = 262_144
let max_data_bytes = 262_144
let max_retry_ms = 300_000
let max_id_length = 4096
let default_name = "message"

type data = Json of Yojson.Safe.t | Text of string
type event = { name : string; id : string option; data : data }

(* The event's data so far: its lines, newest first, with their bytes and a
   newline each; or dropped, once they passed max_data_bytes or a line past
   max_line_bytes fell in the event. *)
type gathered = Lines of { lines : string list; bytes : int } | Dropped

type parser = { last_event_id : string option; retry_ms : int option; name : string; gathered : gathered }

let no_data = Lines { lines = []; bytes = 0 }
let parser = { last_event_id = None; retry_ms = None; name = default_name; gathered = no_data }
let last_event_id parser = parser.last_event_id
let retry_ms parser = parser.retry_ms
let reset_event parser = { parser with name = default_name; gathered = no_data }
let mark_oversized parser = { parser with gathered = Dropped }

(* str.rstrip("\r\n") *)
let without_line_end line =
  let rec stop index = if index > 0 && (Char.equal line.[index - 1] '\r' || Char.equal line.[index - 1] '\n') then stop (index - 1) else index in
  String.sub line 0 (stop (String.length line))

let is_printable_ascii byte = Char.code byte >= 0x20 && Char.code byte <= 0x7E

let is_ascii_digit = function '0' .. '9' -> true | _ -> false

(* min(max_retry_ms, int(digits)), one digit at a time: past the cap the
   value only grows, so it stays at the cap. Any number of digits. *)
let add_digit value digit = min max_retry_ms ((value * 10) + Char.code digit - Char.code '0')

let field_and_value line =
  match String.index_opt line ':' with
  | None -> (line, "")
  | Some colon ->
    let value = String.sub line (colon + 1) (String.length line - colon - 1) in
    (String.sub line 0 colon, if String.starts_with ~prefix:" " value then String.sub value 1 (String.length value - 1) else value)

let dispatch parser =
  match parser.gathered with
  | Dropped | Lines { lines = []; bytes = _ } -> (reset_event parser, None)
  | Lines { lines; bytes = _ } ->
    let joined = String.concat "\n" (List.rev lines) in
    let data = match Signal_json.of_string joined with Ok value -> Json value | Error _ -> Text joined in
    (reset_event parser, Some { name = parser.name; id = parser.last_event_id; data })

let feed_line parser raw =
  let line = without_line_end (Signal_text.decode_replace raw) in
  if String.length line = 0 then dispatch parser
  else if Char.equal line.[0] ':' then (parser, None)
  else
    match field_and_value line with
    | "event", value -> ({ parser with name = (if String.length value = 0 then default_name else value) }, None)
    | "data", value -> (
      match parser.gathered with
      | Dropped -> (parser, None)
      | Lines { lines; bytes } ->
        let bytes = bytes + String.length value + 1 in
        ({ parser with gathered = (if bytes > max_data_bytes then Dropped else Lines { lines = value :: lines; bytes }) }, None))
    | "id", value when String.length value <= max_id_length && String.for_all is_printable_ascii value ->
      ({ parser with last_event_id = Some value }, None)
    | "retry", value when String.length value > 0 && String.for_all is_ascii_digit value ->
      ({ parser with retry_ms = Some (String.fold_left add_digit 0 value) }, None)
    | _, _ -> (parser, None)

type decoder = {
  parser : parser;
  held : string list;  (* the line so far, or before the BOM check its first bytes; newest first *)
  held_length : int;
  skipping_long : bool;
  pending_cr : bool;
  bom_checked : bool;
}

let decoder parser = { parser; held = []; held_length = 0; skipping_long = false; pending_cr = false; bom_checked = false }
let decoder_parser decoder = decoder.parser
let bom = "\xef\xbb\xbf"
let held decoder = String.concat "" (List.rev decoder.held)
let drop_held decoder = { decoder with held = []; held_length = 0 }

let rec next_line_end view index =
  if index >= String.length view then None
  else match view.[index] with '\r' | '\n' -> Some index | _ -> next_line_end view (index + 1)

let lines decoder view =
  let length = String.length view in
  let rec go index decoder events =
    if index >= length then (decoder, List.rev events)
    else
      match next_line_end view index with
      | None ->
        let rest = length - index in
        let decoder =
          if decoder.skipping_long then decoder
          else if decoder.held_length + rest > max_line_bytes then
            { (drop_held decoder) with parser = mark_oversized decoder.parser; skipping_long = true }
          else { decoder with held = String.sub view index rest :: decoder.held; held_length = decoder.held_length + rest } in
        (decoder, List.rev events)
      | Some stop ->
        let next, pending_cr =
          if Char.equal view.[stop] '\n' then (stop + 1, false)
          else if stop + 1 < length && Char.equal view.[stop + 1] '\n' then (stop + 2, false)
          else (stop + 1, stop + 1 = length) in
        let decoder = { decoder with pending_cr } in
        if decoder.skipping_long then go next { decoder with skipping_long = false } events
        else if decoder.held_length + (stop - index) > max_line_bytes then
          go next { (drop_held decoder) with parser = mark_oversized decoder.parser } events
        else begin
          let line = held decoder ^ String.sub view index (stop - index) in
          let parser, event = feed_line decoder.parser line in
          go next { (drop_held decoder) with parser } (match event with Some event -> event :: events | None -> events)
        end in
  if decoder.pending_cr && length > 0 && Char.equal view.[0] '\n' then go 1 { decoder with pending_cr = false } []
  else go 0 { decoder with pending_cr = false } []

let feed decoder data =
  if String.length data = 0 then (decoder, [])
  else if decoder.bom_checked then lines decoder data
  else begin
    let start = held decoder ^ data in
    if String.length start < String.length bom && String.starts_with ~prefix:start bom then
      ({ decoder with held = [ start ]; held_length = String.length start }, [])
    else begin
      let view =
        if String.starts_with ~prefix:bom start then String.sub start 3 (String.length start - 3) else start in
      lines { (drop_held decoder) with bom_checked = true } view
    end
  end

let event_fields (event : event) =
  [ ("event", `String event.name); ("id", match event.id with Some id -> `String id | None -> `Null) ]
  @
  match event.data with
  | Json value -> [ ("format", `String "json"); ("data", value) ]
  | Text text -> [ ("format", `String "text"); ("text", `String text) ]

let signal ~url ~filter (event : event) =
  match filter with
  | Some name when String.length name > 0 && not (String.equal name event.name) -> None
  | Some _ | None -> Some (Signal_kind.Sse, ("url", `String url) :: event_fields event)
