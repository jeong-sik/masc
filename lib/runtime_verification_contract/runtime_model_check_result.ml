open Result.Syntax
open Json_decode_fields

type identity = { check_id : string; source_revision : string }

type t =
  | Answered of { account : string; model : string option; seconds : float }
  | Silent of { account : string; code : string; message : string; detail : string option }
  | Refused of Yojson.Safe.t list

type event = { step : int; outcome : (t, string) result }

let matches ~accounts = function
  | Refused _ -> true
  | Answered { account; _ } | Silent { account; _ } ->
    Option.fold ~none:true ~some:(List.mem account) accounts
;;

let usable = function
  | Answered _ -> true
  | Refused _ -> false
  | Silent { code; _ } ->
    let open Runtime_verification_contract in
    String.equal code (code_name Quota_exhausted) || String.equal code (code_name Rate_limited)
;;

let nonblank json key =
  let* value = required_string_field json key in
  if String.trim value = ""
  then Error (Printf.sprintf "empty %s in model check" key)
  else Ok value
;;

let refusal json =
  let* fields =
    match (json : Yojson.Safe.t) with
    | `Assoc fields -> Ok fields
    | `Bool _ | `Null | `String _ | `Int _ | `Intlit _ | `List _ | `Float _ ->
      Error "refusal: expected an object"
  in
  let optional = List.filter_map (fun (name, _) -> if name = "code" then None else Some name) fields in
  let* () = object_members ~context:"refusal" ~required:[ "code" ] ~optional fields in
  let+ _ = nonblank json "code" in
  json
;;

let outcome json ~identity_keys =
  let common = [ "step"; "account"; "answered"; "usable" ] in
  let fields extra =
    object_fields ~context:"model check" ~required:(common @ identity_keys @ extra) json
  in
  let* answered = required_bool_field json "answered" in
  let* account = required_nullable_nonblank_string_field json "account" in
  let* declared = required_bool_field json "usable" in
  let* result =
    match answered, account with
    | true, None -> Error "account: missing for an answer"
    | true, Some account ->
      let* _ = fields [ "model"; "seconds" ] in
      let* model = required_nullable_nonblank_string_field json "model" in
      let* seconds = required_nullable_float_field json "seconds" in
      (match seconds with
       | Some seconds when Float.is_finite seconds && seconds >= 0. ->
         Ok (Answered { account; model; seconds })
       | Some _ | None -> Error "seconds: expected a finite non-negative duration")
    | false, Some account ->
      let* _ = fields [ "code"; "message"; "detail" ] in
      let* code = nonblank json "code" in
      let* message = nonblank json "message" in
      let+ detail = required_nullable_string_field json "detail" in
      Silent { account; code; message; detail }
    | false, None ->
      let* _ = fields [ "refusals" ] in
      let* items = required_list_field json "refusals" in
      (match items with
       | [] -> Error "refusals: no reason for not asking"
       | _ :: _ ->
         let+ reasons = decode_list "refusals" refusal items in
         Refused reasons)
  in
  if Bool.equal declared (usable result)
  then Ok result
  else Error "usable: inconsistent with model check evidence"
;;

let read ~identity json =
  let* identity_keys =
    match identity with
    | None -> Ok []
    | Some expected ->
      let* check_id = required_string_field json "check_id" in
      let* source_revision = required_string_field json "source_revision" in
      if String.equal check_id expected.check_id
         && String.equal source_revision expected.source_revision
      then Ok [ "check_id"; "source_revision" ]
      else Error "model check: another request or settings revision"
  in
  let+ step = required_nonnegative_int_field json "step" in
  { step; outcome = outcome json ~identity_keys }
;;
