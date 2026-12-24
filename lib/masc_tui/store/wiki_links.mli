(** The links of a wiki page: which one is picked, following it, and going back. *)

open Masc_tui_core

val step_wiki_link :
  now:Clock.Mono.t -> delta:int -> Model.t -> Model.t * Cmd.t list
(** Select the next ([delta > 0]) or previous body link of the shown wiki page
    that goes to an existing page, scrolling it into view. *)

val wiki_link_back_ready : Model.t -> bool
(** The Wiki page card is active and its page was reached by a body link. *)

val wiki_link_back : Model.t -> Model.t * Cmd.t list
(** Return to the page the shown wiki page was reached from by a body link,
    with that page's scroll and link. *)

val wiki_selected_link_target : Knowledge_state.t -> (string * string) option
