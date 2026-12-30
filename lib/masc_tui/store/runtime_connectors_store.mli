(** Connectors: filtering, the selected connector and binding, and the names of its channels. *)

open Masc_tui_core
open Masc_tui_protocol

val invalidate : Runtime_state.t -> Runtime_state.t
(** Reads started before the change can no longer refresh the list. *)

val apply_connectors :
  observed_at:Clock.Mono.t -> Wire_connectors.connector_row list -> Runtime_state.t -> Runtime_state.t

val filtered_connectors : Runtime_state.t -> Wire_connectors.connector_row list

val keeps_binding_rows : Wire_connectors.connector_row -> bool
(** Whether the connector keeps binding rows. Slack reports none ([None]):
    each Keeper answers through its own app, so there is nothing to bind. *)

val bindable_connectors : Runtime_state.t -> Wire_connectors.connector_row list
(** {!filtered_connectors} that keep binding rows: the connectors a bind
    form may name. *)

val selected_connector : Runtime_state.t -> Wire_connectors.connector_row option

type gateway_line =
  | Socket of Wire_connectors.connector_gateway
  | Trigger of string
  | Directory of Wire_connectors.server_directory
  | Bot_and_trigger of Wire_connectors.server_directory * string

val gateway_lines : Wire_connectors.connector_row -> gateway_line list
(** What is said of a connector's gateway above its bindings, most urgent first:
    a short card keeps the first ones. *)

val selected_connector_binding : Runtime_state.t -> Wire_connectors.connector_binding option
(** The selected row of the selected connector's binding list. *)

val connector_channel_name :
  connector_id:string -> channel_id:string -> Runtime_state.t -> string option
(** The channel name seen for [channel_id], from the fetched name page. *)

val connector_name_page :
  connector_id:string -> scope:Wire_connectors.connector_name_scope ->
  Runtime_state.t -> Wire_connectors.connector_names_page Observed.t

val update_connector_name_page :
  connector_id:string -> scope:Wire_connectors.connector_name_scope ->
  (Wire_connectors.connector_names_page Observed.t -> Wire_connectors.connector_names_page Observed.t) ->
  Runtime_state.t -> Runtime_state.t

val connector_target_names :
  connector_id:string -> scope:Wire_connectors.connector_name_scope ->
  Runtime_state.t -> Wire_connectors.connector_name_mapping list

val connector_channel_names :
  connector_id:string -> Runtime_state.t -> Wire_connectors.connector_name_mapping list

val connector_bindings : Masc_tui_protocol.Wire_connectors.connector_row -> Masc_tui_protocol.Wire_connectors.connector_binding list
