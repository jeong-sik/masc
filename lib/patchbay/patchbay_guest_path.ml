type cable = {
  patch : Patchbay_toml.patch_doc;
  cable : Patchbay_signal.cable;
}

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

let message_cable ~keeper_name (scan : Patchbay_toml.scan_result) =
  List.find_map
    (fun (patch : Patchbay_toml.patch_doc) ->
      if patch.enabled then
        List.find_opt (carries_messages_of ~keeper_name patch) patch.cables
        |> Option.map (fun cable -> { patch; cable })
      else None)
    scan.active_patches

let message_event ~keeper_name ~operation_id : Patchbay_signal.trigger_envelope =
  {
    event_id = operation_id;
    source = Patchbay_first_class.Mod_keeper keeper_name;
    subject_key = operation_id;
    fact = Patchbay_signal.Guest_message;
    refs = [];
    actor = None;
  }
