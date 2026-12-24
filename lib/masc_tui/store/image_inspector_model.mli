(** The image opened over the screen: which one, how far it is zoomed and panned, and where it lies. *)

open Masc_tui_core
open Masc_tui_protocol

val current_inspected_image :
  Model.image_inspector_state -> Wire_chat_history.retained_image option

val open_image_inspector :
  read:Observed.read ->
  images:Wire_chat_history.retained_image list ->
  ?index:int ->
  Model.t ->
  Model.t

val close_image_inspector : Model.t -> Model.t

val inspector_zoom_by :
  factor:float -> Model.image_inspector_state -> Model.image_inspector_state

val inspector_reset_view : Model.image_inspector_state -> Model.image_inspector_state

val inspector_pan_by :
  dx:float -> dy:float -> Model.image_inspector_state -> Model.image_inspector_state

val inspector_select_delta :
  read:Observed.read ->
  delta:int ->
  Model.image_inspector_state ->
  Model.image_inspector_state

val inspector_viewport_window :
  img_px:int * int ->
  zoom:float ->
  pan_x:float ->
  pan_y:float ->
  cols:int ->
  rows:int ->
  Masc_tui_term.Graphics.viewport_window

val inspector_modal_rect : outer:Rect.t -> Rect.t

val inspector_canvas_rect_of_modal : Rect.t -> Rect.t

val image_inspector_viewport_rect : model:Model.t -> Rect.t option
