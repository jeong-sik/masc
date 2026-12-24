
let sanitize_parts parts =
  let rec redact prev_sensitive acc = function
    | [] -> String.concat " " (List.rev acc)
    | part :: rest ->
      let part =
        if prev_sensitive && part <> ""
        then "[REDACTED]"
        else
          part
          |> Url_userinfo.redact_text
          |> Secret_patterns.redact_inline_secret_assignment
          |> Secret_patterns.redact_text
          (* A word can be a whole command: the script of [sh -c]. *)
          |> Command_secret_mask.redact_command
      in
      let next_sensitive =
        List.mem (String.lowercase_ascii part) Secret_patterns.sensitive_cli_flags
      in
      redact next_sensitive (part :: acc) rest
  in
  redact false [] parts
;;

let sanitize_command_for_log cmd =
  let trimmed = String.trim cmd in
  if trimmed = ""
  then "[EMPTY]"
  else if Secret_patterns.command_has_sensitive_cli_marker cmd
  then "[REDACTED]"
  else
    cmd
    |> Url_userinfo.redact_text
    |> Secret_patterns.redact_inline_secret_assignment
    |> Secret_patterns.redact_text
;;

let sanitize_command_for_log_of_ir ~fallback_cmd ir =
  match Exec_policy_literal_words.flat_stage_words ir with
  | [] -> sanitize_command_for_log fallback_cmd
  | parts -> sanitize_parts parts
;;

let truncate_for_log ?(max_len = 240) s =
  String_util.utf8_safe ~max_bytes:(max_len + 3) ~suffix:"..." s |> String_util.to_string
;;
