type 'a display = Current of 'a | Checking | Outdated | Unavailable of string | Not_read

(** Only a fresh answer with no further request in flight can supply counts. *)
val display : 'a Masc_tui_core.Observed.t -> 'a display

type log_group = Selected_run of string | Run of string | No_run_id

(** The selected run has a section even when only other runs occur in the
    recent window. Each section keeps the order of the server's rows. *)
val log_groups :
  Runtime_state.t ->
  Masc_tui_protocol.Wire_addon_impact.logs ->
  (log_group * Masc_tui_protocol.Wire_infra.system_log_entry list) list

(** The pane and its scroll limit use the same wrapped lines. *)
val lines : width:int -> Model.t -> Detail_text.styled_line list
