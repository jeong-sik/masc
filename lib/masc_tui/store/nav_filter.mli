(** The filter of the surface in front: what it says, and setting it. *)

val current_filter_query : Model.t -> string

val set_active_filter_query : string -> Model.t -> Model.t * Cmd.t list
(** Set the filter of what is on screen. When the filter moves the Repos
    cursor to another repository, the commands ask for its activity. *)

val edit : (string -> string) -> Model.t -> Model.t * Cmd.t list
(** As {!set_active_filter_query}, from what the filter says now. A Wiki filter
    that now searches for something else also sends its {!wiki_search}. *)

val wiki_search : Model.t -> Cmd.t list
(** The search the server does for the filter of the Wiki. Nothing when another
    surface is in front, the filter is blank or its answer is already here. *)

val follow_selected_repository : Model.t -> Model.t * Cmd.t list
(** On the Repos changes tab of Infra with no inspector open, when the Repos
    cursor is on a repository the changes slot does not answer for: points the
    slot at that repository and asks for its activity, and for its detail
    unless a fresh one is held. In any other case it returns the model as it
    is. *)
