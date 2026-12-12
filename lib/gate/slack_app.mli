(** Which Slack app a gateway, a status reading or a token belongs to
    (RFC a-keeper-has-its-own-slack-app §3.2).

    [Shared] is the server-wide app: its tokens are [SLACK_APP_TOKEN] and
    [SLACK_BOT_TOKEN], and its events reach Keepers through binding rows.
    [Keeper_app] is one Keeper's own app; every event it receives belongs to
    that Keeper. *)
type t =
  | Shared
  | Keeper_app of { keeper_name : string }

val compare : t -> t -> int
(** Total order for map keys: [Shared] first, then Keeper apps by name. *)
