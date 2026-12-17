(* The one-time link codes of this server process. *)

(** The store of one-time link codes that the link routes issue to signed-in
    people and the Slack gateway redeems from the direct messages of Keeper
    apps (RFC a-keeper-app-links-its-owners-slack-account). Both run in this
    process, so they share this one store; a restart empties it. A test of
    the routes alone makes its own with {!Slack_account.Link_codes.create}. *)
val store : Slack_account.Link_codes.store
