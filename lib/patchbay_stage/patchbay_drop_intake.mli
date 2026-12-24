(** What a drop asks the person, how an answer is read, and the change the drop makes. *)

type intake_option = {
  key : string;
  label : string;
}

type intake_question_kind =
  | Q_ident of { placeholder : string; suggestions : string list }
  | Q_slug of { placeholder : string; suggestions : string list }
  | Q_select_one of { options : intake_option list; default_key : string option }
  | Q_positive_int of { min_value : int; default_value : int }
  | Q_string_list of { min_items : int; default_items : string list }
  | Q_bool of { default_value : bool }
  | Q_confirm_operator_authority of { detail : string }

type intake_question = {
  field_id : string;
  prompt_ko : string;
  required : bool;
  kind : intake_question_kind;
}

type intake_answer =
  | Ans_string of string
  | Ans_int of int
  | Ans_bool of bool
  | Ans_string_list of string list

type committed_cable_meta = {
  cable : Patchbay_bay_layout.cable_edge;
  wake : Patchbay_first_class.wake_mode;
  exclude_actor : bool;
}

type dock_commit = {
  operator_authority : bool;
  utilities : Patchbay_drop_board.utility_decl list;
  mounted : Patchbay_first_class.module_addr list;
  bays : Patchbay_bay_layout.bay_pin list;
  cables : Patchbay_bay_layout.cable_edge list;
  added_cables : committed_cable_meta list;
  removed_cable_ids : string list;
  focus_module : Patchbay_first_class.module_addr option;
  layout : Patchbay_bay_layout.rack_layout;
}

type intake_error =
  | Missing_required_answer of string
  | Invalid_answer of { field_id : string; detail : string }
  | Commit_refused of Patchbay_drop_board.refusal_reason
  | Layout_failed of Patchbay_bay_layout.layout_error
  | No_active_intake_session
  | No_latched_target

val intake_error_to_string : intake_error -> string

val merge_answers : prev:('a * 'b) list -> incoming:('a * 'b) list -> ('a * 'b) list

val get_string_answer :
  required:bool -> ?default:string -> ?trim:bool -> string -> (string * intake_answer) list ->
  (string, intake_error) result

val get_int_answer :
  default:int -> string -> (string * intake_answer) list -> (int, intake_error) result

val get_bool_answer :
  default:bool -> string -> (string * intake_answer) list -> (bool, intake_error) result

val get_string_list_answer :
  min_items:int -> string -> (string * intake_answer) list ->
  (string list, intake_error) result
