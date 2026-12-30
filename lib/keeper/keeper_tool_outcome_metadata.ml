let declared (metadata : Yojson.Safe.t option) : Keeper_tool_outcome.t option =
  match Tool_outcome_declaration.of_metadata metadata with
  | Some Tool_outcome_declaration.Progress -> Some Keeper_tool_outcome.Progress
  | None -> None
;;

let execution_evidence_metadata_key = "masc.execution_evidence"

let execution_evidence_metadata fields =
  `Assoc [ execution_evidence_metadata_key, `Assoc fields ]
;;

(* A Gate-authorized result keeps its producer's metadata under "producer"
   ([Keeper_gate.authorization_metadata]); read through it the way
   [Tool_projection.artifact_manifest_from_metadata] does. *)
let execution_evidence_of_metadata metadata =
  let relevant (key, _) =
    String.equal key execution_evidence_metadata_key || String.equal key "producer"
  in
  let rec find (value : Yojson.Safe.t) =
    match value with
    | `Assoc fields ->
      (match List.filter relevant fields with
       | [ "producer", producer ] -> find producer
       | [ _, (`Assoc _ as evidence) ] -> Some evidence
       | [ _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) ]
       | [] | _ :: _ :: _ -> None)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  in
  Option.bind metadata find
;;
