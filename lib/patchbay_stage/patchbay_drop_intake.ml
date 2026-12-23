module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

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
  cable : BL.cable_edge;
  wake : FC.wake_mode;
  exclude_actor : bool;
}

type dock_commit = {
  operator_authority : bool;
  utilities : Patchbay_drop_board.utility_decl list;
  mounted : FC.module_addr list;
  bays : BL.bay_pin list;
  cables : BL.cable_edge list;
  added_cables : committed_cable_meta list;
  removed_cable_ids : string list;
  focus_module : FC.module_addr option;
  layout : BL.rack_layout;
}

type intake_error =
  | Missing_required_answer of string
  | Invalid_answer of { field_id : string; detail : string }
  | Commit_refused of Patchbay_drop_board.refusal_reason
  | Layout_failed of BL.layout_error
  | No_active_intake_session
  | No_latched_target

let intake_error_to_string = function
  | Missing_required_answer fid ->
      Printf.sprintf "missing required answer for '%s'" fid
  | Invalid_answer { field_id; detail } ->
      Printf.sprintf "invalid answer for '%s': %s" field_id detail
  | Commit_refused reason -> Patchbay_drop_board.refusal_reason_to_string reason
  | Layout_failed err -> BL.layout_error_to_string err
  | No_active_intake_session -> "no active sticky intake session"
  | No_latched_target -> "no sticky latched target to drop onto"

(* ------------------------------------------------------------------------- *)
(* Answer extraction, bay-pin materialization & atomic dock commit           *)
(* ------------------------------------------------------------------------- *)

let merge_answers ~prev ~incoming =
  let replaced =
    List.map
      (fun ((k, _) as entry) ->
        match List.assoc_opt k incoming with
        | Some v -> (k, v)
        | None -> entry)
      prev
  in
  let added =
    List.filter (fun (k, _) -> not (Option.is_some (List.assoc_opt k prev))) incoming
  in
  replaced @ added

let get_string_answer ~required ?default ?(trim = true) field_id answers =
  match List.assoc_opt field_id answers with
  | Some (Ans_string s) -> Ok (if trim then String.trim s else s)
  | Some (Ans_int _ | Ans_bool _ | Ans_string_list _) ->
      Error (Invalid_answer { field_id; detail = "expected string answer" })
  | None ->
      if required then
        Error (Missing_required_answer field_id)
      else
        match default with
        | Some d -> Ok d
        | None -> Ok ""

let get_int_answer ~default field_id answers =
  match List.assoc_opt field_id answers with
  | Some (Ans_int n) -> Ok n
  | Some (Ans_string _ | Ans_bool _ | Ans_string_list _) ->
      Error (Invalid_answer { field_id; detail = "expected integer answer" })
  | None -> Ok default

let get_bool_answer ~default field_id answers =
  match List.assoc_opt field_id answers with
  | Some (Ans_bool b) -> Ok b
  | Some (Ans_string _ | Ans_int _ | Ans_string_list _) ->
      Error (Invalid_answer { field_id; detail = "expected boolean answer" })
  | None -> Ok default

let get_string_list_answer ~min_items field_id answers =
  match List.assoc_opt field_id answers with
  | None -> Error (Missing_required_answer field_id)
  | Some (Ans_string _ | Ans_int _ | Ans_bool _) ->
      Error
        (Invalid_answer { field_id; detail = "expected string list answer" })
  | Some (Ans_string_list raw_items) ->
      let cleaned = List.map String.trim raw_items in
      let has_bad =
        List.exists
          (fun s ->
            String.equal s ""
            || Option.is_some (String.index_opt s ' ')
            || Option.is_some (String.index_opt s '.'))
          cleaned
      in
      if has_bad then
        Error
          (Invalid_answer
             {
               field_id;
               detail = "items must be non-empty without spaces or '.'";
             })
      else if List.length cleaned < min_items then
        Error
          (Invalid_answer
             {
               field_id;
               detail =
                 Printf.sprintf "requires at least %d item(s), got %d" min_items
                   (List.length cleaned);
             })
      else
        let uniq = List.sort_uniq String.compare cleaned in
        if List.length uniq <> List.length cleaned then
          Error
            (Invalid_answer { field_id; detail = "duplicate items are not allowed" })
        else
          Ok cleaned
