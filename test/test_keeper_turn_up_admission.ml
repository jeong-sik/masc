open Alcotest

module Admission = Masc.Keeper_turn_up_admission
module Config = Masc.Keeper_turn_up_config_persistence
module Profile = Masc.Keeper_types_profile

let snapshot = function
  | Config.Missing -> Profile.Declarative_manifest_missing
  | Config.Sha256 sha256 ->
    Profile.Declarative_manifest_present { path = "keeper.toml"; sha256 }
;;

let revisions = [ Config.Missing; Config.Sha256 "first"; Config.Sha256 "second" ]

let assignments =
  let present assignment =
    Runtime_config_projection.Runtime_config_present
      { source_revision = Runtime_config_projection.config_source_revision_of_text "[runtime]\n"
      ; assignment
      }
  in
  [ Runtime_config_projection.Runtime_config_missing
  ; present Runtime_config_projection.Assignment_missing
  ; present (Runtime_config_projection.Assignment_present "local")
  ]
;;

let each_observation check_case =
  List.iter (fun runtime_assignment ->
    List.iter (fun manifest ->
      let observed : Config.config_revision = { manifest; runtime_assignment } in
      List.iter (fun parsed ->
        let expected = { observed with manifest = parsed } in
        check_case ~expected ~observed ~snapshot:(snapshot parsed))
        revisions)
      revisions)
    assignments
;;

let test_reconfigure () =
  each_observation (fun ~expected ~observed ~snapshot ->
    List.iter (fun meta ->
      match Admission.decide ~intent:Upsert ~snapshot ~observed meta with
      | Conflict conflict ->
        check bool "a change occurred" true (expected <> observed);
        check bool "the original revision is reported" true (conflict.expected = expected);
        check bool "the concurrent revision is reported" true (conflict.observed = observed)
      | Create revision ->
        check bool "only absent metadata creates" true (Option.is_none meta);
        check bool "create requires the original revision" true (revision = expected && revision = observed)
      | Update (revision, old) ->
        check (option string) "the observed owner is reconfigured" meta (Some old);
        check bool "update requires the original revision" true (revision = expected && revision = observed)
      | Already_exists -> fail "an ordinary update was rejected as create-only")
      [ None; Some "owner" ])
;;

let test_create_only () =
  each_observation (fun ~expected ~(observed : Config.config_revision) ~snapshot ->
    List.iter (fun meta ->
      let exists = Option.is_some meta || observed.manifest <> Config.Missing in
      match Admission.decide ~intent:Create_only ~snapshot ~observed meta with
      | Already_exists -> check bool "an owner or manifest exists" true exists
      | Conflict conflict ->
        check bool "the manifest was deleted during parsing" true
          (not exists && expected <> observed && conflict.expected = expected
           && conflict.observed = observed)
      | Create revision ->
        check bool "the manifest stayed absent and there is no owner" true
          (not exists && revision = expected && revision = observed)
      | Update _ -> fail "create-only attempted an update")
      [ None; Some "owner" ])
;;

let test_start_declaration () =
  each_observation (fun ~(expected : Config.config_revision) ~observed ~snapshot ->
    let saved = Config.Sha256 "first" in
    let decide = Admission.decide ~intent:(Start_declaration "first") ~snapshot ~observed in
    (match decide (Some "installed") with
     | Already_exists -> ()
     | Update _ | Conflict _ | Create _ -> fail "an installed Keeper must be left alone");
    let unchanged = expected.manifest = saved && observed.manifest = saved in
    match decide None with
    | Create revision ->
      check bool "only the saved declaration starts with the observed assignment"
        true (unchanged && revision = observed)
    | Conflict conflict ->
      check bool "a deleted, changed or inconsistently read declaration stays down"
        true (not unchanged && conflict.expected <> observed && conflict.observed = observed)
    | Already_exists | Update _ -> fail "a declaration without metadata cannot be an update")
;;

let () =
  run "Keeper_turn_up_admission"
    [ "manifest changes during preflight",
      [ test_case "reconfigure" `Quick test_reconfigure
      ; test_case "create only" `Quick test_create_only
      ; test_case "start the declaration just saved" `Quick test_start_declaration
      ]
    ]
;;
