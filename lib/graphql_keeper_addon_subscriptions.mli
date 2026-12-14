(** Which Add-on outputs each Keeper subscribes to
    ([Query.keeperAddonSubscriptions]).

    The [/api/v1/lane-addons/subscriptions] inspection answers the saved rows
    too. It takes the subscription mutex a Keeper turn's observe and wake
    sweep share, reads every producer binding and syncs each cursor to disk
    before it answers. A screen that lists every Keeper needs only "who
    subscribes to what", so this reads the subscription file and nothing else.

    Nothing is stored. The subscription file stays the record, read through
    {!Lane_addon_subscription.configured}.

    @stability Evolving *)

val read :
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  (Lane_addon_subscription.subscription list, string) result
(** The saved rows whose Keeper [reads_keeper] admits, in the file's order.
    A Keeper the caller may not read has no row. [Error] when the file is
    there and does not read as subscriptions: a screen that drew no rows would
    show every Keeper as subscribed to nothing. The error does not say why:
    the reason can name a path on the server, and this answers every reader
    of workspace state. The reason is written to the server log, and the
    inspection says it to an operator. *)

val make_field :
  read:('ctx -> (Lane_addon_subscription.subscription list, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** A [read] that returns [Error] is answered with a GraphQL error. [read]
    decides which rows the caller may see. *)
