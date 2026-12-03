(** Read-only lookups over Keeper_registry.

    These are O(n) scans across all registered keepers; they do not
    need access to the internal Atomic state primitive and instead
    consume [Keeper_registry.all] snapshots. Keeping them out of the
    registry's mutator-rich core isolates the read API from the CAS
    retry loops. *)

open Keeper_registry_types

let find_by_name name =
  Keeper_registry.all ()
  |> List.find_opt (fun (v : registry_entry) -> String.equal v.name name)
;;

let find_by_name_in_base_path ~base_path name =
  Keeper_registry.all ~base_path ()
  |> List.find_opt (fun (v : registry_entry) -> String.equal v.name name)
;;
