(** Whether an operator view Keeper row carries the Keeper's private fields.

    The private fields are what the Keeper did and said on its own: the tool
    names of its newest turns, the reason and preview of its last own turn,
    and its newest metrics lines.

    An Admin session reads them for an Operator Keeper and not for a Person
    Keeper. That is the Keeper's [Private_read] rule
    ([Server_auth_context.keeper_access_scope]). Every Admin session reads the
    same operator view rows, so a row carries them only for a registered
    Operator Keeper. A view any [CanReadState] holder reads carries them for
    no Keeper. *)

type t =
  | Shown
  | Withheld

val of_engine_name : Dashboard_projection_read.audience -> string -> t
(** [Every_reader] is [Withheld] for every Keeper. [Admin_sessions] reads
    {!Runtime_account_access.engine_keeper_admission} for the Keeper's engine
    name; only [Registered_operator_keeper] is [Shown]. *)
