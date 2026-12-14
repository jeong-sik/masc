module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Subscription = Lane_addon_subscription

let unreadable = "Add-on subscriptions cannot be read"

(* The reason can name server paths, so the caller gets [unreadable] and the
   reason goes to the server log, where an operator can find why the file
   does not read. *)
let read ~config ~reads_keeper =
  match Subscription.configured ~config with
  | Error reason ->
    Log.Misc.warn "graphql keeperAddonSubscriptions: %s" reason;
    Error unreadable
  | Ok rows ->
    Ok
      (List.filter
         (fun (row : Subscription.subscription) -> reads_keeper row.keeper_name)
         rows)

let make_field ~read =
  let subscription_typ =
    Schema.obj "KeeperAddonSubscription"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Subscription.subscription) -> s.keeper_name)
        ; Schema.field "installationId"
            ~doc:"The Add-on declaration the subscribed output belongs to."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Subscription.subscription) -> s.installation_id)
        ; Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Subscription.subscription) -> s.run_id)
        ; Schema.field "outputId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Subscription.subscription) -> s.output_id)
        ; Schema.field "wake"
            ~doc:"Whether an unread observation may wake the Keeper."
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Subscription.subscription) -> s.wake)
        ]
  in
  Schema.io_field "keeperAddonSubscriptions"
    ~doc:
      "The saved Add-on subscriptions of the Keepers the caller may read, in \
       the subscription file's order. It reads no cursor and no producer. \
       Nothing is stored."
    ~typ:(Schema.non_null (Schema.list (Schema.non_null subscription_typ)))
    ~args:Arg.[]
    ~resolve:(fun info () -> read info.Schema.ctx)
