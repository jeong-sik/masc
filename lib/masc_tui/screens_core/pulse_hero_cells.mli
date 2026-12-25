(** What the band across the top of Pulse says, before it is drawn. *)

type word = {
  text : string;
  style : Masc_tui_term.Style.t;
}

type row =
  | Ends of word * word
      (** One word at each end. The right one is cut when it is long. *)
  | Alert of word * word
      (** The right word is an alert: it is cut only when the row is too narrow
          for it, and the left one gets the rest. *)
  | Bar of float option * word
      (** A share between 0 and 1 as a bar, and a word at the right end. *)
  | Trend of word * Masc_tui_ui.Chart.Series.sample array
      (** A word, and a sparkline at the right end. *)

type t

val read :
  model:Masc_tui_store.Model.t ->
  theme:Masc_tui_core.Theme.t ->
  groups:Masc_tui_protocol.Keeper_companies.company_group list ->
  t

val four : t -> row list list
(** Fleet, cost, tasks and memory: four cells of three rows. *)

val two : t -> row list list
(** The same in two cells of two rows, for a low or narrow screen. *)

val latest_velocity : Masc_tui_store.Model.t -> (float * float) option
(** The input and output tokens a minute that were read last. *)
