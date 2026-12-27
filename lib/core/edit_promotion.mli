(** What became of an operator's edit of a file this build ships, once it was
    offered to the store that keeps overrides of that file. *)
type t =
  | Promoted of { key : string }  (** The edit is saved as [key]'s override. *)
  | Override_exists of { key : string }
      (** [key] already has another saved override; nothing was written. *)
  | Not_promotable of { reason : string }
      (** The edit maps to no single override, or the store could not be read
          or written; nothing was written. *)
