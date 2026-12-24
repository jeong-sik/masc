(* See dashboard_http_keeper_snapshot.mli. *)

let config_revision_json = function
  | Ok revision -> Keeper_turn_up_config_persistence.config_revision_to_yojson revision
  | Error detail ->
    `Assoc [ "state", `String "unavailable"; "detail", `String detail ]
;;

let accounted_usage_json (usage : Keeper_meta_contract.usage_metrics) =
  let totals cost_usd =
    `Assoc
      [ "input_tokens", `Int usage.total_input_tokens
      ; "output_tokens", `Int usage.total_output_tokens
      ; "cost_usd", cost_usd
      ]
  in
  match Keeper_cost_coverage.accounted_usage usage.total_cost_usd with
  | Tokens_and_cost amount -> totals (`Float amount)
  | Tokens_only -> totals `Null
  | Incomplete -> `Null
;;

let keeper_config_json (config : Workspace.config) name =
  match Keeper_meta_store.read_meta config name with
  | Error message -> `Not_found, `Assoc [ "error", `String message ]
  | Ok None ->
    ( `Not_found
    , `Assoc [ "error", `String (Printf.sprintf "keeper %S not found" name) ] )
  | Ok (Some meta) ->
    let usage = meta.runtime.usage in
    ( `OK
    , `Assoc
        [ "name", `String meta.name
        ; ( "config_revision"
          , config_revision_json
              (Keeper_turn_up_config_persistence.current_config_revision
                 ~config
                 ~keeper_name:name) )
        ; ( "metrics"
          , `Assoc
              [ "total_turns", `Int usage.total_turns
              ; "accounted_usage", accounted_usage_json usage
              ] )
        ] )
;;
