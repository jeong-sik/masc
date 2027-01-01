(** Evidence for a TypeScript alias reported by Ctags. *)

val has_assignment : name:string -> line:string -> following:string list -> bool
(** Does the named alias start on [line] with an assignment in the supplied
    excerpt? Ignore indentation, quoted text and comments. A later, separate
    declaration of the same name does not confirm the earlier line. *)
