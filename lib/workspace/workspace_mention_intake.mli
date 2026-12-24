(** Durable ownership of a pending text mention, before the Keeper intake
    and the workspace delivery receipt can be committed separately. *)

type t =
  | Assigned of Keeper_id.Keeper_name.t
  | Unassigned of (Keeper_id.Keeper_name.t -> (unit, string) result)

val pending :
  Workspace_utils_backend_setup.config -> Workspace_broadcast.broadcast_delivery ->
  (t, string) result
(** Used only by the workspace delivery handler under its writer lock.
    A new owner must be committed before appending to its transcript.
    A retry may repair delivery to the same owner, never transfer it. *)

val confirmed :
  Workspace_utils_backend_setup.config -> Workspace_broadcast.broadcast_delivery ->
  (Keeper_id.Keeper_name.t option, string) result
(** A terminal receipt can repair a missed wake only at its recorded
    destination. Pre-assignment receipts have no saved owner. *)
