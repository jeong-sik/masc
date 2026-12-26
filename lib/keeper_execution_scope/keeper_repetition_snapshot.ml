open Result.Syntax

let require_string json name =
  match Yojson.Safe.Util.member name json with
  | `String value -> Ok value
  | _ -> Error (name ^ " must be a string")

let require_list json name =
  match Yojson.Safe.Util.member name json with
  | `List values -> Ok values
  | _ -> Error (name ^ " must be a list")

module Id = Keeper_execution_scope_id

module Scopes = Map.Make (Id)

type admission = Fresh of Id.t
type observation =
  { tool_name : string
  ; input_fingerprint : Agent_core_sha256.t option
  ; output_fingerprint : Agent_core_sha256.t option
  }
(* A direct operation saves the whole state after each of its tool calls, and
   the state keeps the calls of every earlier operation. So a call becomes JSON
   once, when it enters the state, and [to_json] links that value. *)
type recorded = { observation : observation; json : Yojson.Safe.t }
type t = { active : Id.t option; scopes : recorded list Scopes.t }
type error =
  | Invalid_snapshot of string
  | Invalid_observation of string
  | Unknown_scope of Id.t
  | Restore_target_conflict

let error_to_string = function
  | Invalid_snapshot detail -> "invalid repetition scope checkpoint: " ^ detail
  | Invalid_observation detail -> "invalid repetition observation: " ^ detail
  | Unknown_scope id -> "repetition scope was not admitted: " ^ Yojson.Safe.to_string (Id.to_json id)
  | Restore_target_conflict -> "runtime context already contains different repetition scope evidence"

let empty = { active = None; scopes = Scopes.empty }
let active state = state.active
let scope_ids state = List.map fst (Scopes.bindings state.scopes)

let admit state (Fresh id) =
  let scopes =
    if Scopes.mem id state.scopes then state.scopes
    else Scopes.add id [] state.scopes
  in
  Ok { active = Some id; scopes }

let observation_to_json observation =
  let optional = function None -> `Null | Some digest -> `String (Agent_core_sha256.to_hex digest) in
  `Assoc [ "tool_name", `String observation.tool_name
         ; "input_fingerprint", optional observation.input_fingerprint
         ; "output_fingerprint", optional observation.output_fingerprint ]

let recorded observation = { observation; json = observation_to_json observation }

let record state ~scope observation =
  match Scopes.find_opt scope state.scopes with
  | None -> Error (Unknown_scope scope)
  | Some previous ->
      Ok { state with scopes = Scopes.add scope (recorded observation :: previous) state.scopes }

let observations state ~scope =
  match Scopes.find_opt scope state.scopes with
  | None -> Error (Unknown_scope scope)
  | Some calls -> Ok (List.map (fun call -> call.observation) calls)

let check_tool_name tool_name =
  if String.trim tool_name = "" then Error "tool_name must not be blank" else Ok ()

let observation_of_json json =
  let* _ =
    Json_decode_fields.object_fields ~context:"repetition observation"
      ~required:[ "tool_name"; "input_fingerprint"; "output_fingerprint" ] json
  in
  let* tool_name = require_string json "tool_name" in
  let* () = check_tool_name tool_name in
  let fingerprint name =
    match Yojson.Safe.Util.member name json with
    | `Null -> Ok None
    | `String value ->
        (match Agent_core_sha256.of_hex value with
         | Ok digest -> Ok (Some digest)
         | Error _ -> Error (name ^ " must be null or a SHA-256 digest"))
    | _ -> Error (name ^ " must be null or a SHA-256 digest")
  in
  let* input_fingerprint = fingerprint "input_fingerprint" in
  let* output_fingerprint = fingerprint "output_fingerprint" in
  Ok { tool_name; input_fingerprint; output_fingerprint }

let observation ~tool_name ~input_fingerprint ~output_fingerprint =
  match check_tool_name tool_name with
  | Ok () -> Ok { tool_name; input_fingerprint; output_fingerprint }
  | Error detail -> Error (Invalid_observation detail)

let to_json state =
  `Assoc
    [ "schema", `String "masc.keeper_repetition_scopes.v1"
    ; "active", Option.fold ~none:`Null ~some:Id.to_json state.active
    ; "scopes", `List (Scopes.bindings state.scopes |> List.map (fun (id, calls) ->
        `Assoc [ "id", Id.to_json id
               ; "observations", `List (List.map (fun call -> call.json) calls) ])) ]

let of_json json =
  let decode () =
    let* _ =
      Json_decode_fields.object_fields ~context:"repetition scopes"
        ~required:[ "schema"; "active"; "scopes" ] json
    in
    let* schema = require_string json "schema" in
    let* () = if schema = "masc.keeper_repetition_scopes.v1" then Ok () else Error "unsupported schema" in
    let* rows = require_list json "scopes" in
    let* scopes = List.fold_left (fun acc row ->
      let* scopes = acc in
      let* _ =
        Json_decode_fields.object_fields ~context:"repetition scope row"
          ~required:[ "id"; "observations" ] row
      in
      let* id = Id.of_json (Yojson.Safe.Util.member "id" row) in
      if Scopes.mem id scopes then Error "duplicate repetition scope"
      else
        let* calls = require_list row "observations" in
        let* reversed = List.fold_left (fun acc call ->
          let* acc = acc in
          let* observation = observation_of_json call in
          Ok (recorded observation :: acc)) (Ok []) calls in
        Ok (Scopes.add id (List.rev reversed) scopes)) (Ok Scopes.empty) rows in
    let* active = match Yojson.Safe.Util.member "active" json with
      | `Null -> Ok None
      | value -> Id.of_json value |> Result.map Option.some in
    match active with
    | Some id when not (Scopes.mem id scopes) -> Error "active scope was not admitted"
    | Some _ | None -> Ok { active; scopes }
  in
  decode () |> Result.map_error (fun detail -> Invalid_snapshot detail)

let same_call { observation = a; _ } { observation = b; _ } =
  String.equal a.tool_name b.tool_name
  && Option.equal Agent_core_sha256.equal a.input_fingerprint b.input_fingerprint
  && Option.equal Agent_core_sha256.equal a.output_fingerprint b.output_fingerprint

let equal a b =
  Option.equal Id.equal a.active b.active
  && Scopes.equal (List.equal same_call) a.scopes b.scopes

let restore_scope ~scope ~source ~target =
  match Scopes.find_opt scope source.scopes with
  | None -> Error (Unknown_scope scope)
  | Some observations ->
    match Scopes.find_opt scope target.scopes with
    | Some current when not (List.equal same_call current observations) ->
        Error Restore_target_conflict
    | Some _ | None -> Ok {active=Some scope; scopes=Scopes.add scope observations target.scopes}
