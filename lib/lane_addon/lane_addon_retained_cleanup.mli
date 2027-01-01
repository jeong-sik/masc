(** Cleans up after an instance that this process knows only from its saved record, or hands its resources to the operator. *)

type cleanup_writer = store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t option -> (unit,string) result

val cleanup_writer_key : cleanup_writer Eio.Fiber.key

type detach_outcome =
  | Already_detached
  | In_progress  (* another cleanup of this record is still running *)
  | Started      (* forked; its result is published later *)
  | Finished of Lane_addon_lifecycle.state  (** Its terminal state was durably published. *)

val historical_detach :
  sw:Eio.Switch.t -> ?wait:bool -> Lane_addon_instance.manager ->
  Lane_addon_retained_binding.retained_binding -> (detach_outcome, string) result
(** [wait=true] includes publication. If saving fails, the manager keeps the release for a write-only retry. *)

val retain_unconfirmed :
  Lane_addon_instance.manager -> (string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, Lane_addon_operation.error) result
