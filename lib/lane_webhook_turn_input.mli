(** Resolves signed deliveries for one Keeper observation. No policy or
    PR state is shared across intake batches. The anonymous transport
    independently observes GitHub's rate limit across batches. *)
type batch
val batch : ?get:Lane_webhook_turn_context.get -> unit -> batch

type content = Body of string | Facts of Yojson.Safe.t
type t = { content : content; writers : Outside_text_writer.identity list }

val max_body_bytes : int

val read :
  batch -> base_path:string -> keeper_name:string -> event_id:string -> t option
(** Check the concrete recipient before any projection or remote lookup.
    Configured projections require the authority of the signed receipt.
    A failed or missing grant never discloses a body. *)
