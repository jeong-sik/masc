module Registry = Runtime_exact_output_registry

(* The slots the lane walks, or [None] for a lane that is off.

   [verifier_exact] dispatches each of its slots as a judge, so the ids it can
   actually judge through are a shorter list than the declaration whenever one
   names a binding that takes no inline tools or no system prompt, or a client
   whose model takes no tools. Listing the declaration here would read as a
   configured judge that then refuses every review (#37179, #37382). Sibling
   lanes answer an unresolved CLI id with a typed error at execution and walk
   on, so their admission is what to list. *)
let walked_slots registry (declared : Runtime_schema.exact_output_lane_decl) ~lane_id =
  match Registry.resolve_lane registry ~lane_id with
  | Ok { slots } ->
    (match Standalone_lane.of_id lane_id with
     | Some Runtime_config_load.Verifier ->
       let lane = Runtime_verifier_lane.verifier_exact_lane_admission ~declared ~registry_slots:slots in
       Some (List.map fst lane.Runtime_verifier_lane.admitted_slots)
     | Some
         ( Runtime_config_load.Librarian
         | Runtime_config_load.Hitl_auto_judge
         | Runtime_config_load.Board_attention
         | Runtime_config_load.Candle_appraiser
         | Runtime_config_load.Librarian_memory
         | Runtime_config_load.Workspace_memory_curator
         | Runtime_config_load.Workspace_memory_reader )
     | None -> Some (List.map Registry.lane_slot_id slots))
  | Error (Registry.No_admitted_lane_slots _) -> Some []
  | Error (Registry.Exact_lane_off _ | Registry.Exact_lane_unconfigured _) -> None
;;

let runtime_ids () =
  match Registry.current () with
  | Error error -> Error (Registry.publication_error_to_string error)
  | Ok registry ->
    Ok
      (List.filter_map
         (fun (declared : Runtime_schema.exact_output_lane_decl) ->
            let lane_id = Runtime_schema.exact_lane_key declared.owner in
            walked_slots registry declared ~lane_id
            |> Option.map (fun walked ->
              ( lane_id
              , List.filter (fun id -> List.mem id walked) declared.Runtime_schema.slot_ids )))
         (Registry.declared_lanes registry))
;;
