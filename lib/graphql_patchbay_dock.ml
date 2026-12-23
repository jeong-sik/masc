module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module FC = Patchbay_first_class
module Patchbay_drop_board = Patchbay_drop_board
module Patchbay_drop_intake = Patchbay_drop_intake

type draft =
  { patch_id : string
  ; toml : string
  }

type drop =
  { draft : draft
  ; subject : Patchbay_drop_board.drag_subject
  ; target : Patchbay_drop_board.snap_target
  ; answers : (string * Patchbay_drop_intake.intake_answer) list
  }

type 'patch drop_outcome =
  | Docked of
      { patch : 'patch
      ; focus : FC.module_addr option
      }
  | Needs_answers of
      { questions : Patchbay_drop_intake.intake_question list
      ; rejected : Patchbay_dock.rejection option
      }
  | Refused of Patchbay_drop_board.refusal_reason
  | Invalid_draft of string

type drag =
  { dragged_over : draft
  ; dragged : Patchbay_drop_board.drag_subject
  ; targets : Patchbay_drop_board.snap_target list
  }

type drag_outcome =
  | Targets_checked of (unit, Patchbay_drop_board.refusal_reason) result list
  | Targets_invalid_draft of string

(* ------------------------------------------------------------------------- *)
(* Enums. graphql 0.14.0 compares enum values with (==), so both types hold   *)
(* only constructors without arguments.                                       *)
(* ------------------------------------------------------------------------- *)

(* Restated so that a template added to the engine does not compile here
   until it has a name. *)
type template = Patchbay_drop_board.module_template =
  | Tpl_keeper
  | Tpl_group
  | Tpl_goal
  | Tpl_fusion
  | Tpl_board
  | Tpl_schedule
  | Tpl_addon
  | Tpl_tool
  | Tpl_utility_gate
  | Tpl_utility_switch
[@@deriving enumerate]

let template_name = function
  | Tpl_keeper -> "KEEPER"
  | Tpl_group -> "GROUP"
  | Tpl_goal -> "GOAL"
  | Tpl_fusion -> "FUSION"
  | Tpl_board -> "BOARD"
  | Tpl_schedule -> "SCHEDULE"
  | Tpl_addon -> "ADDON"
  | Tpl_tool -> "TOOL"
  | Tpl_utility_gate -> "UTILITY_GATE"
  | Tpl_utility_switch -> "UTILITY_SWITCH"

type refusal_code =
  | Output_only_target
  | No_compatible_ports
  | Incompatible_payload_refs
  | Operator_authority_required
  | Turnless_cycle
  | Out_of_bounds
  | Invalid_layout
  | Cable_not_found
  | Duplicate_cable
  | Invalid_pair
[@@deriving enumerate]

let refusal_code_of = function
  | Patchbay_drop_board.Refuse_output_only_target _ -> Output_only_target
  | Patchbay_drop_board.Refuse_no_compatible_ports _ -> No_compatible_ports
  | Patchbay_drop_board.Refuse_incompatible_payload_refs _ -> Incompatible_payload_refs
  | Patchbay_drop_board.Refuse_operator_authority_required _ -> Operator_authority_required
  | Patchbay_drop_board.Refuse_turnless_cycle _ -> Turnless_cycle
  | Patchbay_drop_board.Refuse_out_of_bounds_dock _ -> Out_of_bounds
  | Patchbay_drop_board.Refuse_invalid_patch_layout _ -> Invalid_layout
  | Patchbay_drop_board.Refuse_cable_not_found _ -> Cable_not_found
  | Patchbay_drop_board.Refuse_duplicate_cable _ -> Duplicate_cable
  | Patchbay_drop_board.Refuse_invalid_subject_target_pair _ -> Invalid_pair

let refusal_code_name = function
  | Output_only_target -> "OUTPUT_ONLY_TARGET"
  | No_compatible_ports -> "NO_COMPATIBLE_PORTS"
  | Incompatible_payload_refs -> "INCOMPATIBLE_PAYLOAD_REFS"
  | Operator_authority_required -> "OPERATOR_AUTHORITY_REQUIRED"
  | Turnless_cycle -> "TURNLESS_CYCLE"
  | Out_of_bounds -> "OUT_OF_BOUNDS"
  | Invalid_layout -> "INVALID_LAYOUT"
  | Cable_not_found -> "CABLE_NOT_FOUND"
  | Duplicate_cable -> "DUPLICATE_CABLE"
  | Invalid_pair -> "INVALID_PAIR"

(* ------------------------------------------------------------------------- *)
(* Inputs. GraphQL has no input union, so an input that is one of several     *)
(* things takes a field per thing and exactly one of them is set.             *)
(* ------------------------------------------------------------------------- *)

let one_of ~input = function
  | [ value ] -> value
  | [] -> Error (input ^ ": set one field")
  | _ :: _ :: _ -> Error (input ^ ": set only one field")

let collect results =
  List.fold_right
    (fun result acc ->
      Result.bind acc (fun rest ->
          Result.map (fun value -> value :: rest) result))
    results (Ok [])

let subject_of bound template from_jack from_card =
  one_of ~input:"PatchbayDockSubjectInput"
    (List.filter_map Fun.id
       [ Option.map
           (fun raw ->
             Result.map
               (fun addr -> Patchbay_drop_board.Drag_module_bound addr)
               (FC.parse_module_addr raw))
           bound
       ; Option.map (fun tpl -> Ok (Patchbay_drop_board.Drag_module_template tpl)) template
       ; Option.map
           (fun raw ->
             Result.map
               (fun jack -> Patchbay_drop_board.Drag_cable_from_jack jack)
               (FC.parse_out_jack raw))
           from_jack
       ; Option.map
           (fun raw ->
             Result.map
               (fun addr -> Patchbay_drop_board.Drag_cable_from_card addr)
               (FC.parse_module_addr raw))
           from_card
       ])

type bay_slot =
  { bay_index : int
  ; slot_index : int
  }

let target_of bay_gap bay_slot cable_splice in_jack in_card =
  one_of ~input:"PatchbayDockTargetInput"
    (List.filter_map Fun.id
       [ Option.map
           (fun insert_index -> Ok (Patchbay_drop_board.Snap_bay_gap { insert_index }))
           bay_gap
       ; Option.map
           (fun { bay_index; slot_index } ->
             Ok (Patchbay_drop_board.Snap_bay_slot { bay_index; slot_index }))
           bay_slot
       ; Option.map
           (fun cable_id -> Ok (Patchbay_drop_board.Snap_cable_splice { cable_id }))
           cable_splice
       ; Option.map
           (fun raw ->
             Result.map (fun jack -> Patchbay_drop_board.Snap_in_jack jack) (FC.parse_in_jack raw))
           in_jack
       ; Option.map
           (fun raw ->
             Result.map
               (fun addr -> Patchbay_drop_board.Snap_in_card addr)
               (FC.parse_module_addr raw))
           in_card
       ])

let answer_of field_id text number flag items =
  Result.map
    (fun answer -> (field_id, answer))
    (one_of ~input:"PatchbayDockAnswerInput"
       (List.filter_map Fun.id
          [ Option.map (fun value -> Ok (Patchbay_drop_intake.Ans_string value)) text
          ; Option.map (fun value -> Ok (Patchbay_drop_intake.Ans_int value)) number
          ; Option.map (fun value -> Ok (Patchbay_drop_intake.Ans_bool value)) flag
          ; Option.map (fun value -> Ok (Patchbay_drop_intake.Ans_string_list value)) items
          ]))

let template_arg =
  Arg.enum "PatchbayModuleTemplate"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (template_name v) ~value:v)
         all_of_template)

let subject_arg =
  Arg.obj "PatchbayDockSubjectInput"
    ~doc:"What is dropped. Set exactly one field."
    ~fields:
      Arg.
        [ arg "module" ~doc:"A module address, such as keeper:scout."
            ~typ:string
        ; arg "template" ~doc:"A new module. The patch asks which one."
            ~typ:template_arg
        ; arg "cableFromJack"
            ~doc:"An out jack, such as keeper:scout.out.turn_closed."
            ~typ:string
        ; arg "cableFromCard"
            ~doc:"A module address. The patch asks which out port."
            ~typ:string
        ]
    ~coerce:subject_of

let bay_slot_arg =
  Arg.obj "PatchbayDockBaySlotInput"
    ~fields:
      Arg.
        [ arg "bayIndex" ~typ:(non_null int)
        ; arg "slotIndex" ~typ:(non_null int)
        ]
    ~coerce:(fun bay_index slot_index -> { bay_index; slot_index })

let target_arg =
  Arg.obj "PatchbayDockTargetInput"
    ~doc:"Where it is dropped. Set exactly one field."
    ~fields:
      Arg.
        [ arg "bayGap" ~doc:"A new stage, inserted at this index." ~typ:int
        ; arg "baySlot" ~doc:"A slot of a stage that exists."
            ~typ:bay_slot_arg
        ; arg "cableSplice" ~doc:"The id of a cable to cut in two."
            ~typ:string
        ; arg "inJack" ~doc:"An in jack, such as keeper:reader.in.inbox."
            ~typ:string
        ; arg "inCard" ~doc:"A module address. The patch asks which in port."
            ~typ:string
        ]
    ~coerce:target_of

let answer_arg =
  Arg.obj "PatchbayDockAnswerInput"
    ~doc:
      "The answer to one question. Set exactly one of text, number, flag and \
       items: text also answers a select question, with the option's key."
    ~fields:
      Arg.
        [ arg "fieldId" ~typ:(non_null string)
        ; arg "text" ~typ:string
        ; arg "number" ~typ:int
        ; arg "flag" ~typ:bool
        ; arg "items" ~typ:(list (non_null string))
        ]
    ~coerce:answer_of

(* ------------------------------------------------------------------------- *)
(* Reply                                                                      *)
(* ------------------------------------------------------------------------- *)

type 'payload question =
  { asked : Patchbay_drop_intake.intake_question
  ; payload : 'payload
  }

type text_kind =
  { placeholder : string
  ; suggestions : string list
  ; slug : bool
  }

type select_kind =
  { options : Patchbay_drop_intake.intake_option list
  ; default_key : string option
  }

type number_kind =
  { min_number : int
  ; default_number : int
  }

type list_kind =
  { min_items : int
  ; default_items : string list
  }

type 'patch docked =
  { docked_patch : 'patch
  ; docked_focus : FC.module_addr option
  }

type waiting =
  { waiting_on : Patchbay_drop_intake.intake_question list
  ; waiting_rejected : Patchbay_dock.rejection option
  }

let question_fields () =
  [ Schema.field "fieldId"
      ~typ:(Schema.non_null Schema.string)
      ~args:Arg.[]
      ~resolve:(fun _ question -> question.asked.Patchbay_drop_intake.field_id)
  ; Schema.field "prompt"
      ~typ:(Schema.non_null Schema.string)
      ~args:Arg.[]
      ~resolve:(fun _ question -> question.asked.Patchbay_drop_intake.prompt_ko)
  ; Schema.field "required"
      ~typ:(Schema.non_null Schema.bool)
      ~args:Arg.[]
      ~resolve:(fun _ question -> question.asked.Patchbay_drop_intake.required)
  ]

let string_list_typ () =
  Schema.non_null (Schema.list (Schema.non_null Schema.string))

let make_fields (type ctx patch)
    ~(patch_typ : (ctx, patch option) Schema.typ)
    ~(invalid_draft_typ : (ctx, string option) Schema.typ)
    ~(dock : ctx -> drop -> (patch drop_outcome, Gql_field_error.t) result)
    ~(check_targets : ctx -> drag -> (drag_outcome, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  let option_typ : (ctx, Patchbay_drop_intake.intake_option option) Schema.typ =
    Schema.obj "PatchbayDockOption"
      ~fields:
        [ Schema.field "key"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (option : Patchbay_drop_intake.intake_option) -> option.key)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (option : Patchbay_drop_intake.intake_option) -> option.label)
        ]
  in
  let text_typ : (ctx, text_kind question option) Schema.typ =
    Schema.obj "PatchbayDockTextQuestion"
      ~fields:
        (question_fields ()
        @ [ Schema.field "placeholder"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.placeholder)
          ; Schema.field "suggestions" ~typ:(string_list_typ ())
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.suggestions)
          ; Schema.field "slug"
              ~doc:"The answer is a lowercase slug, not a free name."
              ~typ:(Schema.non_null Schema.bool)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.slug)
          ])
  in
  let select_typ : (ctx, select_kind question option) Schema.typ =
    Schema.obj "PatchbayDockSelectQuestion"
      ~fields:
        (question_fields ()
        @ [ Schema.field "options"
              ~typ:
                (Schema.non_null (Schema.list (Schema.non_null option_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.options)
          ; Schema.field "defaultKey" ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.default_key)
          ])
  in
  let number_typ : (ctx, number_kind question option) Schema.typ =
    Schema.obj "PatchbayDockNumberQuestion"
      ~fields:
        (question_fields ()
        @ [ Schema.field "minNumber"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.min_number)
          ; Schema.field "defaultNumber"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.default_number)
          ])
  in
  let list_typ : (ctx, list_kind question option) Schema.typ =
    Schema.obj "PatchbayDockListQuestion"
      ~fields:
        (question_fields ()
        @ [ Schema.field "minItems"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.min_items)
          ; Schema.field "defaultItems" ~typ:(string_list_typ ())
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload.default_items)
          ])
  in
  let flag_typ : (ctx, bool question option) Schema.typ =
    Schema.obj "PatchbayDockFlagQuestion"
      ~fields:
        (question_fields ()
        @ [ Schema.field "defaultFlag"
              ~typ:(Schema.non_null Schema.bool)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload)
          ])
  in
  let authority_typ : (ctx, string question option) Schema.typ =
    Schema.obj "PatchbayDockAuthorityQuestion"
      ~doc:
        "Asks an admin to confirm that the patch becomes operator-protected. \
         It is answered with a flag."
      ~fields:
        (question_fields ()
        @ [ Schema.field "detail"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ question -> question.payload)
          ])
  in
  let question_typ : (ctx, [ `PatchbayDockQuestion ]) Schema.abstract_typ =
    Schema.union "PatchbayDockQuestion"
  in
  let as_text = Schema.add_type question_typ text_typ in
  let as_select = Schema.add_type question_typ select_typ in
  let as_number = Schema.add_type question_typ number_typ in
  let as_list = Schema.add_type question_typ list_typ in
  let as_flag = Schema.add_type question_typ flag_typ in
  let as_authority = Schema.add_type question_typ authority_typ in
  let question_view (asked : Patchbay_drop_intake.intake_question) =
    match asked.kind with
    | Patchbay_drop_intake.Q_ident { placeholder; suggestions } ->
        as_text { asked; payload = { placeholder; suggestions; slug = false } }
    | Patchbay_drop_intake.Q_slug { placeholder; suggestions } ->
        as_text { asked; payload = { placeholder; suggestions; slug = true } }
    | Patchbay_drop_intake.Q_select_one { options; default_key } ->
        as_select { asked; payload = { options; default_key } }
    | Patchbay_drop_intake.Q_positive_int { min_value; default_value } ->
        as_number
          { asked
          ; payload = { min_number = min_value; default_number = default_value }
          }
    | Patchbay_drop_intake.Q_string_list { min_items; default_items } ->
        as_list { asked; payload = { min_items; default_items } }
    | Patchbay_drop_intake.Q_bool { default_value } -> as_flag { asked; payload = default_value }
    | Patchbay_drop_intake.Q_confirm_operator_authority { detail } ->
        as_authority { asked; payload = detail }
  in
  let refusal_code_typ : (ctx, refusal_code option) Schema.typ =
    Schema.enum "PatchbayDockRefusalCode"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (refusal_code_name v) ~value:v)
           all_of_refusal_code)
  in
  let rejected_typ : (ctx, Patchbay_dock.rejection option) Schema.typ =
    Schema.obj "PatchbayDockRejected"
      ~doc:"Why the answers sent with the drop did not dock it."
      ~fields:
        [ Schema.field "fieldId"
            ~doc:"The question whose answer is missing or wrong."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (rejection : Patchbay_dock.rejection) ->
              match rejection with
              | Patchbay_dock.Answer_missing field_id -> Some field_id
              | Patchbay_dock.Answer_invalid { field_id; detail = _ } ->
                  Some field_id
              | Patchbay_dock.Answers_refused _ -> None)
        ; Schema.field "refusal"
            ~doc:"Set when the answers name a drop the patch does not take."
            ~typ:refusal_code_typ
            ~args:Arg.[]
            ~resolve:(fun _ (rejection : Patchbay_dock.rejection) ->
              match rejection with
              | Patchbay_dock.Answers_refused reason ->
                  Some (refusal_code_of reason)
              | Patchbay_dock.Answer_missing _
              | Patchbay_dock.Answer_invalid _ ->
                  None)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ rejection ->
              Patchbay_dock.rejection_to_string rejection)
        ]
  in
  let docked_typ : (ctx, patch docked option) Schema.typ =
    Schema.obj "PatchbayDocked"
      ~doc:"The document after the drop. It is not stored."
      ~fields:
        [ Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ docked -> docked.docked_patch)
        ; Schema.field "focusModule"
            ~doc:"The module the drop added or wired, to scroll to."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ docked ->
              Option.map FC.module_addr_to_string docked.docked_focus)
        ]
  in
  let waiting_typ : (ctx, waiting option) Schema.typ =
    Schema.obj "PatchbayDockNeedsAnswers"
      ~doc:
        "The drop is allowed and waits on these questions. Send the drop \
         again with an answer for each of them, defaults included."
      ~fields:
        [ Schema.field "questions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null question_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ waiting -> List.map question_view waiting.waiting_on)
        ; Schema.field "rejected" ~typ:rejected_typ
            ~args:Arg.[]
            ~resolve:(fun _ waiting -> waiting.waiting_rejected)
        ]
  in
  let refused_typ : (ctx, Patchbay_drop_board.refusal_reason option) Schema.typ =
    Schema.obj "PatchbayDockRefused"
      ~doc:"The target does not take what is dropped."
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null refusal_code_typ)
            ~args:Arg.[]
            ~resolve:(fun _ reason -> refusal_code_of reason)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ reason -> Patchbay_drop_board.refusal_reason_to_string reason)
        ]
  in
  let result_typ : (ctx, [ `PatchbayDockResult ]) Schema.abstract_typ =
    Schema.union "PatchbayDockResult"
  in
  let as_docked = Schema.add_type result_typ docked_typ in
  let as_waiting = Schema.add_type result_typ waiting_typ in
  let as_refused = Schema.add_type result_typ refused_typ in
  let as_invalid_draft = Schema.add_type result_typ invalid_draft_typ in
  let check_typ : (ctx, (unit, Patchbay_drop_board.refusal_reason) result option) Schema.typ =
    Schema.obj "PatchbayDockTargetCheck"
      ~doc:
        "Whether one target takes what is dragged. Both fields are null when \
         it does."
      ~fields:
        [ Schema.field "refusal" ~typ:refusal_code_typ
            ~args:Arg.[]
            ~resolve:(fun _ (check : (unit, Patchbay_drop_board.refusal_reason) result) ->
              match check with
              | Ok () -> None
              | Error reason -> Some (refusal_code_of reason))
        ; Schema.field "detail" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (check : (unit, Patchbay_drop_board.refusal_reason) result) ->
              match check with
              | Ok () -> None
              | Error reason -> Some (Patchbay_drop_board.refusal_reason_to_string reason))
        ]
  in
  let checks_typ :
      (ctx, (unit, Patchbay_drop_board.refusal_reason) result list option) Schema.typ =
    Schema.obj "PatchbayDockTargets"
      ~fields:
        [ Schema.field "checks" ~doc:"One per target, in the order sent."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null check_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ checks -> checks)
        ]
  in
  let targets_result_typ :
      (ctx, [ `PatchbayDockTargetsResult ]) Schema.abstract_typ =
    Schema.union "PatchbayDockTargetsResult"
  in
  let as_checks = Schema.add_type targets_result_typ checks_typ in
  let as_targets_invalid_draft =
    Schema.add_type targets_result_typ invalid_draft_typ
  in
  let open Result.Syntax in
  [ Schema.io_field "patchbayDock"
      ~doc:
        "What dropping a module or a cable would do to the editor's unsaved \
         patch document. Nothing is stored."
      ~typ:(Schema.non_null result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "toml" ~typ:(non_null string)
          ; arg "subject" ~typ:(non_null subject_arg)
          ; arg "target" ~typ:(non_null target_arg)
          ; arg "answers" ~typ:(non_null (list (non_null answer_arg)))
          ]
      ~resolve:(fun info () patch_id toml subject target answers ->
        let* subject = Result.map_error Gql_field_error.failed subject in
        let* target = Result.map_error Gql_field_error.failed target in
        let* answers = Result.map_error Gql_field_error.failed (collect answers) in
        let* outcome =
          dock info.ctx
            { draft = { patch_id; toml }; subject; target; answers }
        in
        Ok
          (match outcome with
          | Docked { patch; focus } ->
              as_docked { docked_patch = patch; docked_focus = focus }
          | Needs_answers { questions; rejected } ->
              as_waiting { waiting_on = questions; waiting_rejected = rejected }
          | Refused reason -> as_refused reason
          | Invalid_draft reason -> as_invalid_draft reason))
  ; Schema.io_field "patchbayDockTargets"
      ~doc:
        "Which of these targets take what is dragged over the editor's \
         unsaved patch document. A drag latches only onto those."
      ~typ:(Schema.non_null targets_result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "toml" ~typ:(non_null string)
          ; arg "subject" ~typ:(non_null subject_arg)
          ; arg "targets" ~typ:(non_null (list (non_null target_arg)))
          ]
      ~resolve:(fun info () patch_id toml subject targets ->
        let* dragged = Result.map_error Gql_field_error.failed subject in
        let* targets = Result.map_error Gql_field_error.failed (collect targets) in
        let* outcome =
          check_targets info.ctx
            { dragged_over = { patch_id; toml }; dragged; targets }
        in
        Ok
          (match outcome with
          | Targets_checked checks -> as_checks checks
          | Targets_invalid_draft reason -> as_targets_invalid_draft reason))
  ]
