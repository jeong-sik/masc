module FC = Patchbay_first_class

type refusal =
  | Seat_not_on_patch of FC.module_addr
  | Result_not_a_patch of string

let refusal_to_string = function
  | Seat_not_on_patch seat ->
      Printf.sprintf "nothing in this patch names %s"
        (FC.module_addr_to_string seat)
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

let addr swap a = if FC.equal_module_addr a swap.seat then swap.occupant else a

(* Each of these keeps the name it was given unless the seat is that name and
   the occupant has a name of the same kind to put there. *)
let group swap slug =
  match swap.seat_name, swap.occupant_name with
  | Group_slug seat, Group_slug occupant when FC.equal_slug slug seat -> occupant
  | ( (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed)
    , (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed) ) ->
      slug

let keeper swap name =
  match swap.seat_name, swap.occupant_name with
  | Keeper_name seat, Keeper_name occupant when String.equal name seat ->
      occupant
  | ( (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed)
    , (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed) ) ->
      name

let goal swap id =
  match swap.seat_name, swap.occupant_name with
  | Goal_id seat, Goal_id occupant when String.equal id seat -> occupant
  | ( (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed)
    , (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed) ) ->
      id

let tool swap name =
  match swap.seat_name, swap.occupant_name with
  | Tool_name seat, Tool_name occupant when String.equal name seat -> occupant
  | ( (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed)
    , (Keeper_name _ | Group_slug _ | Goal_id _ | Tool_name _ | Unnamed) ) ->
      name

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
    let before = Patchbay_toml.to_toml_string doc in
    let after = Patchbay_toml.to_toml_string (rewrite swap doc) in
    (* The canonical text is the document: the same text is the same patch. *)
    if String.equal before after then Error (Seat_not_on_patch seat)
    else
      Result.map_error
        (fun err -> Result_not_a_patch (Patchbay_toml.parse_error_to_string err))
        (Patchbay_toml.parse_toml ~id:doc.id after)
