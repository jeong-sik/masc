(** The Web Push fields of the dashboard: the server's public key, the saved
    browser subscriptions, and saving and removing one
    (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
    section 3.2).

    The list names each subscription's push service, account and time, and
    the digest of its endpoint. It never answers an endpoint or a key: with
    them anyone can push to that browser. *)

type authorized =
  { dir : string  (** the workspace's Web Push folder *)
  ; caller : Authz_types.Principal.t
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  start_mutation:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list * ('ctx, unit) Gql_field_error.Schema.field list
(** [Query.webPushKey] and [Query.webPushSubscriptions], then
    [Mutation.saveWebPushSubscription] and
    [Mutation.deleteWebPushSubscription]. [authorize] and [start_mutation]
    admit the caller for the named field before any file is read. A subscription is saved for a
    person: a service caller is refused. *)
