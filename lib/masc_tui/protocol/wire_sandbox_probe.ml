open Result.Syntax
open Json_decode_fields

type target = Fleet | Keeper of string

type request = {
  target : target;
  expected_workspace : Wire_common.expected_workspace;
}

type receipt =
  | Fleet_started
  | Fleet_in_progress
  | Keeper_observed of { keeper : string; measured_at : float }

let path = function
  | Fleet -> "/api/v1/infra/sandboxes/probe"
  | Keeper _ -> "/api/v1/infra/sandboxes/keeper-probe"

let encode { target; expected_workspace } =
  let scope = match target with
    | Fleet -> "scope", `String "all"
    | Keeper keeper -> "keeper", `String keeper
  in
  `Assoc [scope; "expected_workspace", Wire_common.encode_expected_workspace expected_workspace]

let only_fields ~required = function
  | `Assoc fields -> object_members ~context:"sandbox measurement" ~required fields
  | _ -> Error "expected a sandbox measurement object"

let decode target json =
  let* () = only_fields ~required:["schema_version"; "instance_id"; "generated_at_unix"; "data"] json in
  let* meta, data = Wire_common.unwrap_v2_envelope json in
  if meta.schema_version <> 1 then Error "unsupported sandbox measurement schema"
  else match target with
  | Fleet ->
      let* () = only_fields ~required:["scope"; "accepted"; "refresh_started"] data in
      let* () = Wire_common.require_string_value data "scope" "all" in
      let* accepted = required_bool_field data "accepted" in
      let* started = required_bool_field data "refresh_started" in
      if not accepted then Error "sandbox inventory refresh was not accepted"
      else Ok (if started then Fleet_started else Fleet_in_progress)
  | Keeper keeper ->
      let* () = only_fields ~required:["keeper"; "status"; "measured_at_unix"] data in
      let* () = Wire_common.require_string_value data "keeper" keeper in
      let* () = Wire_common.require_string_value data "status" "observed" in
      let* measured_at = Wire_common.required_nonnegative_float data "measured_at_unix" in
      Ok (Keeper_observed { keeper; measured_at })
