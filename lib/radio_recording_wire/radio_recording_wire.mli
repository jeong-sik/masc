(** One-line JSON wire protocol for [masc-radio-recording].

    Requests and replies are single compact UTF-8 JSON objects per line.
    The decoder fails closed: it rejects non-JSON lines, non-objects,
    duplicate keys, unknown keys, missing required keys, wrong types, invalid
    UTF-8 strings or keys, and malformed ISRC strings.

    [duration_s] accepts any OCaml [int] JSON integer so non-positive values
    ([0], [-1], etc.) reach the domain and yield structured rejections
    ([unmeasured_reference_duration] / [unmeasured_candidate_duration]).
    Out-of-range integers ([`Intlit]) and floats are rejected as wire errors.

    Error replies have the shape [{"error": reason}], where keys and invalid
    values are formatted with OCaml [%S] escapes so every reply is valid UTF-8
    and printable ASCII regardless of input bytes. *)

val names_line : string
(** First line written by {!serve}: the exact closed field and constructor
    vocabulary in compact JSON. *)

val answer : string -> string
(** [answer line] decodes one request line and returns its JSON reply line
    without a trailing newline. Malformed lines return [{"error": reason}]. *)

val serve : In_channel.t -> Out_channel.t -> unit
(** Writes {!names_line} followed by a newline and flushes [oc], then reads
    request lines from [ic] until EOF, writing and flushing one reply line for
    each input line. *)
