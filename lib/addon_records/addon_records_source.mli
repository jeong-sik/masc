(** A cited record: its grant, its pin, the words quoted, and the digest of
    the retained bytes they were checked against. Its kind is its pin's. *)

type t = {
  source_id : string;  (** the grant *)
  pin : Addon_records_pin.t;
  quote : string;  (** kept byte for byte, spacing included *)
  sha256 : string;
}

val kind : t -> Addon_records_pin.Kind.t

val to_json : t -> Yojson.Safe.t
(** [{"kind", "source_id", "pin", "quote", "sha256"}], in that order. *)

val of_json : Yojson.Safe.t -> (t, [> Addon_records_errors.log_error ]) result
(** Exactly those five fields; a non-blank kind and pin that parse as a
    pin of that kind; a quote that holds more than white space; a non-blank
    source id and sha256; refused in that order. *)
