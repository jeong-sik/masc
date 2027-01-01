(** One Keeper observation can share a public PR response across deliveries.
    Each delivery resolves its own recipient and binding authority. Only
    GitHub's wait deadline carries over to subsequent observations. *)
type batch
val batch : ?get:Lane_webhook_turn_context.get -> unit -> batch

type content = Body of string | Facts of Yojson.Safe.t
type t = { content : content; writers : Outside_text_writer.identity list }

val max_body_bytes : int

val read :
  batch -> base_path:string -> keeper_name:string -> event_id:string -> t option
(** Check the concrete recipient and the signed receipt's authority revision
    even on a cache hit. Check both again after an external request.
    A failed or missing grant never discloses a body. *)
