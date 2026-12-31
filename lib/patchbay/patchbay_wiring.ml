type patch = {
  patch_id : string;
  walks : Patchbay_walks.walk list;
  judges : Patchbay_judges.judge list;
  utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
  cables : Patchbay_signal.cable list;
}

type refusal =
  | Walk_law of Patchbay_walks.refusal
  | Tool_cable_law of Patchbay_tool_cables.refusal

let check ~is_operator_keeper patches =
  let walk_laws =
    Patchbay_walks.check ~is_operator_keeper
      (List.map
         (fun { patch_id; walks; judges = _; utilities; cables } ->
           ({ Patchbay_loop.patch_id; utilities; cables }, walks))
         patches)
  in
  let tool_cable_laws =
    Patchbay_tool_cables.check
      (List.map (fun patch -> (patch.patch_id, patch.judges, patch.cables)) patches)
  in
  List.map (fun refusal -> Walk_law refusal) walk_laws
  @ List.map (fun refusal -> Tool_cable_law refusal) tool_cable_laws

(* Whether a host is an operator Keeper is not written in a patch file. *)
let check_written patches =
  let check = check ~is_operator_keeper:(fun (_ : string) -> true) in
  let broken, sound =
    List.partition_map
      (fun patch ->
        match check [ patch ] with
        | [] -> Either.Right patch
        | _ :: _ as refusals -> Either.Left refusals)
      patches
  in
  List.concat broken @ check sound

let refused_patch = function
  | Walk_law refusal -> Patchbay_walks.refused_patch refusal
  | Tool_cable_law refusal -> (Patchbay_tool_cables.refused_keeper refusal).patch_id

let refusal_to_string = function
  | Walk_law refusal -> Patchbay_walks.refusal_to_string refusal
  | Tool_cable_law refusal -> Patchbay_tool_cables.refusal_to_string refusal
