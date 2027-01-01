(** One captured workspace inventory shared by [Query.workspaceMemoryContext]
    and the curator.
    Each store is read independently. Stored file bindings are not revalidated.
    Missing and unreadable stores remain explicit gaps. *)
type t

include module type of struct include Workspace_memory_inventory end

type original_state =
  | In_snapshot
  | Merged_or_revised
  | Archived_by_molt
  | Not_in_snapshot
  | Unresolved
[@@deriving enumerate]

val observe_originals
  :  base_path:string
  -> reads_keeper:(string -> bool)
  -> sources:(string * string) list
  -> keeper_id:string
  -> memory_id:string
  -> original_state
(** [sources] pairs Keeper names with the exact original ordinary IDs on
    the requested page. Observe each permitted store once using the Curator's
    writer checks. The result retains only the requested states. Further
    queries about unrequested IDs, even from the same Keeper, are [Unresolved].
    [Not_in_snapshot] makes no claim about validity. *)

val observe_statements
  :  base_path:string
  -> reads_keeper:(string -> bool)
  -> sources:(string * string) list
  -> keeper_id:string
  -> memory_id:string
  -> string observation
(** Current ordinary statements for the requested Keeper and memory pairs.
    Uses the same discovery and writer confirmation as {!observe_originals}.
    A discovered, readable store with no such current statement, or an absent
    store, yields [Missing]. Read failures never assert absence. Only
    [Available] carries a statement. *)

val collect : base_path:string -> (t, string) result
val keepers : t -> keeper list
(** Every discovered Keeper, in discovery order. *)

type ordinary_basis = private
  { image : Keeper_memory_commit_notifications.snapshot
  ; successors : string Set_util.StringMap.t option
  }
(** [Some] gives the immediate successors on chains reaching current facts.
    [None] attests only to the current snapshot. A covered journal suffix can
    coexist with unreadable entries. Its departures remain unavailable. *)

val ordinary_bases : t -> ordinary_basis Set_util.StringMap.t
(** Snapshot identities vouched for by an open writer with a matching
    journal tail and covered suffix. An unchecked writer or a gap in that
    suffix supplies no identity. *)

val fingerprint : t -> string
(** Compute the stable identity from the captured inventory, excluding
    observation time. Uses only its immutable snapshots; does not reread stores.
    Collection and {!observe} do not compute this identity. *)

(** The inventory as a query answers it. [generated_at] is the capture time, or
    the time of the failure when discovery failed. *)
type view =
  { generated_at : float
  ; discovery : (keeper list, string) result
  }

val observe : base_path:string -> view
