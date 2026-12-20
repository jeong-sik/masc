(* See farm_charter.mli. *)

let ( let* ) = Result.bind

type sandbox_tier =
  | Tier_remote_ssh_multitenant
  | Tier_microvm_firecracker
  | Tier_docker_fallback

let sandbox_tier_to_string = function
  | Tier_remote_ssh_multitenant -> "remote_ssh_multitenant"
  | Tier_microvm_firecracker -> "microvm_firecracker"
  | Tier_docker_fallback -> "docker_fallback"
;;

let sandbox_tier_of_string ~key = function
  | "remote_ssh_multitenant" -> Ok Tier_remote_ssh_multitenant
  | "microvm_firecracker" -> Ok Tier_microvm_firecracker
  | "docker_fallback" -> Ok Tier_docker_fallback
  | value -> Error (`Invalid_enum (key, value))
;;

type cognitive_routing = {
  system1_max_latency_ms : int;
  system2_escalate_uncertainty_bps : int;
  system2_panel_quorum : int;
}

type remote_ssh_tenancy = {
  shim_install_template : string;
  config_template : string;
  prefer_tier : sandbox_tier;
  fallback_tier : sandbox_tier;
}

type corp_seed = {
  corp_id : string;
  display_name : string;
  mission_prompt_ref : string;
  authorized_shares : int;
  governance_quorum_bps : int;
}

type t = {
  world_id : string;
  wit_catalog_ref : string;
  salience_policy : Attention_scheduler.Salience_queue.policy;
  cognitive : cognitive_routing;
  ssh_tenancy : remote_ssh_tenancy;
  corporations : corp_seed list;
}

type error =
  | Toml_syntax of string
  | Missing_key of string
  | Wrong_type of string
  | Unknown_key of string
  | Invalid_enum of {
      key : string;
      value : string;
    }
  | Invalid_salience of Attention_scheduler.Salience_queue.error
  | Empty_corporations

let error_to_string = function
  | Toml_syntax detail -> "TOML syntax error: " ^ detail
  | Missing_key key -> Printf.sprintf "missing required key %s" key
  | Wrong_type key -> Printf.sprintf "wrong TOML type at key %s" key
  | Unknown_key key -> Printf.sprintf "unknown TOML key %s" key
  | Invalid_enum { key; value } ->
    Printf.sprintf "invalid value %S for %s" value key
  | Invalid_salience err ->
    "invalid salience policy: "
    ^ Attention_scheduler.Salience_queue.error_to_string err
  | Empty_corporations -> "corporations table array must contain at least one entry"
;;

let check_allowed_keys ~prefix ~allowed fields =
  List.fold_left
    (fun acc (key, _val) ->
       let* () = acc in
       if List.exists (String.equal key) allowed
       then Ok ()
       else Error (Unknown_key (prefix ^ key)))
    (Ok ())
    fields
;;

let find_field ~prefix fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Missing_key (prefix ^ key))
;;

let require_string ~prefix fields key =
  let* raw = find_field ~prefix fields key in
  match raw with
  | Otoml.TomlString s when not (String.equal (String.trim s) "") -> Ok s
  | Otoml.TomlString _
  | Otoml.TomlInteger _
  | Otoml.TomlFloat _
  | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _
  | Otoml.TomlArray _
  | Otoml.TomlTable _
  | Otoml.TomlInlineTable _
  | Otoml.TomlTableArray _ -> Error (Wrong_type (prefix ^ key))
;;

let require_int ~prefix fields key =
  let* raw = find_field ~prefix fields key in
  match raw with
  | Otoml.TomlInteger n -> Ok n
  | Otoml.TomlString _
  | Otoml.TomlFloat _
  | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _
  | Otoml.TomlArray _
  | Otoml.TomlTable _
  | Otoml.TomlInlineTable _
  | Otoml.TomlTableArray _ -> Error (Wrong_type (prefix ^ key))
;;

let require_table ~prefix fields key =
  let* raw = find_field ~prefix fields key in
  match raw with
  | Otoml.TomlTable sub | Otoml.TomlInlineTable sub -> Ok sub
  | Otoml.TomlString _
  | Otoml.TomlInteger _
  | Otoml.TomlFloat _
  | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _
  | Otoml.TomlArray _
  | Otoml.TomlTableArray _ -> Error (Wrong_type (prefix ^ key))
;;

let require_table_array ~prefix fields key =
  let* raw = find_field ~prefix fields key in
  match raw with
  | Otoml.TomlTableArray tables ->
    List.fold_left
      (fun acc item ->
         let* rev = acc in
         match item with
         | Otoml.TomlTable sub | Otoml.TomlInlineTable sub -> Ok (sub :: rev)
         | Otoml.TomlString _
         | Otoml.TomlInteger _
         | Otoml.TomlFloat _
         | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _
         | Otoml.TomlLocalDateTime _
         | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _
         | Otoml.TomlArray _
         | Otoml.TomlTableArray _ -> Error (Wrong_type (prefix ^ key)))
      (Ok [])
      tables
    |> Result.map List.rev
  | Otoml.TomlString _
  | Otoml.TomlInteger _
  | Otoml.TomlFloat _
  | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _
  | Otoml.TomlArray _
  | Otoml.TomlTable _
  | Otoml.TomlInlineTable _ -> Error (Wrong_type (prefix ^ key))
;;

let parse_salience fields =
  let prefix = "salience." in
  let allowed =
    [ "q0_weight_bps"
    ; "q1_weight_bps"
    ; "q2_weight_bps"
    ; "q3_weight_bps"
    ; "q4_weight_bps"
    ; "coalesce_bonus_per_occurrence_bps"
    ; "coalesce_bonus_cap_bps"
    ]
  in
  let* () = check_allowed_keys ~prefix ~allowed fields in
  let* q0_weight_bps = require_int ~prefix fields "q0_weight_bps" in
  let* q1_weight_bps = require_int ~prefix fields "q1_weight_bps" in
  let* q2_weight_bps = require_int ~prefix fields "q2_weight_bps" in
  let* q3_weight_bps = require_int ~prefix fields "q3_weight_bps" in
  let* q4_weight_bps = require_int ~prefix fields "q4_weight_bps" in
  let* coalesce_bonus_per_occurrence_bps =
    require_int ~prefix fields "coalesce_bonus_per_occurrence_bps"
  in
  let* coalesce_bonus_cap_bps =
    require_int ~prefix fields "coalesce_bonus_cap_bps"
  in
  let raw : Attention_scheduler.Salience_queue.policy =
    { q0_weight_bps
    ; q1_weight_bps
    ; q2_weight_bps
    ; q3_weight_bps
    ; q4_weight_bps
    ; coalesce_bonus_per_occurrence_bps
    ; coalesce_bonus_cap_bps
    }
  in
  Attention_scheduler.Salience_queue.validate_policy raw
  |> Result.map_error (fun err -> Invalid_salience err)
;;

let parse_cognitive fields =
  let prefix = "cognitive." in
  let allowed =
    [ "system1_max_latency_ms"
    ; "system2_escalate_uncertainty_bps"
    ; "system2_panel_quorum"
    ]
  in
  let* () = check_allowed_keys ~prefix ~allowed fields in
  let* system1_max_latency_ms =
    require_int ~prefix fields "system1_max_latency_ms"
  in
  let* system2_escalate_uncertainty_bps =
    require_int ~prefix fields "system2_escalate_uncertainty_bps"
  in
  let* system2_panel_quorum =
    require_int ~prefix fields "system2_panel_quorum"
  in
  Ok
    { system1_max_latency_ms
    ; system2_escalate_uncertainty_bps
    ; system2_panel_quorum
    }
;;

let parse_ssh_tenancy fields =
  let prefix = "sandbox." in
  let allowed =
    [ "shim_install_template"
    ; "config_template"
    ; "prefer_tier"
    ; "fallback_tier"
    ]
  in
  let* () = check_allowed_keys ~prefix ~allowed fields in
  let* shim_install_template =
    require_string ~prefix fields "shim_install_template"
  in
  let* config_template = require_string ~prefix fields "config_template" in
  let* prefer_raw = require_string ~prefix fields "prefer_tier" in
  let* fallback_raw = require_string ~prefix fields "fallback_tier" in
  let map_enum = function
    | Ok tier -> Ok tier
    | Error (`Invalid_enum (key, value)) -> Error (Invalid_enum { key; value })
  in
  let* prefer_tier =
    map_enum (sandbox_tier_of_string ~key:"sandbox.prefer_tier" prefer_raw)
  in
  let* fallback_tier =
    map_enum (sandbox_tier_of_string ~key:"sandbox.fallback_tier" fallback_raw)
  in
  Ok { shim_install_template; config_template; prefer_tier; fallback_tier }
;;

let parse_corp index fields =
  let prefix = Printf.sprintf "corporations[%d]." index in
  let allowed =
    [ "corp_id"
    ; "display_name"
    ; "mission_prompt_ref"
    ; "authorized_shares"
    ; "governance_quorum_bps"
    ]
  in
  let* () = check_allowed_keys ~prefix ~allowed fields in
  let* corp_id = require_string ~prefix fields "corp_id" in
  let* display_name = require_string ~prefix fields "display_name" in
  let* mission_prompt_ref = require_string ~prefix fields "mission_prompt_ref" in
  let* authorized_shares = require_int ~prefix fields "authorized_shares" in
  let* governance_quorum_bps =
    require_int ~prefix fields "governance_quorum_bps"
  in
  Ok
    { corp_id
    ; display_name
    ; mission_prompt_ref
    ; authorized_shares
    ; governance_quorum_bps
    }
;;

let of_toml_string contents =
  match Otoml.Parser.from_string_result contents with
  | Error msg -> Error (Toml_syntax msg)
  | Ok
      ( Otoml.TomlString _
      | Otoml.TomlInteger _
      | Otoml.TomlFloat _
      | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _
      | Otoml.TomlArray _
      | Otoml.TomlTableArray _ ) -> Error (Wrong_type "<root>")
  | Ok (Otoml.TomlTable root_fields | Otoml.TomlInlineTable root_fields) ->
    let allowed_root =
      [ "world_id"; "wit_catalog_ref"; "salience"; "cognitive"; "sandbox"; "corporations" ]
    in
    let* () = check_allowed_keys ~prefix:"" ~allowed:allowed_root root_fields in
    let* world_id = require_string ~prefix:"" root_fields "world_id" in
    let* wit_catalog_ref =
      require_string ~prefix:"" root_fields "wit_catalog_ref"
    in
    let* salience_tbl = require_table ~prefix:"" root_fields "salience" in
    let* salience_policy = parse_salience salience_tbl in
    let* cognitive_tbl = require_table ~prefix:"" root_fields "cognitive" in
    let* cognitive = parse_cognitive cognitive_tbl in
    let* sandbox_tbl = require_table ~prefix:"" root_fields "sandbox" in
    let* ssh_tenancy = parse_ssh_tenancy sandbox_tbl in
    let* corp_tables =
      require_table_array ~prefix:"" root_fields "corporations"
    in
    (match corp_tables with
     | [] -> Error Empty_corporations
     | _ :: _ ->
       let* corporations =
         List.mapi (fun idx tbl -> idx, tbl) corp_tables
         |> List.fold_left
              (fun acc (idx, tbl) ->
                 let* rev = acc in
                 let* corp = parse_corp idx tbl in
                 Ok (corp :: rev))
              (Ok [])
         |> Result.map List.rev
       in
       Ok
         { world_id
         ; wit_catalog_ref
         ; salience_policy
         ; cognitive
         ; ssh_tenancy
         ; corporations
         })
;;

let corp_seed_to_yojson (c : corp_seed) =
  `Assoc
    [ "corp_id", `String c.corp_id
    ; "display_name", `String c.display_name
    ; "mission_prompt_ref", `String c.mission_prompt_ref
    ; "authorized_shares", `Int c.authorized_shares
    ; "governance_quorum_bps", `Int c.governance_quorum_bps
    ]
;;

let to_yojson (charter : t) =
  let p = charter.salience_policy in
  `Assoc
    [ "world_id", `String charter.world_id
    ; "wit_catalog_ref", `String charter.wit_catalog_ref
    ; ( "salience_policy"
      , `Assoc
          [ "q0_weight_bps", `Int p.q0_weight_bps
          ; "q1_weight_bps", `Int p.q1_weight_bps
          ; "q2_weight_bps", `Int p.q2_weight_bps
          ; "q3_weight_bps", `Int p.q3_weight_bps
          ; "q4_weight_bps", `Int p.q4_weight_bps
          ; "coalesce_bonus_per_occurrence_bps", `Int p.coalesce_bonus_per_occurrence_bps
          ; "coalesce_bonus_cap_bps", `Int p.coalesce_bonus_cap_bps
          ] )
    ; ( "cognitive"
      , `Assoc
          [ "system1_max_latency_ms", `Int charter.cognitive.system1_max_latency_ms
          ; ( "system2_escalate_uncertainty_bps"
            , `Int charter.cognitive.system2_escalate_uncertainty_bps )
          ; "system2_panel_quorum", `Int charter.cognitive.system2_panel_quorum
          ] )
    ; ( "ssh_tenancy"
      , `Assoc
          [ "shim_install_template", `String charter.ssh_tenancy.shim_install_template
          ; "config_template", `String charter.ssh_tenancy.config_template
          ; "prefer_tier", `String (sandbox_tier_to_string charter.ssh_tenancy.prefer_tier)
          ; "fallback_tier", `String (sandbox_tier_to_string charter.ssh_tenancy.fallback_tier)
          ] )
    ; "corporations", `List (List.map corp_seed_to_yojson charter.corporations)
    ]
;;
