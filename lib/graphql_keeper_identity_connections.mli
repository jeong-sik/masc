(** Which outside services each Keeper is attached to
    ([Query.keeperIdentityConnections]).

    A Keeper's attachments are shown one Keeper at a time by
    [/api/v1/keepers/oauth/attached-tools]. A screen that lists every Keeper
    cannot ask that once per row, so this reads the same store for several
    Keepers in one answer and keeps only what a row can show: the service and
    whether the Keeper's turns are handed its tools.

    Nothing is stored. The catalog files under [identity/catalogs/] and the
    switch list [identity/disabled.json] stay the record, read through
    {!Keeper_identity_tools} and {!Keeper_identity_switch}, so this agrees
    with the per-Keeper listing about what "attached" and "off" mean.

    @stability Evolving *)

type state =
  | On  (** Attached, and the Keeper's turns are handed the tools. *)
  | Off  (** Attached, and an operator switched it off for this Keeper. *)
  | Unreadable of string
      (** A catalog file is there and one of the three things that decide the
          state does not read: the catalog, the provider's declaration, or
          the switch list. The text says which and why. Never read as [On]. *)

type connection =
  { provider_id : string
  ; provider_label : string
      (** The declared label. The id, when the declaration does not read. *)
  ; state : state
  }

type keeper_connections =
  { keeper : string
  ; connections : connection list  (** Sorted by [provider_id]. *)
  }

val read :
  base_path:string -> keepers:string list -> (keeper_connections list, string) result
(** One row per distinct name in [keepers], in the order each is first asked,
    against every declared provider. A Keeper with no attachment has a row
    with no connections. A catalog file for a provider that is no longer
    declared is not an attachment, as in the per-Keeper listing.

    [Error] names the first Keeper whose catalog directory is there and cannot
    be listed, and no row is answered: a screen that drew the other rows would
    show that Keeper as attached to nothing. *)

val make_field :
  read:
    ('ctx -> keepers:string list -> (keeper_connections list, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** A [read] that returns [Error] is answered with a GraphQL error. [read]
    decides which of the asked names the caller may see. *)
