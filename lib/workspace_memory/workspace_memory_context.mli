(** One captured workspace inventory shared by HTTP observation and the curator.
    Each store is read independently. Stored file bindings are not revalidated.
    Missing and unreadable stores remain explicit gaps. *)
type t

include module type of struct include Workspace_memory_inventory end

val collect : base_path:string -> (t, string) result
val keepers : t -> keeper list
(** Every discovered Keeper, in discovery order. *)

val fingerprint : t -> string
(** Compute the stable identity from the captured inventory, excluding
    observation time. Uses only its immutable snapshots; does not reread stores.
    Collection and HTTP observation do not compute this identity. *)

(** The inventory {!http_json} writes, before it becomes JSON. [generated_at] is
    the capture time, or the time of the failure when discovery failed. *)
type view =
  { generated_at : float
  ; discovery : (keeper list, string) result
  }

val observe : base_path:string -> view
val http_json : base_path:string -> Yojson.Safe.t
