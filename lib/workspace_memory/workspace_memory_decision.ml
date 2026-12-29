module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request

open Result.Syntax

(* Use the same action table for the provider schema and the wire decoder. *)
let actions =
  [ "join_claim", `Join_claim
  ; "create_claim", `Create_claim
  ; "join_new_claim", `Join_new_claim
  ; "join_conflict", `Join_conflict
  ; "create_conflict", `Create_conflict
  ; "join_new_conflict", `Join_new_conflict
  ; "exclude", `Exclude ]

let text_schema = `Assoc ["type", `String "string"; "minLength", `Int 1]
let output_schema =
  `Assoc ["type", `String "object";
          "properties", `Assoc ["decisions", `Assoc
            ["type", `String "array"; "items", `Assoc
              ["type", `String "object";
               "properties", `Assoc
                 ["fact_id", text_schema;
                  "kind", `Assoc ["type", `String "string";
                     "enum", `List (List.map (fun (name, _) -> `String name) actions)];
                  "value", text_schema];
               "required", `List [`String "fact_id"; `String "kind"; `String "value"];
               "additionalProperties", `Bool false]]];
          "required", `List [`String "decisions"];
          "additionalProperties", `Bool false]

let field_text fields name =
  match List.assoc_opt name fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error ("workspace curator decision " ^ name ^ " must be nonblank text")

module String_map = Map.Make (String)

let local_map pairs =
  List.fold_left (fun map (local, value) -> String_map.add local value map) String_map.empty pairs

let decode ~batch json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"workspace curator output"
      ~required:["decisions"]
      json in
  let* rows = match List.assoc "decisions" fields with
    | `List rows -> Ok rows
    | _ -> Error "workspace curator decisions must be an array" in
  let selected = Request.selected_ids batch in
  let facts = local_map (List.map (fun (id, (pending : Ledger.pending_fact)) -> id, pending.fact) selected) in
  let claims = local_map (Request.claim_ids batch) in
  let conflicts = local_map (Request.conflict_ids batch) in
  let parse row =
    let* fields =
      Json_decode_fields.object_fields
        ~context:"workspace curator decision"
        ~required:["fact_id"; "kind"; "value"]
        row in
    let* id = field_text fields "fact_id" in
    let* kind = field_text fields "kind" in
    let* value = field_text fields "value" in
    let* fact = match String_map.find_opt id facts with
      | Some fact -> Ok fact
      | None -> Error ("workspace curator named a fact outside the selected batch: " ^ id) in
    let shown what entries = match String_map.find_opt value entries with
      | Some ledger_id -> Ok ledger_id
      | None -> Error ("workspace curator named a " ^ what ^ " this request does not show: " ^ value) in
    let* decision = match List.assoc_opt kind actions with
      | Some `Join_claim -> let+ id = shown "claim" claims in Ledger.Join_claim id
      | Some `Create_claim -> Ok (Ledger.Create_claim value)
      | Some `Join_new_claim -> let+ creator = shown "selected fact" facts in Ledger.Join_new_claim creator
      | Some `Join_conflict -> let+ id = shown "conflict" conflicts in Ledger.Join_conflict id
      | Some `Create_conflict -> Ok (Ledger.Create_conflict value)
      | Some `Join_new_conflict -> let+ creator = shown "selected fact" facts in Ledger.Join_new_conflict creator
      | Some `Exclude -> Ok (Ledger.Exclude value)
      | None -> Error ("unknown workspace curator decision kind: " ^ kind) in
    Ok ({ fact; decision } : Ledger.assignment) in
  let* assignments = Masc_result_list.map parse rows in
  Ledger.prepare ~selected:batch.selected assignments
  |> Result.map_error Ledger.apply_error_to_string
