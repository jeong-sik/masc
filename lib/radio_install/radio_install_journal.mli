(** A publication changes the patch first. The declaration is the commit
    point. Bind the recovery record to the exact paths and parent directories
    supplied by the installer. No path from disk is used as a write target. *)

type file = {
  path : string;
  parent : (int * int) option;
  was : Fs_compat.owned_regular_file_range option;
}

type pair = { declaration : file; patch : file }

val path : declaration:string -> string
val limit : int

val prepare :
  pair -> staged:Unix.stats -> next_patch:string -> next_declaration:string -> string
(** Encode the former patch, the identity of the staged replacement, and
    the two declaration states before renaming the staged patch. *)

type decision = Original | Restore of string option | Published

val decide : pair -> string -> (decision, string) result
(** Only the staged patch with the original declaration permits restoration.
    A changed file or an unreadable record blocks further publication. *)
