let max_bytes = 1_048_576

let wire_prefix = "sha256:"

let digest_of_wire value =
  if String.starts_with ~prefix:wire_prefix value
  then (
    let start = String.length wire_prefix in
    String.sub value start (String.length value - start)
    |> Agent_core_sha256.of_hex
    |> Result.to_option)
  else None
;;

let digest_to_wire digest = wire_prefix ^ Agent_core_sha256.to_hex digest
