(** The open question sheet: its choices, the free text being typed, and the answer it makes. *)

open Masc_tui_protocol

(** {1 Dedicated Ask Answer Modal State & Pure Transitions} *)

val equal_ask_live_status : Model.ask_live_status -> Model.ask_live_status -> bool

val ask_choice_letters : string
(** Canonical ordered quick-pick choice letters inside the Ask Answer Modal
    (["abcdefhlmnopqrstuvwxyz"], skipping [g]/[i]/[j]/[k] reserved for
    home/free-text/down/up). *)

val ask_choice_hotkey_char : int -> char option

val ask_choice_index_of_char : char -> int option

val empty_ask_question_draft : Model.ask_question_draft

val ask_modal_for : Wire_approvals.ask_row -> Model.ask_modal

val ask_modal_for_lane_addon :
  lang:Masc_tui_core.Say.lang -> Wire_lane_addons.lane_addon_ask_row -> Model.ask_modal
(** The context of the question ends with where the answer goes when the Add-on
    asks for a Keeper. *)

val ask_modal_open :
  ?preselect_choice_1based:int -> Model.t -> Model.ask_modal -> Model.t
(** Shows the window at its first question, on the answer that was left there.
    [preselect_choice_1based] marks a choice of that question. *)

val forget_ask :
  lane_addon_declaration_id:string option -> ask_id:string -> Model.t -> Model.t
(** The server has the answers of this Ask, so nothing is left to finish. *)

val ask_modal_current_question : Model.ask_modal -> Wire_approvals.ask_question option

val ask_modal_rows : Wire_approvals.ask_question -> Model.ask_modal_row list

val ask_modal_current_row : Model.ask_modal -> Model.ask_modal_row option

val ask_question_draft_for :
  Model.t -> Model.ask_modal -> Wire_approvals.ask_question -> Model.ask_question_draft

val ask_question_response :
  Model.t ->
  Model.ask_modal ->
  Wire_approvals.ask_question ->
  Wire_approvals.ask_response option
(** The answer to this question as it would be sent now. The window marks its rows
    from it, so what is marked is what is sent. *)

val ask_modal_all_answered : Model.t -> Model.ask_modal -> bool

val ask_modal_build_answers :
  Model.t ->
  Model.ask_modal ->
  ((string * Wire_approvals.ask_response) list, int) result

val ask_live_status : Model.t -> Model.ask_modal -> Model.ask_live_status
(** Look up this window's question at its Keeper or installation. *)

val ask_modal_move_cursor : delta:int -> Model.ask_modal -> Model.ask_modal

val ask_modal_set_cursor : int -> Model.ask_modal -> Model.ask_modal

val ask_modal_scroll_prompt : ?max_scroll:int -> delta:int -> Model.ask_modal -> Model.ask_modal

val ask_modal_prompt_markdown :
  lang:Masc_tui_core.Say.lang -> compact:bool -> Model.ask_modal -> Wire_approvals.ask_question -> string

val ask_modal_select_question : Model.t -> int -> Model.ask_modal -> Model.ask_modal
(** Goes to a question, with the cursor on its answer. *)

val ask_modal_step_question :
  delta:int -> Model.t -> Model.ask_modal -> Model.ask_modal

val ask_modal_set_editing_free_text : bool -> Model.ask_modal -> Model.ask_modal

val ask_modal_enter_free_text : Model.ask_modal -> Model.ask_modal

(** {2 Changing the answer to the current question}

    Each shows the window as it is then and keeps the answer in the model. *)

val ask_modal_toggle_or_select_choice : int -> Model.t -> Model.ask_modal -> Model.t

val ask_modal_toggle_skip : Model.t -> Model.ask_modal -> Model.t

val ask_modal_set_skipped : Model.t -> Model.ask_modal -> Model.t

val ask_modal_edit_free_text :
  Masc_tui_term.Text_cursor.edit -> Model.t -> Model.ask_modal -> Model.t
(** Edits the typed answer while it is being typed. The answer is one line, so
    a line break or a tab in inserted text becomes a space. *)

val ask_modal_confirm_free_text : Model.t -> Model.ask_modal -> Model.t * bool
(** Makes the typed text the answer. [false] when nothing is typed. *)
