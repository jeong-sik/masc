(** What a judgment of a Keeper is asked for (RFC
    keeper-events-reach-their-readers D4, D6, D7). [Keeper_access.check] in
    the [masc] library answers it for a caller and a Keeper. *)

type t =
  | Private_read
      (** Its private records: chats, traces, tool results, memory, shell
          output. *)
  | Private_mutate  (** Sending it a turn or a message, and changing it. *)
  | Sandbox_or_stop  (** Starting or stopping its sandbox, and reading it. *)
  | Operator_admin  (** What only the operator of an Operator Keeper does. *)
