(** What the server asks of a Keeper process's Owner, and what the process says
    of itself, between the wire and the types both ends work with. *)

module Own = Keeper_own_process
module Wire = Keeper_process_wire

(** {1 The server's end} *)

val command_to_wire : 'a Own.command -> (Wire.owner_command, string) result
(** An error names a change of the meta that has no remote meaning. *)

val answer_of_wire : 'a Own.command -> Wire.owner_outcome -> ('a, Own.refusal) result

val rest_refusal_of_wire
  :  Wire.rest_refusal
  -> (Keeper_turn_slot.autonomous_block, Own.refusal) result

val observation_of_wire : Wire.projection -> (Own.observation, string) result
val admission_to_wire : Keeper_stimulus_delivery.admission -> Wire.stimulus_admission
val stimulus_answer_of_wire : Wire.stimulus_outcome -> Keeper_stimulus_delivery.answer

(** {1 The process's end} *)

val run_command : base_path:string -> keeper_name:string -> Wire.owner_command -> Wire.owner_outcome

val rest :
  base_path:string ->
  keeper_name:string ->
  defer_to_chat:bool ->
  resting:(unit -> unit) ->
  Wire.rest_refusal option
(** Run [resting] in the place of a turn, so that none starts, or say what
    keeps the Keeper from it. *)

val observation_to_wire : Own.observation -> pending_stimuli:int -> Wire.projection

val deliver :
  base_path:string ->
  keeper_name:string ->
  Wire.stimulus_admission ->
  Keeper_event_queue.stimulus ->
  Wire.stimulus_outcome
(** Put the stimulus in the Keeper's durable queue, and wake the Keeper when it
    is new there. *)
