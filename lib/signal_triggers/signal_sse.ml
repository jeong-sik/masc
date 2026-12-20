let max_line_bytes = 262_144
let max_data_bytes = 262_144
let max_retry_ms = 300_000
let max_id_length = 4096
let default_name = "message"

type data = Json of Yojson.Safe.t | Text of string
type event = { name : string; id : string option; data : data }
type drop_reason = Data_too_long | Line_too_long
type dispatched = Event of event | Dropped of drop_reason

(* The event's data so far: its lines, newest first, with their bytes and a
   newline each; or dropped, once they passed max_data_bytes or a line past
   max_line_bytes fell in the event. *)
type gathered = Lines of { lines : string list; bytes : int } | Gave_up of drop_reason

(* WHATWG event stream interpretation: an [id] field sets the id buffer,
   and the last event id takes it when an event is dispatched. An empty
   id is no id ([None]): WHATWG sends no Last-Event-ID for it. *)
type parser = {
  last_event_id : string option;
  id_buffer : string option;
  retry_ms : int option;
  name : string;
  gathered : gathered;
}

let no_data = Lines { lines = []; bytes = 0 }
let parser = { last_event_id = None; id_buffer = None; retry_ms = None; name = default_name; gathered = no_data }
let last_event_id parser = parser.last_event_id
let retry_ms parser = parser.retry_ms
let reset_event parser = { parser with id_buffer = parser.last_event_id; name = default_name; gathered = no_data }

let give_up reason parser =
  match parser.gathered with
  | Gave_up _ -> parser
  | Lines _ -> { parser with gathered = Gave_up reason }

(* str.rstrip("\r\n") *)
let without_line_end line =
  let rec stop index = if index > 0 && (Char.equal line.[index - 1] '\r' || Char.equal line.[index - 1] '\n') then stop (index - 1) else index in
  String.sub line 0 (stop (String.length line))

let is_printable_ascii byte = Char.code byte >= 0x20 && Char.code byte <= 0x7E

let is_ascii_digit = function '0' .. '9' -> true | _ -> false

(* min(max_retry_ms, int(digits)), one digit at a time: past the cap the
   value only grows, so it stays at the cap. Any number of digits. *)
let decimal_base = 10
let add_digit value digit = min max_retry_ms ((value * decimal_base) + Char.code digit - Char.code '0')

let field_and_value line =
  match String.index_opt line ':' with
  | None -> (line, "")
  | Some colon ->
    let value = String.sub line (colon + 1) (String.length line - colon - 1) in
    (String.sub line 0 colon, if String.starts_with ~prefix:" " value then String.sub value 1 (String.length value - 1) else value)

let dispatch parser =
  let parser = { parser with last_event_id = parser.id_buffer } in
  let next = { parser with name = default_name; gathered = no_data } in
  match parser.gathered with
  | Gave_up reason -> (next, Some (Dropped reason))
  | Lines { lines = []; bytes = _ } -> (next, None)
  | Lines { lines; bytes = _ } ->
    let joined = String.concat "\n" (List.rev lines) in
    let data = match Signal_json.of_string joined with Ok value -> Json value | Error _ -> Text joined in
    (next, Some (Event { name = parser.name; id = parser.last_event_id; data }))

let feed_line parser raw =
  let line = without_line_end (Signal_text.decode_replace raw) in
  if String.length line = 0 then dispatch parser
  else if Char.equal line.[0] ':' then (parser, None)
  else
    match field_and_value line with
    | "event", value -> ({ parser with name = (if String.length value = 0 then default_name else value) }, None)
    | "data", value -> (
      match parser.gathered with
      | Gave_up _ -> (parser, None)
      | Lines { lines; bytes } ->
        let bytes = bytes + String.length value + 1 in
        if bytes > max_data_bytes then (give_up Data_too_long parser, None)
        else ({ parser with gathered = Lines { lines = value :: lines; bytes } }, None))
    | "id", value when String.length value <= max_id_length && String.for_all is_printable_ascii value ->
      ({ parser with id_buffer = (if String.length value = 0 then None else Some value) }, None)
    | "retry", value when String.length value > 0 && String.for_all is_ascii_digit value ->
      ({ parser with retry_ms = Some (String.fold_left add_digit 0 value) }, None)
    | _, _ -> (parser, None)

(* One connection's framing. Only that connection feeds it, in order, so
   it changes in place. The line so far is kept in a Buffer: one byte held
   for each byte read. *)
type decoder = {
  mutable parser : parser;
  held : Buffer.t;  (* the line so far, or before the BOM check the connection's first bytes *)
  mutable skipping_long : bool;
  mutable pending_cr : bool;
  mutable bom_checked : bool;
}

let first_line_bytes = 256

(* A new connection drops the event the last one cut, its id line too. *)
let decoder parser =
  { parser = reset_event parser;
    held = Buffer.create first_line_bytes;
    skipping_long = false;
    pending_cr = false;
    bom_checked = false }

let decoder_parser decoder = decoder.parser
let bom = "\xef\xbb\xbf"

(* A line past the limit may have grown the buffer: give its memory back. *)
let drop_long_line decoder reason =
  Buffer.reset decoder.held;
  decoder.parser <- give_up reason decoder.parser

let rec next_line_end view index =
  if index >= String.length view then None
  else match view.[index] with '\r' | '\n' -> Some index | _ -> next_line_end view (index + 1)

let lines decoder view start =
  let length = String.length view in
  let rec go index found =
    if index >= length then List.rev found
    else
      match next_line_end view index with
      | None ->
        let rest = length - index in
        if decoder.skipping_long then ()
        else if Buffer.length decoder.held + rest > max_line_bytes then begin
          drop_long_line decoder Line_too_long;
          decoder.skipping_long <- true
        end
        else Buffer.add_substring decoder.held view index rest;
        List.rev found
      | Some stop ->
        let next, pending_cr =
          if Char.equal view.[stop] '\n' then (stop + 1, false)
          else if stop + 1 < length && Char.equal view.[stop + 1] '\n' then (stop + 2, false)
          else (stop + 1, stop + 1 = length) in
        decoder.pending_cr <- pending_cr;
        if decoder.skipping_long then begin
          decoder.skipping_long <- false;
          go next found
        end
        else if Buffer.length decoder.held + (stop - index) > max_line_bytes then begin
          drop_long_line decoder Line_too_long;
          go next found
        end
        else begin
          Buffer.add_substring decoder.held view index (stop - index);
          let line = Buffer.contents decoder.held in
          Buffer.clear decoder.held;
          let parser, outcome = feed_line decoder.parser line in
          decoder.parser <- parser;
          go next (match outcome with Some outcome -> outcome :: found | None -> found)
        end in
  let start = if decoder.pending_cr && start < length && Char.equal view.[start] '\n' then start + 1 else start in
  decoder.pending_cr <- false;
  go start []

let feed decoder data =
  if String.length data = 0 then []
  else if decoder.bom_checked then lines decoder data 0
  else begin
    let start = Buffer.contents decoder.held ^ data in
    if String.length start < String.length bom && String.starts_with ~prefix:start bom then begin
      Buffer.add_string decoder.held data;
      []
    end
    else begin
      Buffer.clear decoder.held;
      decoder.bom_checked <- true;
      lines decoder start (if String.starts_with ~prefix:bom start then String.length bom else 0)
    end
  end

let event_fields (event : event) =
  [ ("event", `String event.name); ("id", match event.id with Some id -> `String id | None -> `Null) ]
  @
  match event.data with
  | Json value -> [ ("format", `String "json"); ("data", value) ]
  | Text text -> [ ("format", `String "text"); ("text", `String text) ]

type event_filter = string

let event_filter name = if String.length name = 0 then None else Some name

let signal ~url ~filter (event : event) =
  match filter with
  | Some name when not (String.equal name event.name) -> None
  | Some _ | None -> Some (Signal_kind.Sse, ("url", `String url) :: event_fields event)
