(** One record a model output may cite: its pin, the grant it came through,
    the digest of the result that held it, and its words. *)

(** When the record was made, as the host gave it. *)
type at =
  | Int of int  (** Unix seconds as an integer; files and wiki pages carry 0 *)
  | Float of float  (** Unix seconds as a float *)
  | Text of string  (** A publication, workspace update or GitHub timestamp. *)
  | Absent  (** null: a pending review has no submitted time *)

type t = {
  pin : Addon_records_pin.t;
  source_id : string;
  sha256 : string;  (** the digest of the page or file that held it *)
  author : string option;
  at : at;
  title : string;
  text : string;
}

val kind : t -> Addon_records_pin.Kind.t

val to_json : t -> Yojson.Safe.t
(** [{"kind", "source_id", "pin", "sha256", "author", "at", "title",
    "text"}], in that order, which is what Python put in a request. *)

val of_json : Yojson.Safe.t -> (t, [> Addon_records_errors.log_error ]) result
(** A record read back from a kept request: exactly those eight fields, a
    pin that parses under its kind, strings where a string is due, a
    string or null author, and an integer, float, string or null time. *)

val cited_record : kind:string -> source_id:string -> pin:string -> t list -> t option
(** The first record that a citation names by kind, grant and pin text, or
    [None] when the request did not carry it. *)

val holds_quote : t -> string -> bool
(** Whether the words are in the record's text or title as they stand. *)
