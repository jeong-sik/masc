(** Where the panes of the Runtime tabs are.

    What draws a tab, what says how many rows it shows and how far it scrolls,
    and what finds the pane under the mouse all read the split here. *)

open Masc_tui_core
open Masc_tui_protocol

val addons : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t
(** The Add-ons beside the browser, or the package catalog beside a preview. *)

val addon_instances : Rect.t -> Runtime_state.t -> Rect.t * Rect.t
(** Inside the card of the Add-ons: the list, and what is known of the selected
    one below it. That is empty without a selection or room for it. *)

type browser = {
  clients : Rect.t;
  issues : Rect.t;
  heading : Rect.t;  (** Names the client whose tabs are below it. *)
  tabs : Rect.t;
}

val browser : Rect.t -> Runtime_state.t -> browser
(** What stands inside the browser's card. *)

type connectors = {
  list : Rect.t;
  bindings : Rect.t;
  detail : Rect.t;
}

val connectors :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> connectors
(** The list stands over the bindings. Too short for both, the one that has the
    focus gets the whole column and the other is empty. *)

type bindings = {
  gateway : Rect.t;  (** As many of its lines as leave the table a row. *)
  body : Rect.t;  (** The table, or why there is none. *)
  id : Rect.t;  (** The selected binding, in full. Empty when short. *)
  stance : Rect.t;
}

val connector_bindings : Rect.t -> Wire_connectors.connector_row -> bindings
(** What stands inside the card of a connector's bindings. *)

val mcp_clients : Rect.t -> Rect.t * Rect.t
(** Inside the card of the MCP clients: the list, and a summary of the browser
    and the Add-ons below it when there is room. *)

(** {1 Efficiency} *)

type spend = {
  totals : Rect.t;
  charts : Rect.t;
  table : Rect.t;
}

val spend : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> spend

(** {1 The Tools tab, by what it shows} *)

val keeper_skills :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t

type skills = {
  state : Rect.t;
  rejected : Rect.t;  (** Empty when none is. So is [shadowed]. *)
  shadowed : Rect.t;
  heading : Rect.t;
  list : Rect.t;
}

val skills : Rect.t -> Wire_skills.skills_snapshot -> skills
(** What stands inside the card of the skills, from the top down. *)

val quality_gate :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t

val prompts_presets :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Pane_split.t

type usage = {
  totals : Rect.t;
  charts : Rect.t;  (** Empty on a short screen. *)
  buckets : Rect.t;
  failures : Rect.t;  (** Empty on a narrow screen. *)
}

val usage : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> usage
(** Of what is left under the bar, or of the lower part of {!inspected_tool}. *)

val inspected_tool : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t * Rect.t
(** One Tool opened over the tab: what it is, over its {!usage}. *)

val in_focus_order :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t list
(** The panes the keys and the mouse move between, by pane index, for the tab
    that is open and not zoomed. *)
