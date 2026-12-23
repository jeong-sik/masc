(** Host-authored question posts in Discord Components V2. A single
    selection that exceeds one button row keeps the leading choices
    visible and groups up to eight remaining choices in an overflow menu. Multi-selects use a
    String Select. Values embedded
    in a component are never a tool call or an authorization decision.

    @see <https://docs.discord.com/developers/components/reference> Reference *)

type t
val components_v2 : int
val make :
  ask_id:string -> opener:string -> body:string -> multiple:bool ->
  free_text:bool -> labels:string list -> t option
val body : t -> string
val components : t -> Yojson.Safe.t list
val fields : t -> (string * Yojson.Safe.t) list
(** [flags] and [components] only. The REST layer supplies allowed_mentions,
    an optional message reference and a nonce. *)

val notice_fits : body:string -> notice:string -> bool
(** Whether a nonblank notice fits alongside the original question within
    Discord's combined 4,000-character limit for Text Displays. *)

val settled : body:string -> notice:string -> (string * Yojson.Safe.t) list
(** Keep the V2 flag and the full question body, removing every control.
    Include the notice only when {!notice_fits} allows it. *)

type answer =
  | Button of Connector_choice.selection
  | Menu of Connector_choice.selection list
  | Written of string

type submission = private {
  ask_id : string;
  actor_id : string;
  channel_id : string;
  guild_id : string option;
  message_id : string;
  body : string;
  answer : answer;
}

type initial = private
  | Defer of submission
  | Show_modal of Yojson.Safe.t
  | Refuse

val parse : bot_user_id:string -> Yojson.Safe.t -> initial option
(** Only recognized MASC components and modal submissions are handled.
    A recognized but malformed action receives a private refusal. *)
val matches : submission -> multiple:bool -> free_text:bool -> labels:string list -> bool
