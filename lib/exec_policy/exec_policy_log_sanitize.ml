
(* Whether the rules for text hide [word] because of [opener] in front of it, and not
   for what [word] holds itself. *)
let is_hidden_after opener word =
  not
    (String.ends_with
       ~suffix:(" " ^ Secret_patterns.redact_text word)
       (Secret_patterns.redact_text (opener ^ " " ^ word)))
;;

(* [Cookie:] hides the rest of the line, [Bearer] only the next word. *)
let hides_the_rest opener = is_hidden_after (opener ^ " x") "x"

let sanitize_parts parts =
  (* [opener] is a hidden word that may say the next one is a secret: the [Bearer] of
     [--with-token Bearer x]. The log reads the whole line once more, but by then
     the word it would know [x] by is gone. *)
  let rec redact ~prev_sensitive ~opener acc = function
    | [] -> String.concat " " (List.rev acc)
    | word :: rest ->
      (match opener with
       | Some _ when String.equal word "" ->
         redact ~prev_sensitive:false ~opener (word :: acc) rest
       | Some opener when hides_the_rest opener ->
         String.concat " " (List.rev ("[REDACTED]" :: acc))
       | Some opener when is_hidden_after opener word ->
         redact
           ~prev_sensitive:(Command_secret_mask.is_secret_flag word)
           ~opener:None
           ("[REDACTED]" :: acc)
           rest
       | Some _ | None ->
         let is_a_value = prev_sensitive && word <> "" in
         let behind_a_split_secret =
           if is_a_value
           then Secret_patterns.words_behind_a_split_secret word rest
           else None
         in
         (match behind_a_split_secret with
          | Some rest ->
            redact ~prev_sensitive:false ~opener:None ("[REDACTED]" :: acc) rest
          | None ->
            let part =
              if is_a_value
              then "[REDACTED]"
              else
                word
                |> Url_userinfo.redact_text
                |> Secret_patterns.redact_inline_secret_assignment
                |> Secret_patterns.redact_text
                (* A word can be a whole command: the script of [sh -c]. *)
                |> Command_secret_mask.redact_command
            in
            let opener =
              (* A word that holds its secret, as [Cookie: x] does, opens nothing. Where the
                 name of the header stays in view, the log hides what is behind it. *)
              if (not (String.equal part word))
                 && (String.equal (Secret_patterns.redact_text word) word
                     || (is_a_value && Secret_patterns.ends_in_an_unfinished_header word))
              then
                (* A header holds one line, so a line end behind it would cut it off
                   from the next word. *)
                Some (String.trim word)
              else None
            in
            (* Asked of the word as it came: in [--with-token --password x] the second
               flag is hidden as a value, and [x] is still one. *)
            redact
              ~prev_sensitive:(Command_secret_mask.is_secret_flag word)
              ~opener
              (part :: acc)
              rest))
  in
  redact ~prev_sensitive:false ~opener:None [] parts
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
