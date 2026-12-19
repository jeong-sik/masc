(** MIDI 1.0 channel messages over UDP, raw or in RTP-MIDI (RFC 6295, Apple
    Network MIDI): [decode_midi_bytes] and [encode_midi_message] of
    [detectors.py], and the filter [MidiUdpTriggerListener.serve] of
    [bridge.py] put before a [midi] signal. Channels are 1 to 16; notes,
    velocities and other data bytes 0 to 127. *)

(* Only {!decode} makes a message, so every field is in its range. *)
type message = private
  | Note_off of { channel : int; note : int; velocity : int }
      (** Status [0x8n], or [0x9n] with velocity 0. *)
  | Note_on of { channel : int; note : int; velocity : int }
  | Poly_aftertouch of { channel : int; note : int; pressure : int }
  | Control_change of { channel : int; controller : int; value : int }
  | Program_change of { channel : int; program : int }
  | Channel_pressure of { channel : int; pressure : int }
  | Pitch_bend of { channel : int; value : int }  (** -8192 to 8191. *)

val decode : string -> message list
(** The channel messages of one datagram, at most 128, decoded as the first
    of these that fits:
    - an AppleMIDI session packet ([0xFF 0xFF] then [IN], [OK], [NO],
      [BY], [CK], [RS] or [RL]): none;
    - RTP-MIDI: version 2, payload type 97, at least 13 bytes. CSRC
      entries and a header extension are skipped. The command section's
      length is 4 bits, or 12 with the B flag. Without the J flag (a
      recovery journal follows) or RTP padding the section must end the
      packet. The journal is not read. An empty section is a keepalive
      with no messages, unless its Z flag is set. With Z the first command
      has a delta time too. A section with no message decodes as raw MIDI
      instead, the RTP header included;
    - a raw MIDI stream.

    A stream keeps running status. Real-time bytes ([0xF8] to [0xFF]) are
    skipped. A SysEx is skipped to its [0xF7], and one without it ends the
    stream. System common bytes clear running status, and [0xF1], [0xF2]
    and [0xF3] skip their data bytes when they are there. A status byte
    where a data byte should be starts the next message; in RTP-MIDI it
    ends the section. A message cut short ends the stream. *)

val message_json : message -> Yojson.Safe.t
(** The dict Python made: [type], [channel], then [note], [note_name]
    (scientific pitch, [C4] for 60, [C-1] for 0) and [velocity] or
    [pressure]; or [controller] and [value]; or [program]; or
    [pressure]; or [value]. *)

(** The messages the [--send-midi] flag sends. *)
type command = Send_note_off | Send_note_on | Send_control_change | Send_program_change | Send_pitch_bend

val command_of_string : string -> command option
(** [note_off], [note_on], [cc] or [control_change], [pc] or
    [program_change], [pitch_bend], once whitespace is stripped
    ({!Signal_text.strip}) and ASCII letters are lowercased. *)

val encode : command -> channel:int -> data1:int -> data2:int -> (string, int) result
(** [encode_midi_message(kind, channel, data1, data2)]. [Error channel]
    when the channel is not 1 to 16. Data bytes keep their low seven bits.
    A program change is two bytes and ignores [data2]. A pitch bend takes
    its 14-bit value from [data1], clamped to 0 to 16383, and ignores
    [data2]. Python checked the channel before the kind; a caller that
    parses the kind first names the kind when both are wrong. *)

type filter
(** Which messages make a [midi] signal. *)

type filter_error = Bad_channel of int | Bad_note of int

val filter : ?channel:int -> ?note:int -> unit -> (filter, filter_error) result
(** Messages on this channel (1 to 16) only, and with this note (0 to
    127) only: a note filter drops every message that has no note. *)

val signal : filter -> peer:string -> string -> (Signal_kind.t * (string * Yojson.Safe.t) list) option
(** The [midi] signal one datagram from [peer] makes, without
    [trigger_kind] and [observed_at]: [peer] and the [messages] the filter
    keeps; [None] when it keeps none. Python's listener read at most 4096
    bytes of a datagram ([recvfrom(4096)]); the caller cuts it the same
    way before it comes here. *)
