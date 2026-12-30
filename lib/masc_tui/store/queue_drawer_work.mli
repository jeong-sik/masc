(** The first tab of the Ctrl+T drawer: what the Keeper does now, what waits for
    a person, and the messages that wait for the Keeper. *)

val rows : Model.t -> keeper:string -> Queue_drawer_page.row list

type run_next = {
  keeper : string;
  request_id : string;
  body : string;
  interrupt_token : string option;
}

val run_next : Model.t -> run_next option
(** The first queued request, while the drawer shows it and this TUI session
    sent it, with the turn whose interruption would be requested. *)

val run_next_label : run_next -> Masc_tui_core.Say.t
(** The list and footer both show whether this includes an interrupt. *)
