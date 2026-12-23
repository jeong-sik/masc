(** [Query.modelSettings] and [Query.modelConnections] (RFC
    models-are-accounts-and-orders): what the models screens and their window
    for connecting an account show, as typed fields. {!Models_view} and
    {!Models_connect_view} say what each value is. No type here has a field
    named [id]: Relay keeps one record for each [id], and an order and an
    account may have one name. *)

type settings =
  { generated_at : string
  ; view : Models_view.t
  }

type 'ctx types =
  { settings : ('ctx, settings option) Gql_field_error.Schema.typ
  ; connections : ('ctx, Models_connect_view.t option) Gql_field_error.Schema.typ
  }

val request_value :
  unit -> ('ctx, (string * Runtime_schema.request_value) option) Gql_field_error.Schema.typ

val job_lack : unit -> ('ctx, Models_view.job_lack option) Gql_field_error.Schema.typ

val asked_fields :
  request_value:
    ('ctx, (string * Runtime_schema.request_value) option) Gql_field_error.Schema.typ ->
  ('src -> Runtime_schema.order_step) ->
  ('ctx, 'src) Gql_field_error.Schema.field list
(** What a step asks for, for a type of whatever holds one. *)

val types :
  standing:('ctx, Runtime_standing.standing option) Gql_field_error.Schema.typ ->
  failed_attempt:
    ('ctx, Runtime_candidate_backpressure.failed_attempt option) Gql_field_error.Schema.typ ->
  request_value:
    ('ctx, (string * Runtime_schema.request_value) option) Gql_field_error.Schema.typ ->
  job_lack:('ctx, Models_view.job_lack option) Gql_field_error.Schema.typ ->
  'ctx types
(** A type of one name is one value in a schema: those that both answer are
    made once, and the four that other fields answer too are given. *)

(** {1 Names}

    The members of the enums, for [masc models found], which says the same
    outside GraphQL. *)

val billing_name : Models_account_view.billing -> string
val source_name : Models_connect_view.source -> string
val by_name : Models_connect_view.by -> string
val job_lack_name : Models_view.job_lack -> string
