(** Which rows of the Goal detail card hold what, from the top down.

    The card draws from this and its scroll ends by it. *)

open Masc_tui_core
open Masc_tui_protocol

type hold = {
  glyph : Glyph.t;
  tone : Theme.status_token;
  label : Say.t;
}

val stage_of_phase : Wire_goals.goal_phase -> int * hold option
(** The step of the pipeline a Goal is at, and why it stays there. *)

val stepper_rows : Wire_goals.goal_phase -> int
(** One, and another for why it stays there. *)

type gauge = {
  gauge_rect : Rect.t;
  done_count : int;
  total : int;
  observed_at : Clock.Mono.t;
}

type progress =
  | Counted of gauge
  | Uncounted of {
      row : Rect.t;
      reason : string;
    }  (** The Tasks were read, but the server could not count them by Goal. *)

type section = {
  heading : Rect.t;  (** Empty when the section is too short for one. *)
  body : Rect.t;
}

type proof =
  | Rejected of Wire_verification.verification_request
  | Submitted of Wire_verification.verification_request

type criteria_content

type t = {
  content : Rect.t;
  title : Rect.t;  (** Two rows for the title band, or one for the criterion. *)
  stepper : Rect.t;
  progress : progress option;
  note : (Rect.t * string) option;
  warnings : Rect.t;
  criteria : section;
  criteria_content : criteria_content;
  proof : (proof * section) option;
  actions : Rect.t;  (** The keys in the last row, under a rule if there are two. *)
}

val link_warnings : Model.t -> int * int
(** How many Tasks have no Goal, and how many Candle payouts could not be
    attributed. *)

val criteria_content : lang:Say.lang -> headed:bool -> Wire_goals.goal -> criteria_content
(** Criteria, current measurement and procedure shared by the Goal card and Dive. *)

val criteria_lines :
  theme:Theme.t -> area:Rect.t -> criteria_content -> Masc_tui_ui.Markdown.rendered_line list
(** The measure and procedure can contain links. A measurement is literal data. *)

val criteria_max_scroll : theme:Theme.t -> area:Rect.t -> criteria_content -> int

val of_goal :
  bp:Masc_tui_ui.Layout.breakpoint ->
  warn_links:bool ->
  verifications:Wire_verification.verification_request list ->
  Rect.t ->
  Model.t ->
  Wire_goals.goal ->
  t
(** The rect is the inside of the card. [verifications] are the Goal's
    own. [warn_links] when nothing else on the screen shows
    {!link_warnings}. *)

val max_scroll : theme:Theme.t -> lang:Say.lang -> t -> int
(** The criteria and a rejection scroll together, so the longer one decides. *)
