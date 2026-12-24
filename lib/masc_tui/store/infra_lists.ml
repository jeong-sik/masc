open Masc_tui_core
open Masc_tui_protocol

let acting_keepers (m : Model.t) : string list =
  let turns =
    match Observed.to_option m.fleet.turns with Some xs -> xs | None -> []
  in
  let keepers =
    match Observed.to_option m.fleet.keepers with Some xs -> xs | None -> []
  in
  if turns = [] && keepers = [] then []
  else
    let acc = ref [] in
    let count = ref 0 in
    let seen_tbl = ref None in
    let add k =
      let k = String.trim k in
      if not (String.equal k "") then
        match !seen_tbl with
        | Some tbl ->
            if not (Hashtbl.mem tbl k) then (
              Hashtbl.add tbl k ();
              acc := k :: !acc)
        | None ->
            if not (List.exists (String.equal k) !acc) then (
              acc := k :: !acc;
              incr count;
              if !count >= 12 then (
                let tbl = Hashtbl.create 32 in
                List.iter (fun x -> Hashtbl.replace tbl x ()) !acc;
                seen_tbl := Some tbl))
    in
    List.iter (fun (t : Wire_keeper_turns.keeper_turn_row) -> add t.keeper_name) turns;
    List.iter
      (fun (k : Wire_keepers_roster.keeper_summary) ->
        match k.health with
        | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_recovering
        | Wire_keepers_roster.Keeper_booting ->
            add k.name
        | Wire_keepers_roster.Keeper_healthy
        | Wire_keepers_roster.Keeper_idle
        | Wire_keepers_roster.Keeper_degraded
        | Wire_keepers_roster.Keeper_failing
        | Wire_keepers_roster.Keeper_offline
        | Wire_keepers_roster.Keeper_paused ->
            ())
      keepers;
    List.rev !acc

let code_fuzzy_matches ~query (m : Model.t) : string list =
  let files =
    match Observed.to_option m.infra.code.files_catalog with
    | Some (sc, cat) when Wire_infra.equal_workspace_scope sc m.infra.code.scope
      ->
        cat.files
    | Some _ | None -> []
  in
  let q = String.trim query in
  if String.equal q "" then List.take 20 files
  else
    files
    |> List.filter_map (fun path ->
           match Palette_search.fuzzy_score ~query:q path with
           | Some score -> Some (score, path)
           | None -> None)
    |> List.sort (fun (s1, p1) (s2, p2) ->
           let c = Int.compare s2 s1 in
           if c <> 0 then c else String.compare p1 p2)
    |> List.map snd
