(** The selected wardrobe's private, revision-bound memory painting. *)
val reconcile : now:Masc_tui_core.Clock.Mono.t -> before:Model.t -> Model.t -> Model.t * Cmd.t list
val refresh : Model.t -> Model.t * Cmd.t list
(** Recheck a confirmed missing edition with permission to submit it again. *)
val retry : Model.t -> Model.t * Cmd.t list
val deadline : Model.t -> Masc_tui_core.Clock.Mono.t option
val has_visible_painting : Model.t -> bool
val tick : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
val metadata : now:Masc_tui_core.Clock.Mono.t -> Model.t ->
  Masc_tui_protocol.Wire_wardrobe.scene_request ->
  (Masc_tui_protocol.Wire_wardrobe.scene_status, Msg.http_error) result -> Model.t * Cmd.t list
val image : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_protocol.Wire_wardrobe.scene_request -> string ->
  (Masc_tui_term.Png_decode.rgba_image, Msg.http_error) result -> Model.t * Cmd.t list
