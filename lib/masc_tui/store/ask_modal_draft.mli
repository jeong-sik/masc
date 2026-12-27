(** The open question sheet: its choices, the free text being typed, and the answer it makes. *)

open Masc_tui_protocol

(** {1 Dedicated Ask Answer Modal State & Pure Transitions} *)

val equal_ask_answer_mode : Model.ask_answer_mode -> Model.ask_answer_mode -> bool

val equal_ask_live_status : Model.ask_live_status -> Model.ask_live_status -> bool

val ask_choice_letters : string
(** Canonical ordered quick-pick choice letters inside the Ask Answer Modal
    (["abcdefhlmnopqrstuvwxyz"], skipping [g]/[i]/[j]/[k] reserved for
    home/free-text/down/up). *)

val ask_choice_hotkey_char : int -> char option

val ask_choice_index_of_char : char -> int option

val empty_ask_question_draft : Model.ask_question_draft

val ask_modal_for :
  ?preselect_choice_1based:int -> Wire_approvals.ask_row -> Model.ask_modal

val ask_modal_for_lane_addon :
  lang:Masc_tui_core.Say.lang -> Wire_lane_addons.lane_addon_ask_row -> Model.ask_modal
(** The context of the question ends with where the answer goes when the Add-on
    asks for a Keeper. *)

val ask_modal_current_question : Model.ask_modal -> Wire_approvals.ask_question option

val ask_modal_rows : Wire_approvals.ask_question -> Model.ask_modal_row list

val ask_modal_current_row : Model.ask_modal -> Model.ask_modal_row option

val ask_question_draft_for :
  Model.ask_modal -> Wire_approvals.ask_question -> Model.ask_question_draft

val ask_question_response :
  Model.ask_modal -> Wire_approvals.ask_question -> Wire_approvals.ask_response option

val ask_modal_all_answered : Model.ask_modal -> bool

val escape_discards_draft : Model.ask_modal -> bool
(** Esc in a text editor returns to the choices. Closing the Add-on sheet
    from the choices discards the answers to all its questions. *)

val ask_modal_build_answers :
  Model.ask_modal -> ((string * Wire_approvals.ask_response) list, int) result

val ask_live_status : Model.t -> Model.ask_modal -> Model.ask_live_status
(** Look up this window's question at its Keeper or installation. *)

val ask_modal_move_cursor : delta:int -> Model.ask_modal -> Model.ask_modal

val ask_modal_set_cursor : int -> Model.ask_modal -> Model.ask_modal

val ask_modal_scroll_prompt : ?max_scroll:int -> delta:int -> Model.ask_modal -> Model.ask_modal

val ask_modal_prompt_markdown :
  compact:bool -> Wire_approvals.ask_row -> Wire_approvals.ask_question -> string

val ask_modal_select_question : int -> Model.ask_modal -> Model.ask_modal

val ask_modal_step_question : delta:int -> Model.ask_modal -> Model.ask_modal

val ask_modal_set_editing_free_text : bool -> Model.ask_modal -> Model.ask_modal

val ask_modal_enter_free_text : Model.ask_modal -> Model.ask_modal

val ask_modal_toggle_or_select_choice : int -> Model.ask_modal -> Model.ask_modal

val ask_modal_toggle_skip : Model.ask_modal -> Model.ask_modal

val ask_modal_set_skipped : Model.ask_modal -> Model.ask_modal

val ask_modal_edit_free_text :
  Masc_tui_term.Text_cursor.edit -> Model.ask_modal -> Model.ask_modal
(** Edits the typed answer while it is being typed. The answer is one line, so
    a line break or a tab in inserted text becomes a space. *)

val ask_modal_confirm_free_text : Model.ask_modal -> Model.ask_modal * bool
