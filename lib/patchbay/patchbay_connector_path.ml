type path =
  | Carried of {
      patch : Patchbay_toml.patch_doc;
      cable : Patchbay_signal.cable;
    }
  | Turned_off of Patchbay_toml.patch_doc
  | Not_wired

(* A cable is read as the laws read it, so the host follows the cable the
   proof is about. [connector_endpoint] is the law's own reading of which Keeper a
   cable is for: [message_keeper] or [answer_keeper]. *)
let path_of connector_endpoint ~keeper_name patches =
  let carries (patch : Patchbay_toml.patch_doc) cable =
    match
      connector_endpoint
        (Patchbay_walks.law_cable ~patch_id:patch.id ~walks:patch.walks cable)
    with
    | Some ({ connector_keeper; patch_id = _ } : Patchbay_walks.connector_keeper) ->
        String.equal connector_keeper keeper_name
    | None -> false
  in
  let carried (patch : Patchbay_toml.patch_doc) =
    if patch.enabled then
      List.find_opt (carries patch) patch.cables
      |> Option.map (fun cable -> Carried { patch; cable })
    else None
  in
  let wires patch =
    List.exists (String.equal keeper_name)
      (Patchbay_toml.connector_path_keepers patch)
  in
  match (List.find_map carried patches, List.find_opt wires patches) with
  | Some path, (_ : Patchbay_toml.patch_doc option) -> path
  | None, Some patch -> Turned_off patch
  | None, None -> Not_wired

let message_path ~keeper_name patches =
  path_of Patch_walk_laws.message_keeper ~keeper_name patches

let answer_path ~keeper_name patches =
  path_of Patch_walk_laws.answer_keeper ~keeper_name patches

let selection_of path =
  let open Outside_text_laws in
  match path with
  | Not_wired | Turned_off _ -> No_connector_cable
  | Carried { cable; _ } -> (
      match cable.filter with
      | Patchbay_signal.Filter_any -> All_channel_writers
      | Filter_writers writers -> Selected_writers writers
      | Filter_channels _ | Filter_effects _ | Filter_verdict _
      | Filter_tool_name _ | Filter_goal_id _ | Filter_has_ref _ ->
          Selected_writers [])

let choose ~required ~writer path =
  Outside_text_laws.choose_connector required (selection_of path) writer

let answer_route ~required ~writer ~authorized path =
  let route = Outside_text_laws.answer_route_of required (selection_of path) writer in
  match path with
  | Carried { patch; cable } ->
      route (Option.is_some cable.gate)
        (Option.is_some (Patchbay_first_class.connector_review cable.from_jack))
        (authorized patch)
  | Not_wired | Turned_off (_ : Patchbay_toml.patch_doc) ->
      (* No cable holds anything. *)
      route false false true

let read ~config_root ~keeper_name ~writer side =
  let open Patchbay_first_class in
  let out_port, in_port, path =
    match side with
    | `Message -> Out_connector_message, In_connector_turn, message_path
    | `Answer -> Out_connector_answer { review = None }, In_connector_reply, answer_path
  in
  let here = equal_module_addr (Mod_keeper keeper_name) in
  let source (jack : out_jack) =
    here jack.owner && equal_out_port out_port (port_as_written jack.port)
  in
  let target (jack : in_jack) =
    here jack.target && equal_in_port in_port jack.port
  in
  let concerns ~from_jack ~to_jack ~filter =
    let module Laws = Outside_text_laws in
    let selected =
      match filter with
      | Some (Patchbay_signal.Filter_writers writers) ->
          Laws.choose_connector false (Selected_writers writers) writer = Laws.Test_gate
      | Some (Filter_any | Filter_channels _ | Filter_effects _ | Filter_verdict _
             | Filter_tool_name _ | Filter_goal_id _ | Filter_has_ref _)
      | None -> true
    in
    selected &&
    match from_jack, to_jack with
    | Some first, Some last -> source first || target last
    | Some first, None -> source first || not (is_connector_source first.port)
    | None, Some last -> target last || not (is_connector_target last.port)
    | None, None -> true
  in
  Result.map (path ~keeper_name) (Patchbay_toml.scan_for_cable ~config_root ~concerns)

type owner_mention = {
  patch : Patchbay_toml.patch_doc;
  cable : Patchbay_signal.cable;
  channels : string Connector_laws.channel_choice;
}

let from_owner_mention ~keeper_name (jack : Patchbay_first_class.out_jack) =
  let open Patchbay_first_class in
  equal_out_port jack.port Out_owner_mention
  && equal_module_addr jack.owner (Mod_keeper keeper_name)

let takes_channel ~channel_id = function
  | Patchbay_signal.Filter_channels channels ->
      if Connector_laws.channel_chosen String.equal channels channel_id then
        Some channels
      else None
  | Filter_any | Filter_writers _ | Filter_effects _ | Filter_verdict _
  | Filter_tool_name _ | Filter_goal_id _ | Filter_has_ref _ ->
      None

let read_owner_mention ~config_root ~keeper_name ~channel_id =
  let concerns ~from_jack ~to_jack:(_ : Patchbay_first_class.in_jack option) ~filter =
    Option.fold ~none:true ~some:(from_owner_mention ~keeper_name) from_jack
    && Option.fold ~none:true
         ~some:(fun filter -> Option.is_some (takes_channel ~channel_id filter))
         filter
  in
  let carried (patch : Patchbay_toml.patch_doc) =
    if patch.enabled then
      List.find_map
        (fun (cable : Patchbay_signal.cable) ->
          if from_owner_mention ~keeper_name cable.from_jack then
            Option.map
              (fun channels -> { patch; cable; channels })
              (takes_channel ~channel_id cable.filter)
          else None)
        patch.cables
    else None
  in
  Result.map (List.find_map carried)
    (Patchbay_toml.scan_for_cable ~config_root ~concerns)

let answer_reviewer (patch : Patchbay_toml.patch_doc) (cable : Patchbay_signal.cable) =
  Patchbay_walks.reviewer_named patch.walks
    (Patchbay_first_class.connector_review cable.from_jack)

let event fact ~keeper_name ~operation_id : Patchbay_signal.trigger_envelope =
  {
    event_id = operation_id;
    source = Patchbay_first_class.Mod_keeper keeper_name;
    subject_key = operation_id;
    fact;
    refs = [];
    actor = None;
  }

let message_event ~writer ~keeper_name ~operation_id =
  event (Patchbay_signal.Connector_message writer) ~keeper_name ~operation_id

let owner_mention_event ~keeper_name ~channel_id ~event_id =
  event (Patchbay_signal.Owner_mentioned { channel_id }) ~keeper_name
    ~operation_id:event_id

let answer_event ~writer ~keeper_name ~operation_id =
  event (Patchbay_signal.Connector_answer writer) ~keeper_name ~operation_id
