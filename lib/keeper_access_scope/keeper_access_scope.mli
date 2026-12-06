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

(** How an MCP tool touches Keepers: the Keeper slot every row of the tool
    catalog carries (RFC keeper-events-reach-their-readers D7, 도구마다 적는
    Keeper 칸). *)
type column =
  | No_keeper
      (** Carries no Keeper's private records and moves no Keeper. Status
          fields may be carried. *)
  | Names_keeper of
      { argument : string  (** The input argument holding a Keeper's name. *)
      ; scope : t  (** What the call is judged for on that Keeper. *)
      }
      (** One argument names a Keeper, and the call is judged on it before
          its handler runs. *)
  | Resolves_keeper
      (** Another argument (a list, a schedule id, a confirmation token) or
          no argument points at a Keeper; the handler judges the Keeper it
          finds. *)
  | Carries_keepers
      (** Carries rows or private fields of several Keepers; the handler
          leaves out what the caller may not read. *)
  | Own_keepers
      (** Selects only the caller's own Keepers, or a Keeper turn's own
          Keeper; nothing is judged. *)
