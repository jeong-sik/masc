(** [Query.graphqlHiveStatus] (RFC the-registry-knows-who-reads-each-field
    §5 stage 1c): the operator's read of the [[graphql_hive]] settings and
    of layer 1, the schema publish. Every state is a closed enum or a union
    member, as the OCaml variants are. No token is in it. Each member names
    its reason field apart ([offReason], [retryReason], [stopReason]): one
    selection over the union may not give one key two enum types. *)

type off_reason =
  | Settings_off  (** Hive absent or refused, or a publish key is off *)
  | No_stamped_commit
  | Not_started  (** the engine is not ready, or the first try has not run *)

type publish =
  | Off of off_reason
  | Status of Graphql_hive_publisher.status

type snapshot =
  { settings : Graphql_hive_settings.t option  (** [None]: not read yet *)
  ; publish : publish
  }

val publish_of :
  Graphql_hive_settings.t option -> Graphql_hive_publisher.running -> publish
(** Settings decide first: a publish that is off by settings is [Settings_off]
    whatever the server installed. *)

val snapshot : unit -> snapshot
(** The installed settings and the publisher's status, read once. *)

val status_type : unit -> ('ctx, snapshot option) Gql_field_error.Schema.typ
