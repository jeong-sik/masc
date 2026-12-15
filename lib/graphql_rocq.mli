(** A single observation clock and at most one checkout read per request.
    The resolver creates this value only after the read-state check. *)
type snapshot = {
  generated_at : string;
  report : Dashboard_rocq.t Lazy.t;
}

val snapshot_type : unit -> ('ctx, snapshot option) Gql_field_error.Schema.typ
