(** The values of {!Keeper_process_lending_wire} as the modules that own them
    know them. A decoder refuses what this build has no value for. *)

module Lending := Keeper_process_lending_wire

val pool_to_wire : Llm_provider.Provider_admission_state.key -> Lending.pool
val pool_of_wire : Lending.pool -> (Llm_provider.Provider_admission_state.key, string) result

val class_to_wire : Llm_provider.Admission_class.t -> Lending.admission_class
val class_of_wire : Lending.admission_class -> Llm_provider.Admission_class.t

val turn_to_wire : Runtime_account_access.request -> (Lending.account_turn, string) result
(** [Error] for a call that is no Keeper's turn. *)

val turn_of_wire
  :  keeper_name:string
  -> Lending.account_turn
  -> (Runtime_account_access.request, string) result
(** An operator's turn is the turn of [keeper_name]. *)

val grant_to_wire : Runtime_account_access.grant -> Lending.grant
val grant_of_wire : Lending.grant -> (Runtime_account_access.grant, string) result

val standing_to_wire : Runtime_shared_standing.standing -> Lending.standing
val standing_of_wire : Lending.standing -> (Runtime_shared_standing.standing, string) result
val note_to_wire : Runtime_shared_standing.noted -> Lending.note
val note_of_wire : Lending.note -> (Runtime_shared_standing.noted, string) result
