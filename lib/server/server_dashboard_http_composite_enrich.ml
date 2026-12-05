open Server_dashboard_http_composite_claims
open Server_dashboard_http_composite_recommendations

let keeper_field = "keeper"
let secret_projection_field = "secret_projection"

let enrich_composite_snapshot_json
      ~(config : Workspace.config)
      (entry : Keeper_registry.registry_entry)
      json
  =
  let keeper_name = entry.name in
  match json with
  | `Assoc fields ->
    let fields =
      List.filter
        (fun (name, _) ->
           not
             (String.equal name keeper_field
              || String.equal name "execution"
              || String.equal name "activation_readiness"
              || String.equal name "runtime_attention"
              || String.equal name "recommended_actions"))
        fields
    in
    let execution =
      composite_execution_receipt_json ~config ~keeper_name
    in
    let attention = composite_runtime_attention ~snapshot:json ~execution in
    let recommended_actions =
      composite_recommended_actions_json ~keeper_name ~snapshot:json ~execution ~attention
    in
    let runtime_attention = composite_runtime_attention_json attention ~snapshot:json in
    let secret_projection =
      Keeper_secret_projection.dashboard_status_json
        ~base_path:config.base_path
        ~keeper_name
    in
    `Assoc
      (fields
       @ [ keeper_field, `String keeper_name
         ; "activation_readiness", keeper_activation_readiness_json entry.meta
         ; "execution", execution
         ; "runtime_attention", runtime_attention
         ; "recommended_actions", recommended_actions
         ; secret_projection_field, secret_projection
         ])
  | other -> other
;;

let dashboard_keeper_composite_json
      ~(config : Workspace.config)
      (entry : Keeper_registry.registry_entry)
  : Yojson.Safe.t
  =
  Keeper_composite_observer.observe entry
  |> Keeper_composite_observer.snapshot_to_json
  |> enrich_composite_snapshot_json ~config entry
;;
