module FC = Patchbay_first_class

type place =
  | Outside_text_rule of int
  | Walk_host of FC.slug
  | Cable_members of string
  | Cable_gate of string
  | Cable_filter of string
  | Gate_utility of FC.slug
  | Switch_branch of
      { utility : FC.slug
      ; branch : string
      }

let place_to_string = function
  | Outside_text_rule index -> Printf.sprintf "outside_text rule %d" index
  | Walk_host id -> Printf.sprintf "the host of walk %s" (FC.slug_to_string id)
  | Cable_members id -> Printf.sprintf "the members of cable %s" id
  | Cable_gate id -> Printf.sprintf "the gate of cable %s" id
  | Cable_filter id -> Printf.sprintf "the filter of cable %s" id
  | Gate_utility id -> Printf.sprintf "the gate utility %s" (FC.slug_to_string id)
  | Switch_branch { utility; branch } ->
      Printf.sprintf "branch %s of the switch %s" branch
        (FC.slug_to_string utility)

type refusal =
  | Seat_not_on_patch of FC.module_addr
  | Seat_named_where_occupant_cannot_go of
      { seat : FC.module_addr
      ; occupant : FC.module_addr
      ; places : place list
      }
  | Result_not_a_patch of Patchbay_toml.parse_error

let refusal_to_string = function
  | Seat_not_on_patch seat ->
      Printf.sprintf "nothing in this patch names %s"
        (FC.module_addr_to_string seat)
  | Seat_named_where_occupant_cannot_go { seat; occupant; places } ->
      Printf.sprintf "%s cannot be put where this patch names %s: %s"
        (FC.module_addr_to_string occupant)
        (FC.module_addr_to_string seat)
        (String.concat ", " (List.map place_to_string places))
  | Result_not_a_patch error -> Patchbay_toml.parse_error_to_string error

(* Gates, filters, walks and approval rules each refer to a specific kind of
   module by its bare name. *)
type name =
  | Keeper_name of string
  | Group_slug of FC.slug
  | Goal_id of string
  | Tool_name of string
  | Unnamed

let name_of = function
  | FC.Mod_keeper name -> Keeper_name name
  | FC.Mod_group slug -> Group_slug slug
  | FC.Mod_goal (FC.Specific_goal id) -> Goal_id id
  | FC.Mod_tool name -> Tool_name name
  | FC.Mod_goal FC.All_goals
  | FC.Mod_addon _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_utility _
  | FC.Mod_walk _ ->
      Unnamed

let keeper = function
  | Keeper_name name -> Some name
  | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed -> None

let group_slug = function
  | Group_slug slug -> Some slug
  | Keeper_name _ | Goal_id _ | Tool_name _ | Unnamed ->
      None

let goal_id = function
  | Goal_id id -> Some id
  | Keeper_name _ | Group_slug _ | Tool_name _ | Unnamed -> None

let tool_name = function
  | Tool_name name -> Some name
  | Keeper_name _ | Group_slug _ | Goal_id _ | Unnamed ->
      None

type swap =
  { seat : FC.module_addr
  ; occupant : FC.module_addr
  ; seat_name : name
  ; occupant_name : name
  }

let addr swap a = if FC.equal_module_addr a swap.seat then swap.occupant else a

(* One bare name of one kind, and the only way a bare name is swapped: every
   place that holds one goes through here. The answer is the name to write and
   whether it is the seat's name left behind, which is when the occupant has
   no name of that kind to put there. [of_name] reads a name of the kind out
   of a module's. *)
let bare ~of_name ~equal swap value =
  match of_name swap.seat_name with
  | Some seat when equal value seat -> (
      match of_name swap.occupant_name with
      | Some occupant -> (occupant, false)
      | None -> (value, true))
  | Some _ | None -> (value, false)

let group swap = bare ~of_name:group_slug ~equal:FC.equal_slug swap
let keeper_name swap = bare ~of_name:keeper ~equal:String.equal swap
let goal swap = bare ~of_name:goal_id ~equal:String.equal swap
let tool swap = bare ~of_name:tool_name ~equal:String.equal swap

let rec gate swap = function
  | Patchbay_signal.Gate_group_has_idle slug ->
      let slug, left = group swap slug in
      (Patchbay_signal.Gate_group_has_idle slug, left)
  | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } ->
      let goal_id, left = goal swap goal_id in
      (Patchbay_signal.Gate_goal_phase_is { goal_id; phase }, left)
  | Patchbay_signal.Gate_all gates ->
      let gates, left = List.split (List.map (gate swap) gates) in
      (Patchbay_signal.Gate_all gates, List.exists Fun.id left)
  | Patchbay_signal.Gate_not inner ->
      let inner, left = gate swap inner in
      (Patchbay_signal.Gate_not inner, left)
  | (Patchbay_signal.Gate_const _ | Patchbay_signal.Gate_approval_clear) as kept
    ->
      (kept, false)

let filter swap = function
  | Patchbay_signal.Filter_tool_name name ->
      let name, left = tool swap name in
      (Patchbay_signal.Filter_tool_name name, left)
  | Patchbay_signal.Filter_goal_id id ->
      let id, left = goal swap id in
      (Patchbay_signal.Filter_goal_id id, left)
  | Patchbay_signal.Filter_group_goals id ->
      let id, left = group swap id in
      (Patchbay_signal.Filter_group_goals id, left)
  | ( Patchbay_signal.Filter_any | Patchbay_signal.Filter_writers _ | Patchbay_signal.Filter_slack_mentions _
    | Patchbay_signal.Filter_channels _ | Patchbay_signal.Filter_effects _
    | Patchbay_signal.Filter_verdict _ | Patchbay_signal.Filter_has_ref _ ) as kept ->
      (kept, false)

let optional swap_one = function
  | None -> (None, false)
  | Some value ->
      let value, left = swap_one value in
      (Some value, left)

let at place left = if left then [ place ] else []

let outside_rule swap index (rule : string Outside_text_laws.rule) =
  let rule_keeper, left = keeper_name swap rule.rule_keeper in
  { rule with rule_keeper }, at (Outside_text_rule (index + 1)) left

let walk swap (w : Patchbay_walks.walk) =
  let keeper, left = keeper_name swap w.keeper in
  { w with keeper }, at (Walk_host w.id) left

let utility swap (id, (spec : Patchbay_signal.utility_spec)) :
    (FC.slug * Patchbay_signal.utility_spec) * place list =
  match spec with
  | `Gate condition ->
      let condition, left = gate swap condition in
      ((id, `Gate condition), at (Gate_utility id) left)
  | `Switch branches ->
      let branches, places =
        List.split
          (List.map
             (fun (branch, when_) ->
               let when_, left = filter swap when_ in
               ((branch, when_), at (Switch_branch { utility = id; branch }) left))
             branches)
      in
      ((id, `Switch branches), List.concat places)
  | `Panel_seat _ as kept -> ((id, kept), [])

(* A Keeper that takes the seat of one already named is named once. The names
   were chosen from the group at the cable's end: put another group there and
   they are left behind. *)
let members swap (cable : Patchbay_signal.cable) =
  match cable.to_members with
  | Patchbay_signal.Every_member -> (Patchbay_signal.Every_member, false)
  | Patchbay_signal.These_members names ->
      let names, left = List.split (List.map (keeper_name swap) names) in
      let once =
        List.fold_left
          (fun kept name ->
            if List.exists (String.equal name) kept then kept else name :: kept)
          [] names
        |> List.rev
      in
      ( Patchbay_signal.These_members once
      , List.exists Fun.id left
        || FC.equal_module_addr cable.to_jack.target swap.seat )

let cable swap (cable : Patchbay_signal.cable) =
  let to_members, members_left = members swap cable in
  let when_, filter_left = filter swap cable.filter in
  let gated, gate_left = optional (gate swap) cable.gate in
  ( { cable with
      from_jack = { cable.from_jack with owner = addr swap cable.from_jack.owner }
    ; to_jack = { cable.to_jack with target = addr swap cable.to_jack.target }
    ; to_members
    ; filter = when_
    ; gate = gated
    }
  , at (Cable_members cable.id) members_left
    @ at (Cable_filter cable.id) filter_left @ at (Cable_gate cable.id) gate_left )

let once addrs =
  List.rev
    (List.fold_left
       (fun kept a ->
         if List.exists (FC.equal_module_addr a) kept then kept else a :: kept)
       [] addrs)

(* The document with the occupant in the seat, and the places that still call
   the seat by its bare name. *)
let rewrite swap (doc : Patchbay_toml.patch_doc) =
  let utilities, in_utilities =
    List.split (List.map (utility swap) doc.utilities)
  in
  let outside_text, in_rules = List.split (List.mapi (outside_rule swap) doc.outside_text) in
  let walks, in_walks = List.split (List.map (walk swap) doc.walks) in
  let cables, in_cables = List.split (List.map (cable swap) doc.cables) in
  ( { doc with
      mounted = once (List.map (addr swap) doc.mounted)
    ; bays =
        List.map
          (fun (bay : Patchbay_bay_layout.bay_pin) ->
            { bay with modules = once (List.map (addr swap) bay.modules) })
          doc.bays
    ; utilities
    ; outside_text
    ; walks
    ; cables
    }
  , List.concat in_utilities @ List.concat in_rules @ List.concat in_walks @ List.concat in_cables )

(* The groups [rewrite] would visit. A place [rewrite] learns to swap is a
   place listed here too. *)
let named_groups (doc : Patchbay_toml.patch_doc) =
  let of_addr a = group_slug (name_of a) |> Option.to_list in
  let rec of_gate = function
    | Patchbay_signal.Gate_group_has_idle slug -> [ slug ]
    | Patchbay_signal.Gate_all gates -> List.concat_map of_gate gates
    | Patchbay_signal.Gate_not inner -> of_gate inner
    | Patchbay_signal.Gate_goal_phase_is _ | Patchbay_signal.Gate_const _
    | Patchbay_signal.Gate_approval_clear ->
        []
  in
  let of_filter = function
    | Patchbay_signal.Filter_group_goals id -> [ id ]
    | Filter_any | Filter_writers _ | Filter_slack_mentions _ | Filter_channels _
    | Filter_effects _ | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _
    | Filter_has_ref _ -> []
  in
  let of_utility (_, (spec : Patchbay_signal.utility_spec)) =
    match spec with
    | `Gate condition -> of_gate condition
    | `Switch branches -> List.concat_map (fun (_, filter) -> of_filter filter) branches
    | `Panel_seat _ -> []
  in
  let of_cable (cable : Patchbay_signal.cable) =
    of_addr cable.from_jack.owner
    @ of_addr cable.to_jack.target
    @ of_filter cable.filter
    @ Option.fold ~none:[] ~some:of_gate cable.gate
  in
  List.concat_map of_cable doc.cables
  @ List.concat_map of_addr doc.mounted
  @ List.concat_map
      (fun (bay : Patchbay_bay_layout.bay_pin) -> List.concat_map of_addr bay.modules)
      doc.bays
  @ List.concat_map of_utility doc.utilities
  |> List.sort_uniq FC.compare_slug

let reseat ~seat ~occupant (doc : Patchbay_toml.patch_doc) =
  if FC.equal_module_addr seat occupant then Ok doc
  else
    let swap =
      { seat
      ; occupant
      ; seat_name = name_of seat
      ; occupant_name = name_of occupant
      }
    in
    match rewrite swap doc with
    (* A gate that kept the seat's name would watch a module that is not
       there, and its cable would stop firing without a word. *)
    | _, (_ :: _ as places) ->
        Error (Seat_named_where_occupant_cannot_go { seat; occupant; places })
    | rewritten, [] ->
        let before = Patchbay_toml.to_toml_string doc in
        let after = Patchbay_toml.to_toml_string rewritten in
        (* The canonical text is the document: the same text is the same patch. *)
        if String.equal before after then Error (Seat_not_on_patch seat)
        else
          Result.map_error
            (fun error -> Result_not_a_patch error)
            (Patchbay_toml.parse_toml ~id:doc.id after)
