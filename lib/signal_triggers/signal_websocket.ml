let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

(* 16 bytes in strict base64: 22 digits, the last holding 4 bits Python
   did not check, then two pads. *)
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
let apply_mask key payload = String.mapi (fun index byte -> Char.chr (Char.code byte lxor Char.code key.[index land 3])) payload
let fin_bit = 0x80
let mask_bit = 0x80
let length_16 = 126
let length_64 = 127

let encode ?mask opcode payload =
  let length = String.length payload in
  let header = Buffer.create 14 in
  let masked = match mask with Some _ -> mask_bit | None -> 0 in
  Buffer.add_uint8 header (fin_bit lor opcode_code opcode);
  if length < length_16 then Buffer.add_uint8 header (masked lor length)
  else if length <= 0xFFFF then begin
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

let max_payload = 65536
let max_control_payload = 125

type frame = { fin : bool; opcode : opcode; payload : string }

type error = Reserved_bits | Reserved_opcode of int | Fragmented_control | Unmasked | Control_too_long | Too_long

let decode raw offset : (frame, error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  let available = String.length raw - offset in
  if available < 2 then Short 2
  else begin
    let first = Char.code raw.[offset] and second = Char.code raw.[offset + 1] in
    let fin = first land fin_bit <> 0 in
    if first land 0x70 <> 0 then Refused Reserved_bits
    else
      match opcode_of_code (first land 0x0F) with
      | None -> Refused (Reserved_opcode (first land 0x0F))
      | Some opcode when is_control opcode && not fin -> Refused Fragmented_control
      | Some _ when second land mask_bit = 0 -> Refused Unmasked
      | Some opcode ->
        let short = second land 0x7F in
        let header = if short = length_16 then 4 else if short = length_64 then 10 else 2 in
        if available < header then Short header
        else begin
          (* Unsigned: a length with its top bit set is past every limit. *)
          let length =
            if short = length_16 then Int64.of_int (String.get_uint16_be raw (offset + 2))
            else if short = length_64 then String.get_int64_be raw (offset + 2)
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

type step = Reply_close | Reply_pong of string | Pong_seen | Held | Message of message | Violation

let message ~text payload = if text then Text_message payload else Binary_message payload

let step session frame =
  let session = { session with frames = session.frames + 1 } in
  let size = String.length frame.payload in
  match (frame.opcode, session.open_message) with
  | Close, (Some _ | None) -> (session, Reply_close)
  | Ping, (Some _ | None) -> (session, Reply_pong frame.payload)
  | Pong, (Some _ | None) -> (session, Pong_seen)
  | (Text | Binary), Some _ -> (session, Violation)
  | (Text | Binary), None when not frame.fin ->
    ({ session with open_message = Some { text = is_text frame.opcode; parts = [ frame.payload ]; length = size } }, Held)
  | (Text | Binary), None -> (session, Message (message ~text:(is_text frame.opcode) frame.payload))
  | Continuation, None -> (session, Violation)
  | Continuation, Some open_message when open_message.length + size > max_payload -> (session, Violation)
  | Continuation, Some { text; parts; length } ->
    if not frame.fin then
      ({ session with open_message = Some { text; parts = frame.payload :: parts; length = length + size } }, Held)
    else
      ({ session with open_message = None }, Message (message ~text (String.concat "" (List.rev (frame.payload :: parts)))))

let finished session = session.frames >= max_frames

let message_fields = function
  | Text_message payload -> (
    let text = Signal_text.strip (Signal_text.decode_replace payload) in
    match Signal_json.of_string text with
    | Ok data -> [ ("format", `String "json"); ("data", data) ]
    | Error _ -> [ ("format", `String "text"); ("text", `String text) ])
  | Binary_message payload ->
    [ ("format", `String "binary"); ("hex", `String (Signal_text.hex payload)); ("bytes", `Int (String.length payload)) ]

let signal ~peer message = (Signal_kind.Websocket, ("peer", `String peer) :: message_fields message)
