let keeper_turn_observation_key ~interrupt_token =
  Digest.BLAKE256.(to_hex (string interrupt_token))

let data_payload_line line =
  let line_len = String.length line in
  let line_len =
    if line_len > 0 && Char.equal line.[line_len - 1] '\r'
    then line_len - 1
    else line_len
  in
  if line_len >= 5
     && Char.equal line.[0] 'd'
     && Char.equal line.[1] 'a'
     && Char.equal line.[2] 't'
     && Char.equal line.[3] 'a'
     && Char.equal line.[4] ':'
  then
    let payload_start =
      if line_len > 5 && Char.equal line.[5] ' '
      then 6
      else 5
    in
    Some (String.sub line payload_start (line_len - payload_start))
  else if line_len = 4
     && Char.equal line.[0] 'd'
     && Char.equal line.[1] 'a'
     && Char.equal line.[2] 't'
     && Char.equal line.[3] 'a'
  then Some ""
  else None


type frame = { id : string option; data : string }
exception Frame_too_large

type decoder = {
  max_frame_bytes : int;
  mutable frame_bytes : int;
  line : Buffer.t;
  mutable first_line : bool;
  mutable skip_lf : bool;
  mutable data_rev : string list;
  mutable frame_id : string option;
  mutable event_name : string option;
}

let create_bounded_decoder ~max_frame_bytes =
  if max_frame_bytes <= 0 then invalid_arg "max_frame_bytes must be positive";
  { max_frame_bytes; frame_bytes = 0;
    line = Buffer.create 256; first_line = true; skip_lf = false;
    data_rev = []; frame_id = None; event_name = None }

let create_decoder () = create_bounded_decoder ~max_frame_bytes:max_int

let consume_line t =
  let line = Buffer.contents t.line in
  Buffer.clear t.line;
  let line =
    if t.first_line && String.starts_with ~prefix:"\239\187\191" line
    then String.sub line 3 (String.length line - 3)
    else line in
  t.first_line <- false;
  if String.equal line "" then (
    t.frame_bytes <- 0;
    let frame = match t.data_rev with
      | [] -> None
      | fields -> Some (t.event_name, {id = t.frame_id; data = String.concat "\n" (List.rev fields)}) in
    t.data_rev <- [];
    t.frame_id <- None;
    t.event_name <- None;
    frame)
  else (
    (match data_payload_line line with
     | Some data -> t.data_rev <- data :: t.data_rev
     | None ->
       let field, value = match String.index_opt line ':' with
         | None -> line, ""
         | Some colon ->
             let start = if colon + 1 < String.length line && line.[colon + 1] = ' '
               then colon + 2 else colon + 1 in
             String.sub line 0 colon, String.sub line start (String.length line - start) in
       if String.equal field "id" && not (String.contains value '\000')
       then t.frame_id <- Some value
       else if String.equal field "event" then t.event_name <- Some value);
    None)

let iter_with ~emit t chunk =
  String.iter (fun c ->
    if t.skip_lf && c = '\n' then t.skip_lf <- false
    else (
      t.skip_lf <- false;
      if t.frame_bytes >= t.max_frame_bytes then raise Frame_too_large;
      t.frame_bytes <- t.frame_bytes + 1;
      if c = '\r' || c = '\n' then (
        t.skip_lf <- c = '\r';
        match consume_line t with
        | Some (name, frame) -> emit name frame
        | None -> ())
      else Buffer.add_char t.line c)) chunk

let iter t ~on_frame chunk = iter_with ~emit:(fun _ frame -> on_frame frame) t chunk

let feed_with ~emit t chunk =
  let completed = ref [] in
  iter_with ~emit:(fun name frame -> completed := emit name frame :: !completed) t chunk;
  List.rev !completed

let feed t chunk = feed_with ~emit:(fun _ frame -> frame) t chunk
let feed_named t chunk = feed_with ~emit:(fun name frame -> name, frame) t chunk

let data_payloads_of_stream stream =
  feed (create_decoder ()) stream |> List.map (fun frame -> frame.data)

let add_header buf name value =
  Buffer.add_string buf name;
  Buffer.add_string buf ": ";
  Buffer.add_string buf value;
  Buffer.add_char buf '\n'
;;

let add_header_sub buf name s off len =
  Buffer.add_string buf name;
  Buffer.add_string buf ": ";
  Buffer.add_substring buf s off len;
  Buffer.add_char buf '\n'
;;

(* [id] is the field's text: a decimal event id, or a chat frame position
   ({!Chat_frame_position.to_sse_id}). Neither holds a line break. *)
let add_id_and_type buf ~id ?event_type () =
  Option.iter (add_header buf "id") id;
  Option.iter (add_header buf "event") event_type
;;

let add_optional_headers buf ?id ?event_type () =
  add_id_and_type buf ~id:(Option.map string_of_int id) ?event_type ()
;;

let write_event ~id ?event_type data =
  let data_len = String.length data in
  let buf = Buffer.create (data_len + 32) in
  add_id_and_type buf ~id ?event_type ();
  let rec add_lines start pos =
    if pos = data_len then add_header_sub buf "data" data start (pos - start)
    else match data.[pos] with
      | ('\r' | '\n') as newline ->
          add_header_sub buf "data" data start (pos - start);
          let next =
            if newline = '\r' && pos + 1 < data_len && data.[pos + 1] = '\n'
            then pos + 2 else pos + 1 in
          add_lines next next
      | _ -> add_lines start (pos + 1)
  in
  add_lines 0 0;
  Buffer.add_char buf '\n';
  Buffer.contents buf
;;

let retry_frame ~milliseconds = Printf.sprintf "retry: %d\n\n" milliseconds

let format_event ?id ?event_type data =
  write_event ~id:(Option.map string_of_int id) ?event_type data
;;

let format_chat_frame ?position data =
  write_event ~id:(Option.map Chat_frame_position.to_sse_id position) data
;;

let write_event_yojson ~id ?event_type json =
  let buf = Buffer.create 128 in
  add_id_and_type buf ~id ?event_type ();
  Buffer.add_string buf "data: ";
  Yojson.Safe.to_buffer buf json;
  Buffer.add_string buf "\n\n";
  Buffer.contents buf
;;

let format_event_yojson ?id ?event_type json =
  write_event_yojson ~id:(Option.map string_of_int id) ?event_type json
;;

let format_chat_frame_yojson ?position json =
  write_event_yojson ~id:(Option.map Chat_frame_position.to_sse_id position) json
;;

type encoded_json =
  { json : Yojson.Safe.t
  ; text : string
  }

let encode_json json = { json; text = Yojson.Safe.to_string json }

(* Yojson writes an object as [{"key":value,...}] with no spacing, so joining
   the fields' texts that way writes the bytes encoding the whole object
   would. *)
let encoded_object fields =
  let text_bytes =
    List.fold_left (fun bytes (_, value) -> bytes + String.length value.text) 0 fields
  in
  let buf = Buffer.create (text_bytes + 64) in
  Buffer.add_char buf '{';
  List.iteri
    (fun index (key, value) ->
      if index > 0 then Buffer.add_char buf ',';
      Yojson.Safe.to_buffer buf (`String key);
      Buffer.add_char buf ':';
      Buffer.add_string buf value.text)
    fields;
  Buffer.add_char buf '}';
  { json = `Assoc (List.map (fun (key, value) -> key, value.json) fields)
  ; text = Buffer.contents buf
  }
;;

let format_event_encoded ?id ?event_type encoded =
  let buf = Buffer.create (String.length encoded.text + 64) in
  add_optional_headers buf ?id ?event_type ();
  Buffer.add_string buf "data: ";
  Buffer.add_string buf encoded.text;
  Buffer.add_string buf "\n\n";
  Buffer.contents buf
;;

type observer_cursor = { instance_id : string; event_id : int }
type observer_reset = Instance_changed | Unscoped_cursor | Cursor_ahead
type observer_replay =
  | Fresh
  | Resumed
  | Resumed_after_gap of { missed_through : int }
  | Reset of observer_reset
type observer_handshake = { instance_id : string; replay : observer_replay }
type observer_identity = { version : string; binary_commit : string option }

let instance_header = "x-masc-sse-instance-id"
let replay_header = "x-masc-sse-replay"
let missed_through_header = "x-masc-sse-replay-missed-through"

let observer_replay_header_names = [instance_header; replay_header; missed_through_header]

let headers_named name headers =
  List.filter_map
    (fun (key, value) ->
      if String.equal (String.lowercase_ascii key) name then Some value else None)
    headers
;;

let valid_instance_id value =
  not (String.equal value "")
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
         | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.'
         | '^' | '_' | '`' | '|' | '~' -> true
         | _ -> false)
       value
;;

let observer_identity_header = "x-masc-observer-identity"
let observer_version_header = "x-masc-observer-version"
let observer_commit_header = "x-masc-observer-binary-commit"

let observer_identity_headers {version; binary_commit} =
  if valid_instance_id version && Option.fold ~none:true ~some:valid_instance_id binary_commit then
    [observer_identity_header, "v1"; observer_version_header, version]
    @ (match binary_commit with Some commit -> [observer_commit_header, commit] | None -> [])
  else []
;;

let decode_observer_identity headers =
  match headers_named observer_identity_header headers,
        headers_named observer_version_header headers,
        headers_named observer_commit_header headers with
  | [], [], [] -> Ok None
  | ["v1"], [version], commits when valid_instance_id version ->
      (match commits with
       | [] -> Ok (Some {version; binary_commit = None})
       | [commit] when valid_instance_id commit ->
           Ok (Some {version; binary_commit = Some commit})
       | _ -> Error "Invalid observer binary identity")
  | _ -> Error "Incomplete or ambiguous observer identity"
;;

let observer_cursor_headers = function
  | None -> []
  | Some { instance_id; event_id } ->
    [ instance_header, instance_id; "last-event-id", string_of_int event_id ]
;;

let negotiate_observer ~instance_id ~current_event_id ~headers ~last_event_id =
  let replay, cursor =
    match last_event_id, headers_named instance_header headers with
    | None, _ -> Fresh, None
    | Some _, [] | Some _, _ :: _ :: _ -> Reset Unscoped_cursor, None
    | Some event_id, [ requested ]
      when String.equal requested instance_id && event_id > current_event_id ->
      Reset Cursor_ahead, None
    | Some event_id, [ requested ] when String.equal requested instance_id ->
      Resumed, Some event_id
    | Some _, [ _ ] -> Reset Instance_changed, None
  in
  { instance_id; replay }, cursor
;;

let observer_after_replay handshake ~missed_through =
  match handshake.replay, missed_through with
  | Resumed, Some missed_through ->
    { handshake with replay = Resumed_after_gap { missed_through } }
  | Resumed, None
  | (Fresh | Resumed_after_gap _ | Reset _), (Some _ | None) -> handshake
;;

let observer_response_headers { instance_id; replay } =
  let replay =
    match replay with
    | Fresh -> [ replay_header, "fresh" ]
    | Resumed -> [ replay_header, "resumed" ]
    | Resumed_after_gap { missed_through } ->
      [ replay_header, "resumed-after-gap"
      ; missed_through_header, string_of_int missed_through ]
    | Reset Instance_changed -> [ replay_header, "reset-instance-changed" ]
    | Reset Unscoped_cursor -> [ replay_header, "reset-unscoped-cursor" ]
    | Reset Cursor_ahead -> [ replay_header, "reset-cursor-ahead" ]
  in
  (instance_header, instance_id) :: replay
;;

let decode_observer_response headers =
  let instances = headers_named instance_header headers in
  let replays = headers_named replay_header headers in
  let gaps = headers_named missed_through_header headers in
  match instances, replays, gaps with
  | (_ :: _ :: _, _, _) | (_, _ :: _ :: _, _) | (_, _, _ :: _ :: _) ->
    Error "Duplicate observer replay response header"
  | [ instance_id ], [ replay ], gaps when valid_instance_id instance_id ->
    let replay =
      match replay, gaps with
      | "fresh", [] -> Ok Fresh
      | "resumed", [] -> Ok Resumed
      | "resumed-after-gap", [ gap ] ->
        (match int_of_string_opt gap with
         | Some missed_through when missed_through > 0 ->
           Ok (Resumed_after_gap { missed_through })
         | Some _ | None -> Error "Observer replay gap without a positive missed-through id")
      | "reset-instance-changed", [] -> Ok (Reset Instance_changed)
      | "reset-unscoped-cursor", [] -> Ok (Reset Unscoped_cursor)
      | "reset-cursor-ahead", [] -> Ok (Reset Cursor_ahead)
      | "resumed-after-gap", [] -> Error "Observer replay gap without a positive missed-through id"
      | ("fresh" | "resumed" | "reset-instance-changed" | "reset-unscoped-cursor" | "reset-cursor-ahead"), [ _ ] ->
        Error "Unexpected observer replay gap"
      | _ -> Error "Unknown observer replay response"
    in
    Result.map (fun replay -> { instance_id; replay }) replay
  | _ ->
    Error "Incomplete observer instance/replay response"
;;

type observer_validation_error =
  | Retry_without_cursor of observer_cursor * string
  | Invalid_observer_response of string

let validate_observer_response ~(cursor : observer_cursor option) headers =
  let invalid detail = Error (Invalid_observer_response detail) in
  let retry_without_cursor detail =
    match cursor with
    | Some requested -> Error (Retry_without_cursor (requested, detail))
    | None -> invalid detail
  in
  match decode_observer_response headers with
  | Error detail -> retry_without_cursor detail
  | Ok ({ instance_id; replay = Resumed } as handshake) ->
    (match cursor with
     | Some requested when String.equal requested.instance_id instance_id -> Ok handshake
     | Some _ | None -> invalid "Observer resumed without a matching cursor and replay range")
  | Ok ({ instance_id; replay = Resumed_after_gap { missed_through } } as handshake) ->
    (match cursor with
     | Some requested
       when String.equal requested.instance_id instance_id && missed_through > requested.event_id ->
       Ok handshake
     | Some _ | None -> invalid "Observer resumed without a matching cursor and replay range")
  | Ok ({ replay = Fresh; _ } as handshake) ->
    (match cursor with
     | None -> Ok handshake
     | Some _ -> invalid "Observer reported a fresh stream for a requested cursor")
  | Ok ({ instance_id; replay = Reset Instance_changed } as handshake) ->
    (match cursor with
     | Some requested when not (String.equal requested.instance_id instance_id) -> Ok handshake
     | Some _ | None -> invalid "Observer reported an instance change without a changed requested instance")
  | Ok ({ instance_id; replay = Reset Cursor_ahead } as handshake) ->
    (match cursor with
     | Some requested when String.equal requested.instance_id instance_id -> Ok handshake
     | Some _ | None -> invalid "Observer reset a future cursor without its requested instance")
  | Ok { replay = Reset Unscoped_cursor; _ } ->
    retry_without_cursor "Observer reported an unscoped cursor for a scoped request"
;;
