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

  val let_go : t -> unit
  (** What a run leaves behind in an app is over after {!Active.while_}. This looks
      for apps where it is, so it is to be called from time to time. *)

  val stop : t -> unit
  (** {!Ending.now}, for the end of the program. Every app is let go. *)
end
