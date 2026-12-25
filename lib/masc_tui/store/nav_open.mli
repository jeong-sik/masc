(** Opens and closes an overlay, the settings, an inspector, or what a menu line names. *)

open Masc_tui_core

val navigate_menu_target :
  ?keep_sidebar_focus:bool -> Model.t -> Nav.menu_target -> Model.t * Cmd.t list

val activate_sidebar_cursor : Model.t -> Model.t * Cmd.t list

val open_overlay : Model.t -> Nav.overlay -> Model.t * Cmd.t list

val open_incidents : Model.t -> Model.t * Cmd.t list
(** From the top of the list, with every incident marked read. *)

val open_settings_at :
  target:Masc_tui_protocol.Wire_config.config_target ->
  Nav.settings_tab ->
  Model.t ->
  Model.t * Cmd.t list
(** The settings of [target]. A search left in the settings stays. *)

val open_global_settings :
  ?search_query:string -> Model.t -> Model.t * Cmd.t list

val select_settings_tab : Model.t -> Nav.settings_tab -> Model.t * Cmd.t list

val open_inspector : Model.t -> Nav.inspector -> Model.t * Cmd.t list

val close_inspector : ?preserve_overlay:bool -> Model.t -> Model.t * Cmd.t list

val rbac_denied_nav : Model.t -> Rbac.deny_reason -> Model.t * Cmd.t list
