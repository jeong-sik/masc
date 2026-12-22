type message_path =
  | Carried of {
      patch : Patchbay_toml.patch_doc;
      cable : Patchbay_signal.cable;
    }
  | Turned_off of Patchbay_toml.patch_doc
  | Not_wired

(* A cable is read as the laws read it, so the host follows the cable the
   proof is about. *)
let carries_messages_of ~keeper_name (patch : Patchbay_toml.patch_doc) cable =
  match
    Patch_walk_laws.message_keeper
      (Patchbay_walks.law_cable ~patch_id:patch.id ~walks:patch.walks cable)
  with
  | Some ({ guests_of; patch_id = _ } : Patchbay_walks.guest_keeper) ->
      String.equal guests_of keeper_name
  | None -> false

let message_path ~keeper_name patches =
  let carried (patch : Patchbay_toml.patch_doc) =
    if patch.enabled then
      List.find_opt (carries_messages_of ~keeper_name patch) patch.cables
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

let message_event ~keeper_name ~operation_id : Patchbay_signal.trigger_envelope =
  {
    event_id = operation_id;
    source = Patchbay_first_class.Mod_keeper keeper_name;
    subject_key = operation_id;
    fact = Patchbay_signal.Guest_message;
    refs = [];
    actor = None;
  }
