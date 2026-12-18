(** Which waits the server pushes to the browsers the operator's Admin
    accounts saved (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md).

    The server's sender lists its waits by {!pushed}, and the dashboard reads
    it on each waiting row. A browser that receives the pushes leaves to them
    exactly the waits they bring, and tells the others itself. *)

(** Whose wait it is. *)
type wait =
  | Keepers_wait of string
      (** A question or a held tool call of the Keeper with this engine name. *)
  | Gate_request of
      { keeper_name : string  (** the engine name of the Keeper that asks *)
      ; waits_for_person : bool
            (** {!Keeper_gate_person.waits_for_person}: false while the Auto
                Judge takes the row. *)
      }
  | Goal_confirmation  (** A Goal whose completion needs a confirmation. *)

val pushed : wait -> (bool, string) result
(** Only the operator's own Keepers count: a question or an approval of a
    person's Keeper is for that person. A Gate row counts only while it waits
    for a person. A Goal belongs to no Keeper, so every confirmation is pushed.
    [Error] when the authorization zone cannot say whose Keeper asks. *)
