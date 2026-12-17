(* See the interface. *)

open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Subscription = Web_push_subscription

type authorized =
  { dir : string
  ; caller : Authz_types.Principal.t
  }

let failed_with to_string result = Result.map_error (fun error -> Gql_field_error.failed (to_string error)) result

let key ~dir = failed_with Web_push_key_store.error_to_string (Web_push_key_store.load_or_create ~dir)
let subscriptions_failed result = failed_with Web_push_subscription_store.error_to_string result

let key_octets name text =
  failed_with (fun detail -> Printf.sprintf "%s is not base64url: %s" name detail)
    (Web_push_base64url.decode text)
;;

let make_fields ~authorize =
  let subscription_typ =
    Schema.obj "WebPushSubscription"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (subscription : Subscription.t) -> subscription.id)
        ; Schema.field "origin"
            ~doc:"The push service the browser subscribed with."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (subscription : Subscription.t) ->
              Web_push_vapid.audience_to_string (Subscription.endpoint_audience subscription.endpoint))
        ; Schema.field "account"
            ~doc:"The user id of the person who saved it."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (subscription : Subscription.t) -> subscription.account)
        ; Schema.field "savedAt"
            ~doc:"Unix seconds."
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (subscription : Subscription.t) -> subscription.saved_at)
        ; Schema.field "endpointDigest"
            ~doc:
              "SHA-256 of the endpoint, lowercase hex. A page finds its own \
               subscription by it."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (subscription : Subscription.t) ->
              Subscription.endpoint_digest subscription.endpoint)
        ]
  in
  let web_push_key =
    let field = "webPushKey" in
    Schema.io_field field
      ~doc:
        "The server's VAPID public key, base64url: the browser's \
         applicationServerKey. Made the first time it is asked for."
      ~typ:(Schema.non_null Schema.string)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        let* { dir; caller = (_ : Authz_types.Principal.t) } =
          authorize info.Schema.ctx ~parent:"Query" ~field
        in
        Result.map Web_push_vapid.application_server_key (key ~dir))
  in
  let web_push_subscriptions =
    let field = "webPushSubscriptions" in
    Schema.io_field field
      ~doc:"The browsers the operator's waits are pushed to, in the order they were saved."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null subscription_typ)))
      ~args:Arg.[]
      ~resolve:(fun info () ->
        let* { dir; caller = (_ : Authz_types.Principal.t) } =
          authorize info.Schema.ctx ~parent:"Query" ~field
        in
        subscriptions_failed (Web_push_subscription_store.list ~dir))
  in
  let save_web_push_subscription =
    let field = "saveWebPushSubscription" in
    Schema.io_field field
      ~doc:
        "Save this browser's push subscription for the caller. The keys are \
         base64url, as PushSubscription.toJSON writes them. One saved before \
         with the same endpoint is replaced."
      ~typ:(Schema.non_null subscription_typ)
      ~args:
        Arg.
          [ arg "endpoint" ~typ:(non_null string)
          ; arg "p256dh" ~typ:(non_null string)
          ; arg "auth" ~typ:(non_null string)
          ]
      ~resolve:(fun info () endpoint p256dh auth ->
        let* { dir; caller } = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let* account =
          match caller with
          | Authz_types.Principal.Human user_id -> Ok (Authz_types.User_id.to_string user_id)
          | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) ->
            Error (Gql_field_error.forbidden "a subscription is saved by a person")
        in
        let* endpoint =
          failed_with Web_push_vapid.audience_error_to_string
            (Subscription.endpoint_of_string endpoint)
        in
        let* p256dh = key_octets "p256dh" p256dh in
        let* auth = key_octets "auth" auth in
        let* keys =
          failed_with Web_push_encryption.subscription_key_error_to_string
            (Web_push_encryption.subscription_keys ~p256dh ~auth)
        in
        let* key = key ~dir in
        subscriptions_failed
          (Web_push_subscription_store.save ~dir endpoint keys ~account
             ~key_id:(Web_push_vapid.key_id key) ~saved_at:(Time_compat.now ())))
  in
  let delete_web_push_subscription =
    let field = "deleteWebPushSubscription" in
    Schema.io_field field
      ~doc:
        "Remove a saved subscription by its id, from any browser. False when \
         no subscription has the id."
      ~typ:(Schema.non_null Schema.bool)
      ~args:Arg.[ arg "id" ~typ:(non_null string) ]
      ~resolve:(fun info () id ->
        let* { dir; caller = (_ : Authz_types.Principal.t) } =
          authorize info.Schema.ctx ~parent:"Mutation" ~field
        in
        Result.map
          (fun removed -> not (List.is_empty removed))
          (subscriptions_failed (Web_push_subscription_store.delete ~dir [ id ])))
  in
  ( [ web_push_key; web_push_subscriptions ]
  , [ save_web_push_subscription; delete_web_push_subscription ] )
;;
