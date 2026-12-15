let capture ~base_path ~keeper_name =
  match Keeper_registry.get ~base_path keeper_name,
        Keeper_owner_projection.lookup ~base_path ~keeper_name with
  | Some entry, Owner_projection {meta = Some meta; stopping = false} ->
    let progress = match entry.Keeper_registry_types.current_turn_observation with
      | Some observation -> `Assoc
          ["turn", `Int observation.turn_id; "started_at", `Float observation.started_at;
           "progress_at", `Float observation.last_progress_at; "active_tools", `Int observation.active_tool_count]
      | None -> `Assoc ["completed_turns", `Int meta.runtime.usage.total_turns;
          "last_turn_at", `Float meta.runtime.usage.last_turn_ts] in
    Some (Agent_core_sha256.(digest_string (Yojson.Safe.to_string (`Assoc
      ["trace", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id); "progress", progress])) |> to_hex))
  | None, _ | Some _, (Owner_absent | Owner_projection {meta = None; _}
      | Owner_projection {stopping = true; _}) -> None
