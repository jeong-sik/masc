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

let choose ~required ~writer path =
  let open Outside_text_laws in
  let selection =
    match path with
    | Not_wired | Turned_off _ -> No_connector_cable
    | Carried { cable; _ } -> (
        match cable.filter with
        | Patchbay_signal.Filter_any -> All_channel_writers
        | Filter_writers writers -> Selected_writers writers
        | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _
        | Filter_has_ref _ -> Selected_writers [])
  in
  choose_connector required selection writer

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
      | Some (Filter_any | Filter_verdict _ | Filter_tool_name _
             | Filter_goal_id _ | Filter_has_ref _) | None -> true
    in
    selected &&
    match from_jack, to_jack with
    | Some first, Some last -> source first || target last
    | Some first, None -> source first || not (is_connector_source first.port)
    | None, Some last -> target last || not (is_connector_target last.port)
    | None, None -> true
  in
  Result.map (path ~keeper_name) (Patchbay_toml.scan_for_cable ~config_root ~concerns)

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

let answer_event ~writer ~keeper_name ~operation_id =
  event (Patchbay_signal.Connector_answer writer) ~keeper_name ~operation_id
