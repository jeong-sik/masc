type t = Agent_core_sha256.t

let of_blob (blob : Tool_output.artifact_ref) = blob.sha256

let of_json = function
  | `String sha256 ->
    Agent_core_sha256.of_hex sha256
    |> Result.map_error (fun error ->
      "Artifact must be the sha256 an export returned: "
      ^ Agent_core_sha256.hex_error_to_string error)
  | `Assoc _ | `List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ ->
    Error "Artifact must be the sha256 string an export returned"
;;

let to_json sha256 = `String (Agent_core_sha256.to_hex sha256)
