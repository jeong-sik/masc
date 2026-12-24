let masked_json ~key raw =
  let trimmed = String.trim raw in
  let json =
    if String.equal trimmed "" then `Assoc [ (key, `String "(empty)") ]
    else
      match Yojson.Safe.from_string trimmed with
      | json -> json
      | exception Yojson.Json_error _ -> `Assoc [ (key, `String raw) ]
  in
  Secret_key_name.mask_json json
  |> Approval_text_mask.redact_json ~redact_text:Secret_patterns.redact_text
  |> Command_secret_mask.redact_json
