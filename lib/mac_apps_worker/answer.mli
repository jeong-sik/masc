(** What goes back to the host. *)

type t = Run.answer

val only : Part.t list -> t
(** What a look gives: no steps. *)

type refusal =
  | Wrong of string  (** Other arguments can do. *)
  | Unable of string  (** Nothing can, before somebody has done something about it. *)

val result : ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> (t, refusal) result -> Mcp_protocol.Mcp_types.tool_result
(** A refusal says that nothing was done. An answer has its pictures between the
    words. Whoever looks at the call later finds in its structured content what
    each step did and what each picture shows. The pictures are marked as being
    for the Keeper, so the host does not hand them over as files of the reply.
    When not all of them have room, the first ones give way. *)
