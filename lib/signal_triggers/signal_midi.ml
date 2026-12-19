type message =
  | Note_off of { channel : int; note : int; velocity : int }
  | Note_on of { channel : int; note : int; velocity : int }
  | Poly_aftertouch of { channel : int; note : int; pressure : int }
  | Control_change of { channel : int; controller : int; value : int }
  | Program_change of { channel : int; program : int }
  | Channel_pressure of { channel : int; pressure : int }
  | Pitch_bend of { channel : int; value : int }

let max_messages = 128
let max_delta_bytes = 4
let rtp_midi_payload_type = 97
let rtp_header_length = 12
let pitch_center = 8192
let max_pitch = 16383
let data_mask = 0x7F
let max_channel = 16
let session_commands = [ "IN"; "OK"; "NO"; "BY"; "CK"; "RS"; "RL" ]

(* An RFC 6295 delta time: up to four bytes, the last without its top bit.
   [None] when the bytes end first. *)
let skip_delta buffer position =
  let length = String.length buffer in
  let rec go position count =
    if count = max_delta_bytes then Some position
    else if position >= length then None
    else if Char.code buffer.[position] land 0x80 = 0 then Some (position + 1)
    else go (position + 1) (count + 1) in
  go position 0

(* _decode_raw_midi_stream *)
let decode_stream buffer ~delta_prefixed =
  let length = String.length buffer in
  let byte index = Char.code buffer.[index] in
  let rec next position running first messages count =
    if position >= length || count >= max_messages then List.rev messages
    else
      match if delta_prefixed && not first then skip_delta buffer position else Some position with
      | None -> List.rev messages
      | Some position ->
        if position >= length then List.rev messages
        else begin
          let status = byte position in
          if status >= 0xF8 then next (position + 1) running false messages count
          else if status = 0xF0 then
            match String.index_from_opt buffer (position + 1) '\xF7' with
            | None -> List.rev messages
            | Some stop -> next (stop + 1) 0 false messages count
          else if status >= 0xF0 then next (system_common status (position + 1)) 0 false messages count
          else if status >= 0x80 then channel status (position + 1) status messages count
          else if running <> 0 then channel running position running messages count
          else next (position + 1) running false messages count
        end
  (* 0xF1 and 0xF3 take one data byte, 0xF2 two, when they are there. *)
  and system_common status position =
    if (status = 0xF1 || status = 0xF3) && position < length && byte position < 0x80 then position + 1
    else if status = 0xF2 && position + 2 <= length && byte position < 0x80 && byte (position + 1) < 0x80 then
      position + 2
    else position
  and channel status position running messages count =
    let kind = status land 0xF0 and channel = (status land 0x0F) + 1 in
    let add message position = next position running false (message :: messages) (count + 1) in
    let data_status_at index =
      if delta_prefixed then List.rev messages else next index running false messages count in
    if kind = 0xC0 || kind = 0xD0 then
      if position >= length then List.rev messages
      else if byte position >= 0x80 then data_status_at position
      else begin
        let first = byte position in
        if kind = 0xC0 then add (Program_change { channel; program = first }) (position + 1)
        else add (Channel_pressure { channel; pressure = first }) (position + 1)
      end
    else if position + 2 > length then List.rev messages
    else if byte position >= 0x80 then data_status_at position
    else if byte (position + 1) >= 0x80 then data_status_at (position + 1)
    else begin
      let first = byte position and second = byte (position + 1) in
      let after = position + 2 in
      if kind = 0x80 || (kind = 0x90 && second = 0) then
        add (Note_off { channel; note = first; velocity = second }) after
      else if kind = 0x90 then add (Note_on { channel; note = first; velocity = second }) after
      else if kind = 0xA0 then add (Poly_aftertouch { channel; note = first; pressure = second }) after
      else if kind = 0xB0 then add (Control_change { channel; controller = first; value = second }) after
      else add (Pitch_bend { channel; value = ((second lsl 7) lor first) - pitch_center }) after
    end in
  next 0 0 true [] 0

(* _try_decode_rtp_midi: [None] when the datagram is not RTP-MIDI with at
   least one message, or is a keepalive with Z set. *)
let decode_rtp raw =
  let length = String.length raw in
  let byte index = Char.code raw.[index] in
  if length < rtp_header_length + 1 || byte 0 land 0xC0 <> 0x80 || byte 1 land 0x7F <> rtp_midi_payload_type then None
  else begin
    let offset = rtp_header_length + (4 * (byte 0 land 0x0F)) in
    let offset =
      if byte 0 land 0x10 = 0 then Some offset
      else if offset + 4 > length then None
      else Some (offset + 4 + (4 * String.get_uint16_be raw (offset + 2))) in
    match offset with
    | None -> None
    | Some offset when offset >= length -> None
    | Some offset ->
      let header = byte offset in
      let long = header land 0x80 <> 0 and journal = header land 0x40 <> 0 and zero_delta = header land 0x20 <> 0 in
      if long && offset + 2 > length then None
      else begin
        let size, start =
          if long then (((header land 0x0F) lsl 8) lor byte (offset + 1), offset + 2) else (header land 0x0F, offset + 1) in
        let stop = start + size in
        let padding = byte 0 land 0x20 <> 0 in
        if stop > length then None
        else if (not journal) && (not padding) && stop <> length then None
        else if size = 0 then if zero_delta then None else Some []
        else begin
          let commands = String.sub raw start size in
          let commands =
            if not zero_delta then Some commands
            else
              Option.map (fun skip -> String.sub commands skip (size - skip)) (skip_delta commands 0) in
          match Option.map (fun commands -> decode_stream commands ~delta_prefixed:true) commands with
          | None | Some [] -> None
          | Some (_ :: _ as messages) -> Some messages
        end
      end
  end

let decode raw =
  if String.length raw = 0 then []
  else if
    String.length raw >= 4
    && String.equal (String.sub raw 0 2) "\xff\xff"
    && List.mem (String.sub raw 2 2) session_commands
  then []
  else match decode_rtp raw with Some messages -> messages | None -> decode_stream raw ~delta_prefixed:false

let note_names = [| "C"; "C#"; "D"; "D#"; "E"; "F"; "F#"; "G"; "G#"; "A"; "A#"; "B" |]
let note_name note = note_names.(note mod 12) ^ string_of_int ((note / 12) - 1)

let message_json message =
  let note_fields kind channel note last last_value =
    [ ("type", `String kind);
      ("channel", `Int channel);
      ("note", `Int note);
      ("note_name", `String (note_name note));
      (last, `Int last_value) ] in
  `Assoc
    (match message with
     | Note_off { channel; note; velocity } -> note_fields "note_off" channel note "velocity" velocity
     | Note_on { channel; note; velocity } -> note_fields "note_on" channel note "velocity" velocity
     | Poly_aftertouch { channel; note; pressure } -> note_fields "poly_aftertouch" channel note "pressure" pressure
     | Control_change { channel; controller; value } ->
       [ ("type", `String "control_change"); ("channel", `Int channel); ("controller", `Int controller); ("value", `Int value) ]
     | Program_change { channel; program } ->
       [ ("type", `String "program_change"); ("channel", `Int channel); ("program", `Int program) ]
     | Channel_pressure { channel; pressure } ->
       [ ("type", `String "channel_pressure"); ("channel", `Int channel); ("pressure", `Int pressure) ]
     | Pitch_bend { channel; value } -> [ ("type", `String "pitch_bend"); ("channel", `Int channel); ("value", `Int value) ])

type command = Send_note_off | Send_note_on | Send_control_change | Send_program_change | Send_pitch_bend

(* str.lower() turns no non-ASCII character into a letter of these names,
   so lowercasing ASCII decides the same match. *)
let command_of_string text =
  match String.lowercase_ascii (Signal_text.strip text) with
  | "note_off" -> Some Send_note_off
  | "note_on" -> Some Send_note_on
  | "cc" | "control_change" -> Some Send_control_change
  | "pc" | "program_change" -> Some Send_program_change
  | "pitch_bend" -> Some Send_pitch_bend
  | _ -> None

let bytes_of values = String.init (List.length values) (fun index -> Char.chr (List.nth values index))

let encode command ~channel ~data1 ~data2 =
  if channel < 1 || channel > max_channel then Error channel
  else begin
    let low = channel - 1 in
    Ok
      (bytes_of
         (match command with
          | Send_note_off -> [ 0x80 lor low; data1 land data_mask; data2 land data_mask ]
          | Send_note_on -> [ 0x90 lor low; data1 land data_mask; data2 land data_mask ]
          | Send_control_change -> [ 0xB0 lor low; data1 land data_mask; data2 land data_mask ]
          | Send_program_change -> [ 0xC0 lor low; data1 land data_mask ]
          | Send_pitch_bend ->
            let value = max 0 (min max_pitch data1) in
            [ 0xE0 lor low; value land data_mask; (value lsr 7) land data_mask ]))
  end

type filter = { channel : int option; note : int option }
type filter_error = Bad_channel of int | Bad_note of int

let filter ?channel ?note () =
  match channel with
  | Some channel when channel < 1 || channel > max_channel -> Error (Bad_channel channel)
  | Some _ | None -> (
    match note with
    | Some note when note < 0 || note > data_mask -> Error (Bad_note note)
    | Some _ | None -> Ok { channel; note })

let channel_of = function
  | Note_off { channel; _ }
  | Note_on { channel; _ }
  | Poly_aftertouch { channel; _ }
  | Control_change { channel; _ }
  | Program_change { channel; _ }
  | Channel_pressure { channel; _ }
  | Pitch_bend { channel; _ } -> channel

let note_of = function
  | Note_off { note; _ } | Note_on { note; _ } | Poly_aftertouch { note; _ } -> Some note
  | Control_change _ | Program_change _ | Channel_pressure _ | Pitch_bend _ -> None

let signal filter ~peer raw =
  let wanted wanted actual = match wanted with None -> true | Some wanted -> actual = Some wanted in
  match
    List.filter
      (fun message -> wanted filter.channel (Some (channel_of message)) && wanted filter.note (note_of message))
      (decode raw)
  with
  | [] -> None
  | _ :: _ as messages ->
    Some (Signal_kind.Midi, [ ("peer", `String peer); ("messages", `List (List.map message_json messages)) ])
