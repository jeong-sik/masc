(** What putting one model in the place of another leaves of the steps. *)

open Masc_tui_protocol

val made_one :
  Wire_models.t ->
  owners:Wire_models_write.owner list ->
  service:string ->
  model:string ->
  Wire_models_write.replacement ->
  int
(** How many steps of these lists are gone with it. The server keeps one of two
    that come to be the same, as the later would have nobody new to call. *)
