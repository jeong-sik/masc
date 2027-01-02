(** What the host asks of the worker, and its answers. *)

open Mac_apps.Mac_port

type limits = {
  picture : View.limits;
  longest_run : float;  (** Seconds after which a run begins no further step. *)
  max_reply_bytes : int;
}

val tools : Mcp_protocol.Mcp_types.tool list
(** As the host lists them. *)

module Make (Mac : S) : sig
  type t

  val create : limits -> Clock.t -> t

  val answer :
    ?id:Mcp_protocol.Jsonrpc.id -> t -> string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result
  (** Waits for macOS, for the app and for other runs in it, so it is for a
      thread of its own. Several can be under way at the same time. *)

  val until_told : t -> unit
  (** Returns as soon as there is an app to look after. *)

  val look_after : t -> unit
  (** What a run leaves behind in an app is over after {!Active.while_}, or when somebody
      has come to the app. This looks for both, so it is to be called again after each
      {!Active.glance}. *)

  val until_a_run : t -> unit
  (** Returns as soon as a run goes on. *)

  val look_at_their_hands : t -> unit
  (** Somebody at the Mac can be on their way to another app by a shortcut, and macOS says
      nothing of its keys as soon as they are up. So this is to be called again after each
      {!Hands.glance} while a run goes on. *)

  val stop : t -> unit
  (** {!Ending.now}, for the end of the program. Every app is let go, and somebody at the
      Mac who is in that of a run has the keyboard in their own window again. *)
end
