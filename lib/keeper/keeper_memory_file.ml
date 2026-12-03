type digest = string

let max_bytes = 1_048_576

let digest_of_wire value =
  if String.length value = 71 && String.starts_with ~prefix:"sha256:" value
     && String_util.is_lowercase_sha256_hex (String.sub value 7 64)
  then Some value
  else None
;;

let digest bytes = "sha256:" ^ Agent_core_sha256.(to_hex (digest_string bytes))
let digest_to_wire value = value
