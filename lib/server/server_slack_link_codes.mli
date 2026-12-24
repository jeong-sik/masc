(* The one-time link and owner codes of this server process, and the Keeper
   app that an owner registers through. *)

(** The store of one-time link codes that the link routes issue to signed-in
    people and the Slack gateway redeems from the direct messages of Keeper
    apps (RFC a-keeper-app-links-its-owners-slack-account). Both run in this
    process, so they share this one store; a restart empties it. A test of
    the routes alone makes its own with {!Slack_account.Link_codes.create}. *)
val store : Slack_account.Link_codes.store

(** The store of one-time owner codes, shared in the same way. The gateway
    redeems one only from a direct message to the Keeper it names. *)
val owners : Slack_account.Owner_codes.store

(** The app and the workspace of a Keeper's open Slack app, as Slack verified
    them. [None] while the app is not open. A nonblocking read. *)
val installation
  :  Authz_types.Engine_name.t
  -> Oidc_login_transaction.Slack_link.installation option

(** Whether the Keeper's app and workspace are still those. Nonblocking, so
    {!Authz_slack_link.register_owner} asks it under the writer locks. *)
val still_installed
  :  Authz_types.Engine_name.t
  -> Oidc_login_transaction.Slack_link.installation
  -> bool
