type surface =
  | Instruction of
      { reference : Skill_reference.t
      ; profile : Keeper_skill_observability.profile
      ; diagnostics : string list
      }
  | Unavailable of
      { reference : Skill_reference.t
      ; error : string
      }

type unready =
  | Invalid_workspace
  | Not_registered
  | Uninitialized

type ready =
  { snapshot : Skill_catalog_snapshot.t
  ; surfaces : surface list
  }

type t =
  | Unready of unready
  | Ready of ready

let diagnostic_messages diagnostics identity =
  List.filter_map
    (fun (diagnostic : Keeper_skill_catalog.projection_diagnostic) ->
       if Skill_reference.equal_identity identity diagnostic.identity
       then Some (Keeper_skill_catalog.error_to_string diagnostic.error)
       else None)
    diagnostics
;;

let surfaces_of_snapshot snapshot =
  let catalog, diagnostics = Keeper_skill_catalog.all_entries_of_snapshot snapshot in
  let skills = Keeper_skill_catalog.skills catalog in
  let instruction (skill : Keeper_skill_catalog.skill) =
    match skill.reference with
    | None -> None
    | Some reference ->
      (match skill.surface with
       | Keeper_skill_catalog.Instruction ->
         Some
           (Instruction
              { reference
              ; profile =
                  Keeper_skill_observability.of_skill_with_reference reference skill
              ; diagnostics = diagnostic_messages diagnostics reference.identity
              }))
  in
  let projected_references =
    List.filter_map (fun (skill : Keeper_skill_catalog.skill) -> skill.reference) skills
  in
  let unavailable
        (diagnostic : Keeper_skill_catalog.projection_diagnostic)
    =
    if
      List.exists
        (fun reference ->
           Skill_reference.equal_identity
             reference.Skill_reference.identity
             diagnostic.identity)
        projected_references
    then None
    else
      Skill_catalog_snapshot.find_exact snapshot diagnostic.identity
      |> Option.map (fun entry ->
        Unavailable
          { reference = Skill_catalog_snapshot.entry_reference entry
          ; error = Keeper_skill_catalog.error_to_string diagnostic.error
          })
  in
  List.filter_map instruction skills @ List.filter_map unavailable diagnostics
;;

module String_map = Map.Make (String)

type cached_surfaces =
  { cs_seq : int
  ; cs_snapshot : Skill_catalog_snapshot.t
  ; cs_surfaces : surface list
  }

type surfaces_cache_state =
  { sc_next_seq : int
  ; sc_entries : cached_surfaces String_map.t
  }

let surfaces_cache_max_entries = 32

let surfaces_cache : surfaces_cache_state Atomic.t =
  Atomic.make { sc_next_seq = 0; sc_entries = String_map.empty }
;;

let rec store_cached_surfaces ~base_path ~snapshot ~surfaces =
  let cur = Atomic.get surfaces_cache in
  let seq = cur.sc_next_seq in
  let with_entry =
    String_map.add
      base_path
      { cs_seq = seq; cs_snapshot = snapshot; cs_surfaces = surfaces }
      cur.sc_entries
  in
  let entries =
    if String_map.cardinal with_entry <= surfaces_cache_max_entries
    then with_entry
    else (
      let victim =
        String_map.fold
          (fun k e best ->
             if String.equal k base_path
             then best
             else (
               match best with
               | None -> Some (k, e.cs_seq)
               | Some (_, best_seq) when e.cs_seq < best_seq -> Some (k, e.cs_seq)
               | Some _ -> best))
          with_entry
          None
      in
      match victim with
      | None -> with_entry
      | Some (victim_k, _) -> String_map.remove victim_k with_entry)
  in
  let next = { sc_next_seq = seq + 1; sc_entries = entries } in
  if not (Atomic.compare_and_set surfaces_cache cur next)
  then store_cached_surfaces ~base_path ~snapshot ~surfaces
;;

let cached_surfaces_of_snapshot ~base_path snapshot =
  match String_map.find_opt base_path (Atomic.get surfaces_cache).sc_entries with
  | Some entry when entry.cs_snapshot == snapshot -> entry.cs_surfaces
  | Some _ | None ->
    let surfaces = surfaces_of_snapshot snapshot in
    store_cached_surfaces ~base_path ~snapshot ~surfaces;
    surfaces
;;

let read ~base_path =
  let module Runtime = Server_skill_snapshot_runtime in
  match Runtime.lookup ~base_path with
  | Error (Runtime.Invalid_workspace _) -> Unready Invalid_workspace
  | Ok Runtime.Not_registered -> Unready Not_registered
  | Ok Runtime.Uninitialized -> Unready Uninitialized
  | Ok (Runtime.Ready { snapshot; config_path = _ }) ->
    Ready { snapshot; surfaces = cached_surfaces_of_snapshot ~base_path snapshot }
;;

let schema = "masc.skill-snapshot/v1"

let surface_to_yojson = function
  | Instruction { reference; profile; diagnostics } ->
    let profile_fields =
      Keeper_skill_observability.to_fields profile
      |> List.filter (fun (name, _) ->
        not (String.equal name "reference" || String.equal name "kind"))
    in
    let diagnostic_fields =
      match diagnostics with
      | [] -> []
      | messages -> [ "diagnostics", `List (List.map (fun text -> `String text) messages) ]
    in
    `Assoc
      ([ "reference", Skill_reference.to_yojson reference
       ; "profile", `Assoc profile_fields
       ]
       @ diagnostic_fields
       @ [ "kind", `String "instruction" ])
  | Unavailable { reference; error } ->
    `Assoc
      [ "reference", Skill_reference.to_yojson reference
      ; "kind", `String "unavailable"
      ; "error", `String error
      ]
;;

let to_yojson = function
  | Unready Invalid_workspace ->
    `Assoc
      [ "schema", `String schema
      ; "state", `String "invalid_workspace"
      ; "reason", `Assoc [ "code", `String "invalid_workspace" ]
      ]
  | Unready Not_registered ->
    `Assoc [ "schema", `String schema; "state", `String "not_registered" ]
  | Unready Uninitialized ->
    `Assoc [ "schema", `String schema; "state", `String "uninitialized" ]
  | Ready { snapshot; surfaces } ->
    `Assoc
      [ "schema", `String schema
      ; "state", `String "ready"
      ; "snapshot", Skill_catalog_snapshot.to_public_yojson snapshot
      ; "surfaces", `List (List.map surface_to_yojson surfaces)
      ]
;;
