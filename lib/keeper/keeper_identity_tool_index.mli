(** The tools one admitted turn retained that masc's own descriptor table does
    not name: those of attached services and those Lane Add-ons export. *)
type t

(** What the operator's declaration says of a service's tool. *)
type use =
  | Declared_read
      (** The declaration names it in [read_tools]
          ({!Keeper_oauth_provider.t}). *)
  | Undeclared
      (** It may write, whatever the service says of it while it runs. *)

type offered =
  | Service_tool of use
  | Addon_export of Lane_addon_tool_export.t
      (** What a call does is {!Lane_addon_tool_export.effect_kind}. *)
  | Machine_tool of Machine_tools.served
      (** The shared machines' tool of that name. *)

val declared_use : Keeper_oauth_provider.t -> remote_name:string -> use
val effect_kind : use -> Outside_text_laws.effect_kind

val empty : t
val of_tools :
  descriptors:Keeper_tool_descriptor.t list ->
  Keeper_identity_tools.offered_tool list -> t
(** Capture the exact tools retained by turn admission, without global writes.
    [descriptors] are the turn's frozen capability surface, of which the Add-on
    exports are kept: {!Keeper_tool_descriptor.all_descriptors} holds none. *)
val find : t -> tool_name:string -> offered option
(** [None] when this turn admitted no [tool_name] from a service or an Add-on. *)
