(** Why one Keeper is answered by the model it is answered by. Every sentence
    comes from what the server states of the Keeper's next turn. *)

open Masc_tui_protocol

val keeper :
  clock:Models_words.clock -> Wire_models.t -> Wire_models.keeper -> Models_sentence.t list
