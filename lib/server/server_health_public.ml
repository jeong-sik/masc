let server_field = "server"
let server_name = "masc"
let version_field = "version"
let auth_methods_field = "auth_methods"
let live_field = "live"
let ready_field = "ready"
let phase_field = "phase"

type auth_methods =
  { google : bool
  ; github : bool
  ; local_operator : bool
  ; dev_token : bool
  }

let auth_methods_to_json { google; github; local_operator; dev_token } =
  `Assoc
    [ "google", `Bool google
    ; "github", `Bool github
    ; "local_operator", `Bool local_operator
    ; "dev_token", `Bool dev_token
    ]
;;

let default_auth_methods =
  { google = false; github = false; local_operator = false; dev_token = false }
;;

let readiness_fields ~ready ~phase =
  [ ready_field, `Bool ready
  ; phase_field, `String (Server_startup_state.phase_to_string phase)
  ]
;;

let health_json ?(auth_methods = default_auth_methods) ~ready ~phase () =
  `Assoc
    ([ server_field, `String server_name
     ; version_field, `String Build_version.current
     ; "account_mode", `String (Masc_domain.account_mode_label Masc_domain.Multi_account)
     ; live_field, `Bool (Server_startup_state.is_live ())
     ; auth_methods_field, auth_methods_to_json auth_methods
     ]
     @ readiness_fields ~ready ~phase)
;;

let liveness_json = `Assoc [ live_field, `Bool true ]
let step_field = "step"

let readiness_json ~ready ~phase ~step =
  `Assoc
    (readiness_fields ~ready ~phase
     @ (if ready
        then []
        else [ step_field, `String (Startup_progress.step_to_string step) ]))
;;

let capabilities =
  [ "memory_v2"
  ; "infra_sandboxes"
  ; "candle_ledger"
  ; "config_schema"
  ; "task_goal_link"
  ]
;;

let capabilities_json = `List (List.map (fun cap -> `String cap) capabilities)
