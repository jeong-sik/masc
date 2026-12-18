(** Rooms where people spoke to a Keeper, read from its chat operations:
    a room in a known Slack workspace, or a Discord channel or thread in a
    known server. A one-to-one direct message never forks and is not listed.

    The operation does not record the kind of Slack conversation. A group
    DM or an App Home message to a Keeper's own app is stored like a
    channel, so it is listed too, although the Slack gateway never offers
    a fork there. An entry for such a room grants nothing. *)

type room =
  { workspace : string  (** Slack team id or Discord server id. *)
  ; workspace_name : string option
  ; channel : string  (** A Discord thread is its own channel. *)
  ; channel_name : string option
  }

type t =
  { slack : room list  (** Newest first, each room once. *)
  ; discord : room list
  ; unreadable : int
        (** Operations whose source did not decode. Their rooms are
            missing from the lists. *)
  }

val read : base_path:string -> keeper:Keeper_id.Keeper_name.t -> (t, string) result
(** A Keeper with no operation store has no rooms. Names come from the
    names connectors saw, and are [None] until a connector saw one. *)
