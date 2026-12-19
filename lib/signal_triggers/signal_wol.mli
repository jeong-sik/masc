(** Wake-on-LAN magic packets, as [detect_wol_magic_packet] and
    [build_wol_magic_packet] of [detectors.py] read and wrote them. *)

type mac
(** Six bytes. *)

val detect : string -> mac option
(** The MAC address a datagram wakes: at least 102 bytes, six [0xFF],
    then one six-byte address sixteen times. Bytes after the 102nd are
    ignored. [None] for anything else. *)

val to_string : mac -> string
(** Lowercase hex pairs joined by [:], as [aa:bb:cc:dd:ee:ff]. *)

val of_string : string -> mac option
(** An address as the [--send-wol] flag took it: whitespace stripped from
    both ends ({!Signal_text.strip}), every [:] and [-] removed, then
    exactly twelve ASCII hex digits of either case. [None] otherwise, so
    [AA BB CC DD EE FF] and a thirteenth digit are refused and
    [A:A:B:B:C:C:D:D:E:E:F:F] is accepted. *)

val packet : mac -> string
(** The 102-byte magic packet for the address. *)
