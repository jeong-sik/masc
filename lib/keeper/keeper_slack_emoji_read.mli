(** The pure part of [keeper_surface_read] with [mode = "emojis"] on Slack (RFC
    a-keeper-uses-slack-to-the-full §3.3): what the Keeper gets of
    [emoji.list]. *)

val result_fields :
  ?query:string -> Slack_rest_client.custom_emoji list -> (string * Yojson.Safe.t) list
(** [names] holds the emoji the workspace added, and [aliases] its further
    names, each with the emoji it stands for. A [query] that is not empty
    keeps those whose name, or the name they stand for, contains it in any
    letter case. [count] is how many were kept and [workspace_count] how many
    there are. The images' addresses are left out: an emoji is used by name. *)
