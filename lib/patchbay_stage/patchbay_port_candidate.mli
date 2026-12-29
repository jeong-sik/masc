(** Which jacks a cable may join, and which of them a drop offers. *)

type cable_place =
  | In_a_splice
      (** The card is put into a cable it neither starts nor ends: the cable
          wakes it, and it passes on the end of that turn. *)
  | At_an_end_facing of Patchbay_first_class.module_addr
      (** A cable is drawn between the card and this module, the one at the
          cable's other end. *)

val default_wake_of_in_port : Patchbay_first_class.in_port -> Patchbay_first_class.wake_mode

val default_exclude_of_in_port : is_feedback:bool -> Patchbay_first_class.in_port -> bool

val is_undeclared_switch_branch : Patchbay_first_class.jack_error -> bool

val check_cycles_with_edges :
  Patchbay_drop_board.patch_context ->
  (Patchbay_first_class.module_addr * Patchbay_first_class.module_addr) list ->
  (unit, Patchbay_drop_board.refusal_reason) result

val check_pair :
  Patchbay_first_class.out_jack -> Patchbay_first_class.in_jack ->
  (unit, Patchbay_drop_board.refusal_reason) result

val requires_same_keeper : Patchbay_first_class.out_jack -> bool

val validate_cable_jacks :
  utilities:(Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list ->
  walks:Patchbay_first_class.slug list -> Patchbay_first_class.out_jack ->
  Patchbay_first_class.in_jack -> (unit, Patchbay_drop_board.refusal_reason) result

val module_edges_of_cables :
  Patchbay_bay_layout.cable_edge list ->
  (Patchbay_first_class.module_addr * Patchbay_first_class.module_addr) list

val has_directed_path :
  cables:Patchbay_bay_layout.cable_edge list -> start:Patchbay_first_class.module_addr ->
  goal:Patchbay_first_class.module_addr -> bool

val duplicate_at_jacks :
  Patchbay_bay_layout.cable_edge list -> Patchbay_first_class.out_jack ->
  Patchbay_first_class.in_jack -> bool
(** Whether the two jacks alone already imply a duplicate. A connector or
    tool cable can still receive its own filter before the patch is enabled.
    Only the save check can decide if two such cables take the same input. *)

val group_in_options : Patchbay_drop_intake.intake_option list
val group_out_options : Patchbay_drop_intake.intake_option list

val legacy_output : Patchbay_first_class.out_jack -> bool

val resolve_out_port_choice :
  Patchbay_first_class.module_addr -> port_key:string ->
  (Patchbay_first_class.out_jack, Patchbay_drop_intake.intake_error) result

val choose_output :
  Patchbay_first_class.module_addr -> Patchbay_drop_intake.intake_option list ->
  (string * Patchbay_drop_intake.intake_answer) list ->
  (Patchbay_first_class.out_jack, Patchbay_drop_intake.intake_error) result

val candidate_out_options :
  place:cable_place -> Patchbay_drop_board.patch_context -> Patchbay_first_class.module_addr ->
  Patchbay_drop_intake.intake_option list

val paired_outputs :
  ctx:Patchbay_drop_board.patch_context -> src:Patchbay_first_class.module_addr ->
  dst:Patchbay_first_class.module_addr -> Patchbay_drop_intake.intake_option list option
(** [Some choices] when each offered output leads to a single input.
    [None] leaves both ends to the ordinary card questions. *)

type in_candidates_result =
  | In_output_only
  | In_blocked_by_authority
  | In_empty
  | In_available of {
      options : Patchbay_drop_intake.intake_option list;
      default_key : string option;
      has_operator_option : bool;
      is_group : bool;
    }

val candidate_in_options :
  place:cable_place -> Patchbay_drop_board.patch_context -> Patchbay_first_class.module_addr ->
  in_candidates_result

val baseline_layout :
  Patchbay_drop_board.patch_context ->
  (Patchbay_bay_layout.rack_layout, Patchbay_bay_layout.layout_error) result

val concrete_out_jacks :
  place:cable_place -> Patchbay_drop_board.patch_context -> Patchbay_first_class.module_addr ->
  Patchbay_first_class.out_jack list

type card_in_jacks =
  | Card_in_polyphonic_group
  | Card_in_finite of Patchbay_first_class.in_jack list

val concrete_card_in_jacks :
  place:cable_place -> Patchbay_drop_board.patch_context -> Patchbay_first_class.module_addr ->
  card_in_jacks

val keeper_inbox_required : Patchbay_drop_board.refusal_reason

val check_candidate_cable_pairs :
  cables:Patchbay_bay_layout.cable_edge list -> out_jacks:Patchbay_first_class.out_jack list ->
  card_ins:card_in_jacks -> (unit, Patchbay_drop_board.refusal_reason) result

val option_is_operator :
  Patchbay_first_class.module_addr -> Patchbay_drop_intake.intake_option -> bool

val filter_in_options_for_out :
  cables:Patchbay_bay_layout.cable_edge list -> Patchbay_first_class.out_jack ->
  Patchbay_first_class.module_addr -> Patchbay_drop_intake.intake_option list ->
  string option -> Patchbay_drop_intake.intake_option list * string option

val filter_out_options_for_in :
  cables:Patchbay_bay_layout.cable_edge list -> Patchbay_first_class.module_addr ->
  Patchbay_first_class.in_jack -> Patchbay_drop_intake.intake_option list ->
  Patchbay_drop_intake.intake_option list

val splice_feedback_flags :
  cables:Patchbay_bay_layout.cable_edge list -> cable_id:string ->
  orig:Patchbay_bay_layout.cable_edge -> Patchbay_first_class.module_addr -> bool * bool

val splice_feedback_default_wake :
  orig:Patchbay_bay_layout.cable_edge -> in_fb:bool -> out_fb:bool ->
  Patchbay_first_class.wake_mode
