open Agent_core_test_deps
open Llm_provider
open Capability_vocab

let rules =
  [ holds "thinking_control_format encoder rejects an empty public token" (fun () ->
      match encode_thinking_control_format (Chat_template_token "") with
      | Error (Invalid_token { token = ""; invalidity = Empty_token }) -> true
      | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
      | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false)
  ; holds "thinking_control_format encoder rejects a whitespace-only public token" (fun () ->
      match encode_thinking_control_format (Chat_template_token " \t ") with
      | Error (Invalid_token { token = " \t "; invalidity = Empty_token }) -> true
      | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
      | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false)
  ; holds "thinking_control_format encoder rejects a padded public token" (fun () ->
      match encode_thinking_control_format (Chat_template_token " <|think|> ") with
      | Error
          (Invalid_token
             { token = " <|think|> "; invalidity = Leading_or_trailing_whitespace }) -> true
      | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
      | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false)
  ; holds "thinking_control_format canonical labels are unique" (fun () ->
      List.length (List.sort_uniq String.compare thinking_control_format_values)
      = List.length thinking_control_format_values)
  ; holds "thinking_control_format decoder rejects noncanonical labels exactly" (fun () ->
      List.for_all
        (fun label ->
           match decode_thinking_control_format { label; token = None } with
           | Error (Unknown_label rejected) -> String.equal rejected label
           | Ok _ | Error (Token_required) | Error (Token_forbidden) | Error (Invalid_token _) -> false)
        [ " thinking_object"
        ; "thinking_object "
        ; "Thinking_object"
        ; "thinking-object"
        ; "no_thinking_control"
        ; ""
        ])
  ; holds "tokenless thinking_control_format forbids a token" (fun () ->
      decode_thinking_control_format
        { label = canonical_label_of_thinking_control_format Thinking_object
        ; token = Some "<|think|>"
        }
      = Error Token_forbidden)
  ; holds "optional thinking_control_format preserves absence without a default" (fun () ->
      decode_optional_thinking_control_format ~label:None ~token:None = Ok None)
  ; holds "optional thinking_control_format rejects an orphan token" (fun () ->
      decode_optional_thinking_control_format ~label:None ~token:(Some "<|think|>")
      = Error Token_forbidden)
  ; holds "preserve_thinking_control_format values parse through the canonical table" (fun () ->
      List.for_all
        (fun raw -> Option.is_some (preserve_thinking_control_format_of_string raw))
        preserve_thinking_control_format_values)
  ; holds "task values parse through the canonical table" (fun () ->
      List.for_all (fun raw -> Option.is_some (task_of_string raw)) task_values)
  ; holds "sampling_parameter values parse through the canonical table" (fun () ->
      List.for_all
        (fun raw -> Option.is_some (sampling_parameter_of_string raw))
        sampling_parameter_values)
  ; holds "every thinking control format survives writing and reading" (fun () ->
      let template = Chat_template_token "<|think|>" in
      let token_label = canonical_label_of_thinking_control_format template in
      List.for_all
        (fun label ->
           let token = if String.equal label token_label then Some "<|think|>" else None in
           match decode_thinking_control_format { label; token } with
           | Error _ -> false
           | Ok format -> encode_thinking_control_format format = Ok { label; token })
        thinking_control_format_values)
  ; holds "a template token is required, and is not trimmed into shape" (fun () ->
      let label = canonical_label_of_thinking_control_format (Chat_template_token "<|think|>") in
      let decode token = decode_thinking_control_format { label; token } in
      decode None = Error Token_required
      && decode (Some "") = Error (Invalid_token { token = ""; invalidity = Empty_token })
      && decode (Some " \t ") = Error (Invalid_token { token = " \t "; invalidity = Empty_token })
      && decode (Some " <|think|> ")
         = Error
             (Invalid_token
                { token = " <|think|> "; invalidity = Leading_or_trailing_whitespace }))
  ]
;;

let suites = [ "capability_vocab", rules ]
