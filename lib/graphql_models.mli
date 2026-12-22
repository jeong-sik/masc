(** [Query.modelSettings] (RFC models-are-accounts-and-orders): what the models
    screens show, as typed fields. {!Models_view} says what each value is. No
    type here has a field named [id]: Relay keeps one record for each [id], and
    an order and an account may have one name. *)

type settings =
  { generated_at : string
  ; view : Models_view.t
  }

val settings_type :
  standing:('ctx, Runtime_standing.standing option) Gql_field_error.Schema.typ ->
  failed_attempt:
    ('ctx, Runtime_candidate_backpressure.failed_attempt option) Gql_field_error.Schema.typ ->
  ('ctx, settings option) Gql_field_error.Schema.typ
(** A type of one name is one value in a schema, so the two that other fields
    answer too are given. *)
