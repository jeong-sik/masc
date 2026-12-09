module FC = Patchbay_first_class

type place =
  | Cable_gate of string
  | Cable_filter of string
  | Gate_utility of FC.slug
  | Switch_branch of
      { utility : FC.slug
      ; branch : string
      }
  | Insert_scope of string
  | Insert_gate of string

let place_to_string = function
  | Cable_gate id -> Printf.sprintf "the gate of cable %s" id
  | Cable_filter id -> Printf.sprintf "the filter of cable %s" id
  | Gate_utility id -> Printf.sprintf "the gate utility %s" (FC.slug_to_string id)
  | Switch_branch { utility; branch } ->
      Printf.sprintf "branch %s of the switch %s" branch
        (FC.slug_to_string utility)
  | Insert_scope id -> Printf.sprintf "the scope of insert %s" id
  | Insert_gate id -> Printf.sprintf "the gate of insert %s" id

type refusal =
  | Seat_not_on_patch of FC.module_addr
  | Seat_named_where_occupant_cannot_go of
      { seat : FC.module_addr
      ; occupant : FC.module_addr
      ; places : place list
      }
  | Result_not_a_patch of string

let refusal_to_string = function
  | Seat_not_on_patch seat ->
      Printf.sprintf "nothing in this patch names %s"
        (FC.module_addr_to_string seat)
  | Seat_named_where_occupant_cannot_go { seat; occupant; places } ->
      Printf.sprintf "%s cannot be put where this patch names %s: %s"
        (FC.module_addr_to_string occupant)
        (FC.module_addr_to_string seat)
        (String.concat ", " (List.map place_to_string places))
  | Result_not_a_patch reason -> reason

(* What a gate, a filter or an insert scope calls a module: these hold a bare
   name, not an address. A module of another kind is named by none of them. *)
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
  | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _
  | FC.Mod_schedule _ | FC.Mod_connector _ | FC.Mod_addon _ | FC.Mod_artifacts
  | FC.Mod_candle | FC.Mod_utility _ ->
      Unnamed

type swap =
  { seat : FC.module_addr
  ; occupant : FC.module_addr
  ; seat_name : name
  ; occupant_name : name
  }

(* Whether the occupant has a bare name of the kind the seat is called by. An
   unnamed seat is called by no bare name, so any occupant goes. *)
let occupant_has_the_seats_kind_of_name swap =
  match swap.seat_name, swap.occupant_name with
  | Keeper_name _, Keeper_name _
  | Group_slug _, Group_slug _
  | Goal_id _, Goal_id _
  | Tool_name _, Tool_name _
  | Unnamed, (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed)
    ->
      true
  | Keeper_name _, (Group_slug _ | Goal_id _ | Tool_name _ | Unnamed)
  | Group_slug _, (Keeper_name _ | Goal_id _ | Tool_name _ | Unnamed)
  | Goal_id _, (Keeper_name _ | Group_slug _ | Tool_name _ | Unnamed)
  | Tool_name _, (Keeper_name _ | Group_slug _ | Goal_id _ | Unnamed) ->
      false

(* Whether a bare name is the seat's. *)
let is_seat_group swap slug =
  match swap.seat_name with
  | Group_slug seat -> FC.equal_slug slug seat
  | Keeper_name _ | Goal_id _ | Tool_name _ | Unnamed -> false

let is_seat_keeper swap name =
  match swap.seat_name with
  | Keeper_name seat -> String.equal name seat
  | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed -> false

let is_seat_goal swap id =
  match swap.seat_name with
  | Goal_id seat -> String.equal id seat
  | Keeper_name _ | Group_slug _ | Tool_name _ | Unnamed -> false

let is_seat_tool swap name =
  match swap.seat_name with
  | Tool_name seat -> String.equal name seat
  | Keeper_name _ | Group_slug _ | Goal_id _ | Unnamed -> false

let rec gate_names_seat swap = function
  | Patchbay_signal.Gate_group_has_idle slug -> is_seat_group swap slug
  | Patchbay_signal.Gate_goal_phase_is { goal_id; phase = _ } ->
      is_seat_goal swap goal_id
  | Patchbay_signal.Gate_all gates -> List.exists (gate_names_seat swap) gates
  | Patchbay_signal.Gate_not inner -> gate_names_seat swap inner
  | Patchbay_signal.Gate_const _ | Patchbay_signal.Gate_approval_clear -> false

let filter_names_seat swap = function
  | Patchbay_signal.Filter_tool_name name -> is_seat_tool swap name
  | Patchbay_signal.Filter_goal_id id -> is_seat_goal swap id
  | Patchbay_signal.Filter_any | Patchbay_signal.Filter_verdict _
  | Patchbay_signal.Filter_has_ref _ ->
      false

let scope_names_seat swap : Patchbay_signal.insert_scope -> bool = function
  | `Group slug -> is_seat_group swap slug
  | `Keeper name -> is_seat_keeper swap name
  | `All_keepers -> false

(* Every place that calls the seat by a bare name. *)
let places_naming_seat swap (doc : Patchbay_toml.patch_doc) =
  let of_utility (id, (spec : Patchbay_signal.utility_spec)) =
    match spec with
    | `Gate condition ->
        if gate_names_seat swap condition then [ Gate_utility id ] else []
    | `Switch branches ->
        List.filter_map
          (fun (branch, when_) ->
            if filter_names_seat swap when_ then
              Some (Switch_branch { utility = id; branch })
            else None)
          branches
    | `Join _ -> []
  in
  let of_cable (cable : Patchbay_signal.cable) =
    (if filter_names_seat swap cable.filter then [ Cable_filter cable.id ] else [])
    @
    match cable.gate with
    | Some condition when gate_names_seat swap condition -> [ Cable_gate cable.id ]
    | Some _ | None -> []
  in
  let of_insert (insert : Patchbay_signal.insert_binding) =
    (if scope_names_seat swap insert.target_scope then [ Insert_scope insert.id ]
     else [])
    @
    match insert.gate with
    | Some condition when gate_names_seat swap condition ->
        [ Insert_gate insert.id ]
    | Some _ | None -> []
  in
  List.concat_map of_utility doc.utilities
  @ List.concat_map of_cable doc.cables
  @ List.concat_map of_insert doc.inserts

let addr swap a = if FC.equal_module_addr a swap.seat then swap.occupant else a

(* Each of these puts the occupant's name where the seat's was. They run only
   once the occupant is known to have a name of the seat's kind, and keep a
   name of any other kind as it is. *)
let group swap slug =
  match swap.occupant_name with
  | Group_slug occupant when is_seat_group swap slug -> occupant
  | Group_slug _ | Keeper_name _ | Goal_id _ | Tool_name _ | Unnamed -> slug

let keeper swap name =
  match swap.occupant_name with
  | Keeper_name occupant when is_seat_keeper swap name -> occupant
  | Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed -> name

let goal swap id =
  match swap.occupant_name with
  | Goal_id occupant when is_seat_goal swap id -> occupant
  | Goal_id _ | Keeper_name _ | Group_slug _ | Tool_name _ | Unnamed -> id

let tool swap name =
  match swap.occupant_name with
  | Tool_name occupant when is_seat_tool swap name -> occupant
  | Tool_name _ | Keeper_name _ | Group_slug _ | Goal_id _ | Unnamed -> name

let rec gate swap = function
  | Patchbay_signal.Gate_group_has_idle slug ->
      Patchbay_signal.Gate_group_has_idle (group swap slug)
  | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } ->
      Patchbay_signal.Gate_goal_phase_is { goal_id = goal swap goal_id; phase }
  | Patchbay_signal.Gate_all gates ->
      Patchbay_signal.Gate_all (List.map (gate swap) gates)
  | Patchbay_signal.Gate_not inner -> Patchbay_signal.Gate_not (gate swap inner)
  | (Patchbay_signal.Gate_const _ | Patchbay_signal.Gate_approval_clear) as kept
    ->
      kept

let filter swap = function
  | Patchbay_signal.Filter_tool_name name ->
      Patchbay_signal.Filter_tool_name (tool swap name)
  | Patchbay_signal.Filter_goal_id id ->
      Patchbay_signal.Filter_goal_id (goal swap id)
  | ( Patchbay_signal.Filter_any | Patchbay_signal.Filter_verdict _
    | Patchbay_signal.Filter_has_ref _ ) as kept ->
      kept

let scope swap : Patchbay_signal.insert_scope -> Patchbay_signal.insert_scope =
  function
  | `Group slug -> `Group (group swap slug)
  | `Keeper name -> `Keeper (keeper swap name)
  | `All_keepers -> `All_keepers

let utility swap : Patchbay_signal.utility_spec -> Patchbay_signal.utility_spec
    = function
  | `Gate condition -> `Gate (gate swap condition)
  | `Switch branches ->
      `Switch
        (List.map (fun (branch, when_) -> (branch, filter swap when_)) branches)
  | `Join _ as kept -> kept

let once addrs =
  List.rev
    (List.fold_left
       (fun kept a ->
         if List.exists (FC.equal_module_addr a) kept then kept else a :: kept)
       [] addrs)

let rewrite swap (doc : Patchbay_toml.patch_doc) : Patchbay_toml.patch_doc =
  { doc with
    mounted = once (List.map (addr swap) doc.mounted)
  ; bays =
      List.map
        (fun (bay : Patchbay_bay_layout.bay_pin) ->
          { bay with modules = once (List.map (addr swap) bay.modules) })
        doc.bays
  ; utilities =
      List.map (fun (id, spec) -> (id, utility swap spec)) doc.utilities
  ; cables =
      List.map
        (fun (cable : Patchbay_signal.cable) ->
          { cable with
            from_jack =
              { cable.from_jack with owner = addr swap cable.from_jack.owner }
          ; to_jack =
              { cable.to_jack with target = addr swap cable.to_jack.target }
          ; filter = filter swap cable.filter
          ; gate = Option.map (gate swap) cable.gate
          })
        doc.cables
  ; inserts =
      List.map
        (fun (insert : Patchbay_signal.insert_binding) ->
          { insert with
            target_scope = scope swap insert.target_scope
          ; gate = Option.map (gate swap) insert.gate
          })
        doc.inserts
  }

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
    (* A gate that kept the seat's name would watch a module that is not
       there, and its cable would stop firing without a word. *)
    let left_behind =
      if occupant_has_the_seats_kind_of_name swap then []
      else places_naming_seat swap doc
    in
    match left_behind with
    | _ :: _ as places ->
        Error (Seat_named_where_occupant_cannot_go { seat; occupant; places })
    | [] ->
        let before = Patchbay_toml.to_toml_string doc in
        let after = Patchbay_toml.to_toml_string (rewrite swap doc) in
        (* The canonical text is the document: the same text is the same patch. *)
        if String.equal before after then Error (Seat_not_on_patch seat)
        else
          Result.map_error
            (fun err ->
              Result_not_a_patch (Patchbay_toml.parse_error_to_string err))
            (Patchbay_toml.parse_toml ~id:doc.id after)
