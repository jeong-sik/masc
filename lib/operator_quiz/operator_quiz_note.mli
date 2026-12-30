(** A section of the open book. Only the preparation step sees records.
    The worker assigns the id and attaches the digests of the quoted records. *)

type t = private {
  note_id : string;
  topic : string;
  summary : string;
  sources : Addon_records.Source.t list;
  reask : string option;
}

val prepare :
  material:Addon_records.Material.t list ->
  known:(string -> Addon_records.Source.t list option) ->
  int -> Yojson.Safe.t -> (t, string) result
(** The position is in the original proposal, before any notes are dropped.
    Each quote must occur in the supplied record or be the exact evidence
    of the eligible item this note revisits. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, [> Addon_records.Errors.log_error ]) result
(** Read from a retained, digest-checked question request. *)
