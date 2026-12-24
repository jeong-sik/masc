open Masc_tui_core

let is_hex_char = function
  | '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true
  | _ -> false

let is_hex_string s =
  let len = String.length s in
  len > 0
  &&
  let rec loop i =
    if i >= len then true
    else if is_hex_char s.[i] then loop (i + 1)
    else false
  in
  loop 0

let split_trailing_hex8 raw =
  let len = String.length raw in
  if len > 9 && raw.[len - 9] = '_' then
    let suffix = String.sub raw (len - 8) 8 in
    if is_hex_string suffix then
      Some (String.sub raw 0 (len - 9), String.lowercase_ascii suffix)
    else None
  else None

let generic_runtime_prefixes =
  [
    "claude";
    "claude_code";
    "codex";
    "default";
    "local";
    "main";
  ]

let binding_tag_for_provider ~runtimes provider_id =
  let low_pid = String.lowercase_ascii (String.trim provider_id) in
  List.find_map
    (fun (rt : Wire_runtime_resolved.runtime_option) ->
      if
        not
          (String.equal rt.Wire_runtime_resolved.provider_id provider_id
          || String.equal rt.Wire_runtime_resolved.provider provider_id)
      then None
      else
        let id = String.trim rt.Wire_runtime_resolved.id in
        match String.index_opt id '.' with
        | Some idx when idx > 0 ->
            let prefix = String.trim (String.sub id 0 idx) in
            let low = String.lowercase_ascii prefix in
            if
              String.equal low ""
              || String.equal low low_pid
              || List.mem low generic_runtime_prefixes
              || Option.is_some (split_trailing_hex8 prefix)
            then None
            else Some prefix
        | Some _ | None -> None)
    runtimes

let title_case_provider_id raw =
  String.split_on_char '_' raw
  |> List.concat_map (String.split_on_char '-')
  |> List.filter (fun s -> not (String.equal s ""))
  |> List.map String.capitalize_ascii
  |> String.concat " "

let human_provider_id_label ?(runtimes = []) ?display_name provider_id =
  let raw = String.trim provider_id in
  match Option.map String.trim display_name with
  | Some name when not (String.equal name "" || String.equal name raw) -> name
  | Some _ | None -> (
      match split_trailing_hex8 raw with
      | Some (base, hex8) -> (
          let short4 = String.sub hex8 0 4 in
          match String.lowercase_ascii base with
          | "claude_code" -> (
              match binding_tag_for_provider ~runtimes raw with
              | Some tag -> Printf.sprintf "Claude Code (%s)" tag
              | None -> Printf.sprintf "Claude Code #%s" short4)
          | "codex" -> "Codex CLI"
          | other ->
              Printf.sprintf "%s #%s" (title_case_provider_id other) short4)
      | None -> title_case_provider_id raw)

let base_account_label ~runtimes (acc : Wire_account_usage.account_usage) =
  match acc.providers with
  | p :: _ ->
      human_provider_id_label ~runtimes ~display_name:p.display_name p.id
  | [] ->
      human_provider_id_label ~runtimes acc.scope

let human_provider_label ?lang:_ ?(runtimes = []) ?(all_accounts = [])
    (acc : Wire_account_usage.account_usage) =
  let base = base_account_label ~runtimes acc in
  let collides =
    List.exists
      (fun (other : Wire_account_usage.account_usage) ->
        (not (String.equal other.Wire_account_usage.scope_id acc.Wire_account_usage.scope_id))
        && String.equal (base_account_label ~runtimes other) base)
      all_accounts
  in
  if not collides then base
  else
    (* Two accounts read the same: name the one this is by where its
       credential lives. A provider row has no location of its own, so it keeps
       the short id tag. *)
    match acc.Wire_account_usage.credential_source with
    | Wire_account_usage.Source_env name -> Printf.sprintf "%s · %s" base name
    | Wire_account_usage.Source_file path -> Printf.sprintf "%s · %s" base (Filename.basename path)
    | Wire_account_usage.Source_official_client_home { home; client = _ } ->
        Printf.sprintf "%s · %s" base (Filename.basename home)
    | Wire_account_usage.Source_provider_row _ ->
        let short_tag =
          match acc.Wire_account_usage.providers with
          | p :: _ -> (
              match split_trailing_hex8 p.Wire_account_usage.id with
              | Some (_, hex8) -> String.sub hex8 0 4
              | None ->
                  if String.length acc.Wire_account_usage.scope_id > 4 then String.sub acc.Wire_account_usage.scope_id 0 4
                  else acc.Wire_account_usage.scope_id)
          | [] ->
              if String.length acc.Wire_account_usage.scope_id > 4 then String.sub acc.Wire_account_usage.scope_id 0 4
              else acc.Wire_account_usage.scope_id
        in
        Printf.sprintf "%s #%s" base short_tag

let human_runtime_slot_label ?(runtimes = []) runtime_id =
  let raw = String.trim runtime_id in
  match
    List.find_opt
      (fun (rt : Wire_runtime_resolved.runtime_option) -> String.equal rt.Wire_runtime_resolved.id raw)
      runtimes
  with
  | Some rt -> (
      let prov =
        human_provider_id_label ~runtimes ~display_name:rt.Wire_runtime_resolved.provider rt.Wire_runtime_resolved.provider_id
      in
      let effort_suffix =
        match rt.Wire_runtime_resolved.declared_reasoning_effort with
        | Some e when not (String.equal (String.trim e) "") ->
            "@" ^ String.trim e
        | Some _ | None -> ""
      in
      match rt.Wire_runtime_resolved.model with
      | Some mdl when not (String.equal (String.trim mdl) "") ->
          Printf.sprintf "%s · %s%s" prov (String.trim mdl) effort_suffix
      | Some _ | None -> prov ^ effort_suffix)
  | None -> (
      match String.index_opt raw '.' with
      | Some dot when dot > 0 && dot + 1 < String.length raw ->
          let prov_raw = String.sub raw 0 dot in
          let mdl_raw = String.sub raw (dot + 1) (String.length raw - dot - 1) in
          let prov = human_provider_id_label ~runtimes prov_raw in
          let mdl_clean =
            match split_trailing_hex8 mdl_raw with
            | Some (base, _) -> base
            | None -> mdl_raw
          in
          Printf.sprintf "%s · %s" prov mdl_clean
      | Some _ | None -> human_provider_id_label ~runtimes raw)
