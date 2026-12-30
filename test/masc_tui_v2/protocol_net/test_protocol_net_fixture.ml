open Masc_tui_core

let t0 = Clock.Mono.of_ns 1_000_000_000L

let parse_json s = Yojson.Safe.from_string s

let expect_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: expected Ok, got Error %S" label msg

let expect_err label = function
  | Error msg -> msg
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label

(* The sandbox in a [Query.keeperSandbox] answer that found one. *)
let expect_found_sandbox label read =
  match expect_ok label read with
  | Masc_tui_protocol.Wire_infra.Keeper_sandbox_found found -> found
  | Keeper_sandbox_pending { message; _ }
  | Keeper_sandbox_not_found { message; _ }
  | Keeper_sandbox_invalid_name { message; _ }
  | Keeper_sandbox_unavailable { message } ->
      Alcotest.failf "%s: expected a sandbox, got %S" label message

(* A [Query.runtimeResolved] answer as the server sends it. *)
let resolved_runtime_json ?effort ?(is_local = false)
    ?(credential_state = "CONFIGURED") ~id ~provider_id ~provider ~model () :
    Yojson.Safe.t =
  `Assoc
    [ "runtimeId", `String id
    ; "provider", `String provider
    ; "providerId", `String provider_id
    ; "model", `String model
    ; ( "declaredReasoningEffort"
      , match effort with Some e -> `String e | None -> `Null )
    ; "isLocal", `Bool is_local
    ; "credentialState", `String credential_state
    ; "supportsImageInput", `Bool false
    ; "supportsImageOutput", `Bool false
    ]

let resolved_lane_json ~id runtime_ids : Yojson.Safe.t =
  `Assoc
    [ "laneId", `String id
    ; "runtimeIds", `List (List.map (fun r -> `String r) runtime_ids)
    ]

let runtime_resolved_answer ?(lanes = []) ~runtimes () : Yojson.Safe.t =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "runtimeResolved"
            , `Assoc [ "runtimes", `List runtimes; "lanes", `List lanes ] )
          ] )
    ]

let assoc_keys = function
  | `Assoc fields -> List.sort String.compare (List.map fst fields)
  | _ -> Alcotest.fail "expected JSON object"

let json_field key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some v -> v
      | None -> Alcotest.failf "missing JSON key %S" key)
  | _ -> Alcotest.failf "expected JSON object for key %S" key
