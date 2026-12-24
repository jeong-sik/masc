let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

(* 16 bytes in strict base64: 22 digits, the last holding 4 bits that are not
   checked, then two pads. *)
let key_digits = 22
let key_padding = "=="
let is_base64_digit = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '/' -> true | _ -> false

let accept_key header =
  let key = Signal_text.strip header in
  if
    String.length key = key_digits + String.length key_padding
    && String.for_all is_base64_digit (String.sub key 0 key_digits)
    && String.ends_with ~suffix:key_padding key
  then Some (Base64.encode_string (Digestif.SHA1.to_raw_string (Digestif.SHA1.digest_string (key ^ guid))))
  else None

type opcode = Continuation | Text | Binary | Close | Ping | Pong

let opcode_code = function
  | Continuation -> 0x0
  | Text -> 0x1
  | Binary -> 0x2
  | Close -> 0x8
  | Ping -> 0x9
  | Pong -> 0xA

let opcode_of_code = function
  | 0x0 -> Some Continuation
  | 0x1 -> Some Text
  | 0x2 -> Some Binary
  | 0x8 -> Some Close
  | 0x9 -> Some Ping
  | 0xA -> Some Pong
  | _ -> None

let is_control = function Close | Ping | Pong -> true | Continuation | Text | Binary -> false
let is_text = function Text -> true | Continuation | Binary | Close | Ping | Pong -> false

type mask = string

let mask_length = 4
let mask key = if String.length key = mask_length then Some key else None

let apply_mask key payload =
  String.mapi (fun index byte -> Char.chr (Char.code byte lxor Char.code key.[index mod mask_length])) payload

(* The first two bytes: FIN, RSV1 to RSV3 and the opcode; the mask bit and
   a 7-bit length, or 126 and 127 for a 16-bit and a 64-bit length after. *)
let fin_bit = 0x80
let reserved_bits = 0x70
let opcode_bits = 0x0F
let mask_bit = 0x80
let length_bits = 0x7F
let length_16 = 126
let length_64 = 127
let max_length_16 = 0xFFFF
let base_header = 2
let header_16 = base_header + 2
let header_64 = base_header + 8
let max_payload = 65536
let max_control_payload = 125

type close_problem = Close_body_of_one_byte | Close_code_not_allowed of int | Close_reason_not_utf8
type encode_error = Lone_continuation | Control_payload_too_long | Text_payload_not_utf8 | Close_payload of close_problem

(* One frame with FIN set; the callers hold the opcode and the length to
   what a peer accepts. *)
let write ?mask opcode payload =
  let length = String.length payload in
  let header = Buffer.create (header_64 + mask_length) in
  let masked = match mask with Some _ -> mask_bit | None -> 0 in
  Buffer.add_uint8 header (fin_bit lor opcode_code opcode);
  if length < length_16 then Buffer.add_uint8 header (masked lor length)
  else if length <= max_length_16 then begin
    Buffer.add_uint8 header (masked lor length_16);
    Buffer.add_uint16_be header length
  end
  else begin
    Buffer.add_uint8 header (masked lor length_64);
    Buffer.add_int64_be header (Int64.of_int length)
  end;
  match mask with
  | None -> Buffer.contents header ^ payload
  | Some key -> Buffer.contents header ^ key ^ apply_mask key payload

(* Close codes a peer may send. RFC 6455 7.4.1 defines 1000 to 1003 and
   1007 to 1011 (1004 is reserved; 1005, 1006 and 1015 never go on the
   wire), IANA has registered 1012 to 1014 since, and 7.4.2 leaves 3000
   to 4999 to libraries and applications. *)
let allowed_close_codes = [ (1000, 1003); (1007, 1014); (3000, 4999) ]
let close_code_allowed code = List.exists (fun (low, high) -> low <= code && code <= high) allowed_close_codes
let close_code_length = 2

let close_problem body =
  let length = String.length body in
  if length = 0 then None
  else if length < close_code_length then Some Close_body_of_one_byte
  else begin
    let code = String.get_uint16_be body 0 in
    if not (close_code_allowed code) then Some (Close_code_not_allowed code)
    else if not (String.is_valid_utf_8 (String.sub body close_code_length (length - close_code_length))) then
      Some Close_reason_not_utf8
    else None
  end

let encode ?mask opcode payload =
  match opcode with
  | Continuation -> Error Lone_continuation
  | (Close | Ping | Pong) when String.length payload > max_control_payload -> Error Control_payload_too_long
  | Text when not (String.is_valid_utf_8 payload) -> Error Text_payload_not_utf8
  | Close -> (
    match close_problem payload with Some problem -> Error (Close_payload problem) | None -> Ok (write ?mask opcode payload))
  | Text | Binary | Ping | Pong -> Ok (write ?mask opcode payload)

type frame = { fin : bool; opcode : opcode; payload : string }

type error = Reserved_bits | Reserved_opcode of int | Fragmented_control | Unmasked | Control_too_long | Too_long

let decode raw offset : (frame, error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  let available = String.length raw - offset in
  if available < base_header then Short base_header
  else begin
    let first = Char.code raw.[offset] and second = Char.code raw.[offset + 1] in
    let fin = first land fin_bit <> 0 in
    if first land reserved_bits <> 0 then Refused Reserved_bits
    else
      match opcode_of_code (first land opcode_bits) with
      | None -> Refused (Reserved_opcode (first land opcode_bits))
      | Some opcode when is_control opcode && not fin -> Refused Fragmented_control
      | Some _ when second land mask_bit = 0 -> Refused Unmasked
      | Some opcode ->
        let short = second land length_bits in
        let header = if short = length_16 then header_16 else if short = length_64 then header_64 else base_header in
        if available < header then Short header
        else begin
          (* Unsigned: a length with its top bit set is past every limit. *)
          let length =
            if short = length_16 then Int64.of_int (String.get_uint16_be raw (offset + base_header))
            else if short = length_64 then String.get_int64_be raw (offset + base_header)
            else Int64.of_int short in
          let past limit = Int64.unsigned_compare length (Int64.of_int limit) > 0 in
          if is_control opcode && past max_control_payload then Refused Control_too_long
          else if past max_payload then Refused Too_long
          else begin
            let length = Int64.to_int length and start = header + mask_length in
            if available < start then Short start
            else if available < start + length then Short (start + length)
            else
              Read
                ( { fin; opcode; payload = apply_mask (String.sub raw (offset + header) mask_length) (String.sub raw (offset + start) length) },
                  offset + start + length )
          end
        end
  end

let max_frames = 256

type message = Text_message of string | Binary_message of string

(* A fragmented message: whether it is text, its fragments newest first,
   and their total length. *)
type fragments = { text : bool; parts : string list; length : int }
type session = { frames : int; open_message : fragments option }

let session = { frames = 0; open_message = None }

type violation = Data_inside_message | Continuation_without_message | Message_too_long | Text_not_utf8 | Bad_close of close_problem

type step =
  | Reply_close of string
  | Reply_pong of string
  | Pong_seen
  | Held
  | Message of message
  | Violation of { cause : violation; close : string }

(* The status a server fails the connection with (RFC 6455 7.4.1). *)
let protocol_error = 1002
let invalid_payload = 1007
let message_too_big = 1009
let not_now = 1013

let status_of = function
  | Text_not_utf8 | Bad_close Close_reason_not_utf8 -> invalid_payload
  | Message_too_long -> message_too_big
  | Data_inside_message | Continuation_without_message | Bad_close (Close_body_of_one_byte | Close_code_not_allowed _) ->
    protocol_error

let close_with status =
  let body = Bytes.create close_code_length in
  Bytes.set_uint16_be body 0 status;
  write Close (Bytes.to_string body)

let try_again_later = close_with not_now

let fail session cause = (session, Violation { cause; close = close_with (status_of cause) })

(* A refused frame fails the connection as a violation does. *)
let refusal_close = function
  | Too_long -> close_with message_too_big
  | Reserved_bits | Reserved_opcode _ | Fragmented_control | Unmasked | Control_too_long -> close_with protocol_error

let message ~text payload =
  if not text then Ok (Binary_message payload)
  else if String.is_valid_utf_8 payload then Ok (Text_message payload)
  else Error Text_not_utf8

let finish session ~text payload =
  match message ~text payload with Ok message -> (session, Message message) | Error cause -> fail session cause

let step session frame =
  let session = { session with frames = session.frames + 1 } in
  let size = String.length frame.payload in
  match (frame.opcode, session.open_message) with
  | Close, (Some _ | None) -> (
    match close_problem frame.payload with
    | Some problem -> fail session (Bad_close problem)
    | None -> (session, Reply_close (write Close "")))
  (* decode refused a control frame past 125 bytes: the pong is one a peer accepts. *)
  | Ping, (Some _ | None) -> (session, Reply_pong (write Pong frame.payload))
  | Pong, (Some _ | None) -> (session, Pong_seen)
  | (Text | Binary), Some _ -> fail session Data_inside_message
  | (Text | Binary), None when not frame.fin ->
    ({ session with open_message = Some { text = is_text frame.opcode; parts = [ frame.payload ]; length = size } }, Held)
  | (Text | Binary), None -> finish session ~text:(is_text frame.opcode) frame.payload
  | Continuation, None -> fail session Continuation_without_message
  | Continuation, Some open_message when open_message.length + size > max_payload -> fail session Message_too_long
  | Continuation, Some { text; parts; length } ->
    if not frame.fin then
      ({ session with open_message = Some { text; parts = frame.payload :: parts; length = length + size } }, Held)
    else finish { session with open_message = None } ~text (String.concat "" (List.rev (frame.payload :: parts)))

let finished session = session.frames >= max_frames

let message_fields = function
  | Text_message payload -> (
    let text = Signal_text.strip payload in
    match Signal_json.of_string text with
    | Ok data -> [ ("format", `String "json"); ("data", data) ]
    | Error _ -> [ ("format", `String "text"); ("text", `String text) ])
  | Binary_message payload ->
    [ ("format", `String "binary"); ("hex", `String (Signal_text.hex payload)); ("bytes", `Int (String.length payload)) ]

let signal ~peer message = (Signal_kind.Websocket, ("peer", `String peer) :: message_fields message)
