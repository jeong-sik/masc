(** The attached-service tool names one admitted turn retained. *)
type t

(** What the operator's declaration says of a service's tool. *)
type use =
  | Declared_read
      (** The declaration names it in [read_tools]
          ({!Keeper_oauth_provider.t}). *)
  | Undeclared
      (** It may write, whatever the service says of it while it runs. *)

val empty : t
val of_tools : Keeper_identity_tools.offered_tool list -> t
(** Capture the exact tools retained by turn admission, without global writes. *)
val find : t -> tool_name:string -> use option
(** [None] when this turn admitted no [tool_name] from an attached service. *)
