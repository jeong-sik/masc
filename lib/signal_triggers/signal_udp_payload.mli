(** What one UDP datagram becomes: [decode_udp_payload] of
    [detectors.py], and the choice [UdpTriggerListener.serve] of
    [bridge.py] made between a [udp] signal, an [osc] signal and none. *)

type format =
  | Wol of Signal_wol.mac  (** A Wake-on-LAN magic packet. *)
  | Osc of Signal_osc.message list
  | Json of Yojson.Safe.t
  | Text of string  (** UTF-8, whitespace stripped from both ends. *)
  | Binary of string  (** The datagram, not UTF-8. *)

type t = { format : format; bytes : int  (** The datagram's length. *) }

val decode : string -> t
(** Tried in this order, the first that fits wins:
    - {!Signal_wol.detect};
    - when the datagram starts with [/] or [#bundle\000],
      {!Signal_osc.decode_packet}; a refused packet goes on to the next
      steps;
    - valid UTF-8: the text without the whitespace around it
      ({!Signal_text.strip}), as {!Json} when {!Signal_json.of_string}
      reads it and as {!Text} otherwise, the empty text included;
    - {!Binary}.

    Differs from Python where {!Signal_json.of_string} does: a number such
    as [1e400] and a [\u] escape that leaves a surrogate unpaired make the
    datagram {!Text}, where Python gave [json] with [inf] or the lone
    surrogate. *)

val fields : t -> (string * Yojson.Safe.t) list
(** The dict [decode_udp_payload] returned: [format] ([wol], [osc],
    [json], [text] or [binary]), then [target_mac], [messages], [data],
    [text] or [hex], then [bytes]. *)

type osc_prefix
(** An OSC address prefix that is UTF-8. *)

val osc_prefix : string -> osc_prefix option
(** [None] for a prefix that is not UTF-8: no decoded address could start
    with it, so Python's listener with it never sent anything. The empty
    prefix keeps every message. *)

type listen =
  | Any  (** Every datagram is a [udp] signal. *)
  | Osc_only of osc_prefix
      (** [--osc-only]: only OSC packets, and of those only the messages
          whose address starts with this prefix. *)

val signal : listen -> peer:string -> string -> (Signal_kind.t * (string * Yojson.Safe.t) list) option
(** The signal one datagram from [peer] makes, without [trigger_kind] and
    [observed_at] ({!Signal_payload.make} adds them):
    - [Any]: [udp] with [peer] then {!fields}.
    - [Osc_only]: [osc] with [peer] and [messages]; [None] when the packet
      is refused or no message is left. *)
