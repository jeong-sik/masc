let s256 verifier =
  Agent_core_sha256.digest_string verifier
  |> Agent_core_sha256.to_raw_string
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
;;
