type path =
  | Carried of {
      patch : Patchbay_toml.patch_doc;
      cable : Patchbay_signal.cable;
    }
  | Turned_off of Patchbay_toml.patch_doc
  | Not_wired

(* A cable is read as the laws read it, so the host follows the cable the
   proof is about. [guests_keeper] is the law's own reading of whose guests a
   cable is for: [message_keeper] or [answer_keeper]. *)
let path_of guests_keeper ~keeper_name patches =
  let carries (patch : Patchbay_toml.patch_doc) cable =
    match
      guests_keeper
        (Patchbay_walks.law_cable ~patch_id:patch.id ~walks:patch.walks cable)
    with
    | Some ({ guests_of; patch_id = _ } : Patchbay_walks.guest_keeper) ->
        String.equal guests_of keeper_name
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
      (Patchbay_toml.guest_path_keepers patch)
  in
  match (List.find_map carried patches, List.find_opt wires patches) with
  | Some path, (_ : Patchbay_toml.patch_doc option) -> path
  | None, Some patch -> Turned_off patch
  | None, None -> Not_wired

let message_path ~keeper_name patches =
  path_of Patch_walk_laws.message_keeper ~keeper_name patches

let answer_path ~keeper_name patches =
  path_of Patch_walk_laws.answer_keeper ~keeper_name patches

let answer_reviewer (patch : Patchbay_toml.patch_doc) (cable : Patchbay_signal.cable) =
  Patchbay_walks.reviewer_named patch.walks
    (Patchbay_first_class.guest_review cable.from_jack)

let event fact ~keeper_name ~operation_id : Patchbay_signal.trigger_envelope =
  {
    event_id = operation_id;
    source = Patchbay_first_class.Mod_keeper keeper_name;
    subject_key = operation_id;
    fact;
    refs = [];
    actor = None;
  }

let message_event ~keeper_name ~operation_id =
  event Patchbay_signal.Guest_message ~keeper_name ~operation_id

let answer_event ~keeper_name ~operation_id =
  event Patchbay_signal.Guest_answer ~keeper_name ~operation_id
