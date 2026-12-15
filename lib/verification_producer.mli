(** Resolve a Task producer's tree for one snapshot or one live review.
    The captured files and the later live tree can differ. *)
type t = private
  | Host of Workspace_verification_store.producer_host * Keeper_meta_contract.keeper_meta option
  | Endpoint of Keeper_meta_contract.keeper_meta

val resolve : config:Workspace.config -> producer:string -> (t, string) result
