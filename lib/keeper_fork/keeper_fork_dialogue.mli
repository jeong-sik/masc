(** Immutable envelope for one authenticated channel message. The native
    gateway owns the route, author and receiving bot. Only the existing
    connector source is persisted. Credentials never enter a branch. *)
type app = Shared | Dedicated
type discord_binding = Exact | Parent | Server

type route =
  | Slack of { root : string; sender_team : string option; app : app }
  | Discord of { parent : string option; binding : discord_binding }

type address = private
  { route : route
  ; workspace : string
  ; channel : string
  ; speaker : string
  ; receiver : string
  ; message : string
  }

type t = private
  { address : address
  ; uid : string
  ; digest : string
  ; source : Yojson.Safe.t
  }

val address : route:route -> workspace:string -> channel:string -> speaker:string ->
  receiver:string -> message:string -> (address, string) result
val make : address -> uid:string -> digest:string -> source:Yojson.Safe.t -> (t, string) result
val network : address -> string
val operation : address -> string
val slack_prefix : string
val slack_operation : team:string -> channel:string -> message:string -> string
val legacy_slack_operation : message:string -> string
val slack_message_operation : team:string option -> channel:string -> message:string -> string
(** The operation a Slack message becomes: named by workspace, channel and
    timestamp when its workspace is known, by the timestamp alone when it is
    not. The connector names its request with it and channel admission keeps
    that name for the turn, so the receipt the connector holds finds the turn. *)
val discord_operation : message:string -> string
val is_channel_operation : string -> bool
val key : address -> string Keeper_fork_laws.conversation_key
val same_queue : address -> address -> bool
val audience : t -> string
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result

(** Bind a successful send to the original turn, the exact visible answer
    and the provider's returned message id. The adapter must first verify
    the destination and the provider response. *)
val receipt : t -> answer:string -> posted:string -> (string, string) result
val verified : t -> answer:string -> string -> bool
