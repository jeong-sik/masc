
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

let sanitize_stages stages =
  (* A flag belongs to its executable. Keep the existing stream of words
     for headers and keys, which can span the flattened log line. *)
  let parts = List.concat_map Command_secret_mask.redact_http_arguments stages in
  (* [opener] is a hidden word that may say the next one is a secret: the [Bearer] of
     [--with-token Bearer x]. The log reads the whole line once more, but by then
     the word it would know [x] by is gone. *)
  let rec redact ~prev_sensitive ~opener acc = function
    | [] -> String.concat " " (List.rev acc)
    | word :: rest ->
      (* The log would know what is behind a header or a key by that word too, so what
         goes on behind it is hidden here. *)
      let hide ~opener =
        let acc = "[REDACTED]" :: acc in
        match Secret_patterns.words_behind_a_split_secret word rest with
        | Some rest -> redact ~prev_sensitive:false ~opener:None acc rest
        | None ->
          (* Asked of the word as it came: in [--with-token --password x] the second
             flag is hidden as a value, and [x] is still one. *)
          redact
            ~prev_sensitive:(Command_secret_mask.is_secret_flag word)
            ~opener
            acc
            rest
      in
      (* A word that holds its secret, as [Bearer x] does, opens nothing. *)
      let opens_a_secret () = String.equal (Secret_patterns.redact_text word) word in
      (match opener with
       | Some _ when String.equal (String.trim word) "" ->
         redact ~prev_sensitive:false ~opener (word :: acc) rest
       | Some opener when hides_the_rest opener ->
         String.concat " " (List.rev ("[REDACTED]" :: acc))
       | Some opener when is_hidden_after opener word ->
         hide ~opener:(if opens_a_secret () then Some (String.trim word) else None)
       | (Some _ | None) when prev_sensitive && word <> "" ->
         (* A line end behind [Bearer] would cut it off from the next word. *)
         hide ~opener:(if opens_a_secret () then Some (String.trim word) else None)
       | Some _ | None ->
         let part =
           word
           |> Url_userinfo.redact_text
           |> Secret_patterns.redact_inline_secret_assignment
           |> Secret_patterns.redact_text
           (* A word can be a whole command: the script of [sh -c]. *)
           |> Command_secret_mask.redact_command
         in
         (* Where the name of a header stays in view, the log hides what is behind it. *)
         let opener =
           if (not (String.equal part word)) && opens_a_secret () then Some word else None
         in
         redact
           ~prev_sensitive:(Command_secret_mask.is_secret_flag word)
           ~opener
           (part :: acc)
           rest)
  in
  redact ~prev_sensitive:false ~opener:None [] parts
;;

let sanitize_parts parts = sanitize_stages [ parts ]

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
    |> Command_secret_mask.redact_http_login ~in_prose:false
;;

let sanitize_command_for_log_of_ir ~fallback_cmd ir =
  match Exec_policy_literal_words.stage_words ir with
  | [] -> sanitize_command_for_log fallback_cmd
  | stages -> sanitize_stages stages
;;

let truncate_for_log ?(max_len = 240) s =
  String_util.utf8_safe ~max_bytes:(max_len + 3) ~suffix:"..." s |> String_util.to_string
;;
