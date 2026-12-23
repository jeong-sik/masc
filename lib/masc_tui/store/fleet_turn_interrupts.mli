(** Which turn or operation an operator already asked to stop. *)

val set_operation_interrupting :
  keeper:string -> operation_id:string -> interrupting:bool -> Fleet_state.t -> Fleet_state.t

val is_operation_interrupting : keeper:string -> operation_id:string -> Fleet_state.t -> bool

val mark_turn_interrupting : keeper:string -> interrupt_token:string -> Fleet_state.t -> Fleet_state.t
val clear_turn_interrupting : keeper:string -> interrupt_token:string -> Fleet_state.t -> Fleet_state.t
val is_turn_interrupting : keeper:string -> interrupt_token:string -> Fleet_state.t -> bool
val mark_esc_interrupt_attempted_turn :
  keeper:string -> interrupt_token:string -> Fleet_state.t -> Fleet_state.t
val is_esc_interrupt_attempted_turn :
  keeper:string -> interrupt_token:string -> Fleet_state.t -> bool
val mark_esc_interrupt_attempted_op :
  keeper:string -> operation_id:string -> Fleet_state.t -> Fleet_state.t
val is_esc_interrupt_attempted_op :
  keeper:string -> operation_id:string -> Fleet_state.t -> bool
