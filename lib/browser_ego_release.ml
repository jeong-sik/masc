module Window = Browser_ego_native_window
module Laws = Browser_input_laws
type 'why unreleased_of = 'why Laws.unreleased =
  | Receipt_with_dialog | Void_answer | Undeclared_answer | Never_returned
  | Native_window_unconfirmed of 'why | Conflicting_evidence
type unreleased = Window.unconfirmed unreleased_of
type resolution = Laws.resolution = Transient | Permanent
let resolution_to_wire = function Transient -> "transient" | Permanent -> "permanent"
type refusable_gesture = Laws.refusable_gesture = Click | Double_click | Drag_and_drop
type ('completion,'why) answer_of = ('completion,'why) Laws.step_answer =
  | Receipt_without_dialog | Native_window_tail of 'completion
  | Refused_before_press of resolution | Unreleased of 'why unreleased_of
type answer = (Window.completion,Window.unconfirmed) answer_of
type 'completion evidence_of = 'completion Laws.evidence = Receipt_step of int | Window_step of 'completion
type 'completion proof_of = 'completion Laws.proof =
  | Released_by_receipts of int list | Completed_by_evidence of 'completion evidence_of list
type 'completion settled_of = 'completion Laws.settled = No_hold | Released of 'completion proof_of
type settled = Window.completion settled_of
type 'why doubt_of = 'why Laws.doubt = {index : int; answer : 'why unreleased_of}
type 'why unconfirmed_of = 'why Laws.unconfirmed = Step_not_released of 'why doubt_of | Held_by_script_report
type unconfirmed = Window.unconfirmed unconfirmed_of
type ('completion,'why) verdict_of = ('completion,'why) Laws.verdict =
  | Settled of 'completion settled_of | Unconfirmed of 'why unconfirmed_of
type t = (Window.completion,Window.unconfirmed) verdict_of
type ('completion,'why) report_of = ('completion,'why) Laws.report =
  | Agreed of ('completion,'why) verdict_of | Contradicted of 'why unconfirmed_of
type report = (Window.completion,Window.unconfirmed) report_of
let declared_members = ["popups"; "dialog"]
let popup_members = ["label"; "targetId"]
let popup_required_string_members = ["label"; "targetId"]
let receipt_contract =
  let strings values = `List (List.map (fun value -> `String value) values) in
  `Assoc ["declaredMembers",strings declared_members;"popupMembers",strings popup_members;
    "requiredPopupStringMembers",strings popup_required_string_members]
let distinct_members fields =
  let names = List.map fst fields in
  List.length (List.sort_uniq String.compare names) = List.length names
let nonempty_string_member key fields = match List.assoc_opt key fields with
  | Some (`String text) -> text <> ""
  | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) -> false
let popup_declared = function
  | `Assoc fields ->
    distinct_members fields
    && List.for_all (fun (member, _) -> List.mem member popup_members) fields
    && List.for_all (fun key -> nonempty_string_member key fields) popup_required_string_members
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
let popups_declared fields = match List.assoc_opt "popups" fields with
  | None -> true
  | Some (`List popups) -> List.for_all popup_declared popups
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) -> false
let answer_of_json value = Laws.answer_of_said (match value with
  | `Assoc fields ->
    let declared = distinct_members fields
      && List.for_all (fun (member, _) -> List.mem member declared_members) fields
      && popups_declared fields in
    let dialog = match List.assoc_opt "dialog" fields with
      | None -> Laws.No_dialog
      | Some (`Assoc _) -> A_dialog
      | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) -> Not_a_dialog in
    A_receipt (declared, dialog)
  | `Null -> Null
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Another_value)
let of_unreleased answer = Unreleased answer
let resolution_error_name = "ElementResolutionError"
let resolution_of_wire = function
  | "transient" -> Some Transient
  | "permanent" -> Some Permanent
  | _ -> None
let answer_of_error gesture value = Laws.answer_of_error gesture (match value with
  | `Assoc fields when distinct_members fields && List.length fields = 2 ->
    (match List.assoc_opt "name" fields, List.assoc_opt "kind" fields with
     | Some (`String name), Some (`String kind) when name = resolution_error_name ->
       (match resolution_of_wire kind with
        | Some resolution -> Laws.Target_not_resolved resolution
        | None -> Another_error)
     | (None | Some _), (None | Some _) -> Another_error)
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Another_error)
let answer_of_window ~expected completion =
  if Window.matches completion expected then Ok (Native_window_tail completion)
  else Error "native input completion belongs to another invocation"
let page_of (page:Window.page) = {Laws.space=page.space_id;label=page.native.label;target=page.native.target_id;
  opened=(match page.native.opened_by with
    | Browser_surface.Agent_created -> Laws.By_agent | Unknown_origin -> Origin_unknown)}
let binding_of completion =
  let binding = Window.binding completion in
  {Laws.of_command=binding.command_id;of_generation=binding.generation;at_step=binding.step_index;
   source=page_of binding.source;current=page_of binding.current}
let judge answers = Laws.judge Window.same_completion binding_of answers
let heard ~says_released answers failed_step =
  Laws.heard Window.same_completion binding_of says_released answers failed_step
let unreleased_description = function
  | Receipt_with_dialog -> "a dialog that cut it short"
  | Void_answer -> "void"
  | Undeclared_answer -> "a value the SDK does not declare"
  | Never_returned -> "nothing"
  | Native_window_unconfirmed _ -> "an unconfirmed native input window"
  | Conflicting_evidence -> "contradictory input-completion evidence"
let describe = function
  | Step_not_released {index; answer} -> Printf.sprintf "step %d answered %s" index (unreleased_description answer)
  | Held_by_script_report -> "the script reports a held input"
