(** [MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH] has to reach the ceiling it names.

    [Env_config_snapshot] and [Channel_gate]'s signature expose the same
    setting, so the implementation must read the configured value rather than
    a second literal ceiling.

    [Env_config_core.raw_value_opt] goes to [Unix.getenv] on every call with no
    memo, so [putenv] here is observed by the next read. *)

open Alcotest

let with_knob value f =
  let restore =
    match Sys.getenv_opt "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" with
    | Some previous -> fun () -> Unix.putenv "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" previous
    | None -> fun () -> Unix.putenv "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" ""
  in
  Unix.putenv "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" value;
  Fun.protect ~finally:restore f
;;

let test_default_when_unset () =
  with_knob "" (fun () ->
    check int "unset uses the declared default"
      (Env_setting.Int_knob.default Env_setting.Int_knob.Channel_gate_max_content_bytes)
      (Channel_gate.max_content_length ()))
;;

let validate_content content =
  with_knob "" (fun () ->
    let message : Channel_gate.inbound_message =
      { channel = "discord"
      ; channel_user_id = "900000000000000001"
      ; channel_user_name = "person"
      ; channel_workspace_id = "800000000000000001"
      ; keeper_name = "keeper"
      ; content
      ; idempotency_key = "discord-msg-1"
      ; metadata = []
      }
    in
    match Channel_gate.validate message with
    | Ok () -> ()
    | Error error -> fail (Channel_gate.validation_error_to_string error))
;;

let repeated count text = String.concat "" (List.init count (fun _ -> text))

(* A Discord message of 4,000 characters (the Nitro limit) in Korean is 12,000
   bytes. It used to be refused, with no turn and no chat record. *)
let test_a_full_length_korean_message_passes () =
  validate_content (repeated 4000 "\xea\xb0\x80")
;;

(* Slack accepts 40,000 characters; at four bytes each that is 160,000 bytes. *)
let test_a_full_length_slack_message_passes () =
  validate_content (repeated 40000 "\xf0\x9f\x98\x80")
;;

let test_knob_raises_the_ceiling () =
  with_knob "8000" (fun () ->
    check int "the setting is applied" 8000 (Channel_gate.max_content_length ()))
;;

(* The caller compares [String.length content > max_content_length ()], so a
   non-positive ceiling rejects every message rather than admitting more. The
   floor keeps a hostile or fat-fingered setting from turning the gate into a
   total block. *)
let test_non_positive_is_floored () =
  with_knob "0" (fun () ->
    check int "zero cannot silence the channel" 1 (Channel_gate.max_content_length ()));
  with_knob "-1" (fun () ->
    check int "negative cannot silence the channel" 1 (Channel_gate.max_content_length ()))
;;

(* A malformed value fails closed with [Config_error] rather than silently
   substituting the default. *)
let test_malformed_fails_closed () =
  with_knob "not-a-number" (fun () ->
    match Channel_gate.max_content_length () with
    | _ -> fail "malformed max_content_length must raise Config_error"
    | exception Env_config_core.Config_error _ -> ())
;;

let () =
  run
    "channel gate content length knob"
    [ ( "max_content_length"
      , [ test_case "default when unset" `Quick test_default_when_unset
        ; test_case "full-length Korean message passes" `Quick
            test_a_full_length_korean_message_passes
        ; test_case "full-length Slack message passes" `Quick
            test_a_full_length_slack_message_passes
        ; test_case "knob raises the ceiling" `Quick test_knob_raises_the_ceiling
        ; test_case "non-positive is floored" `Quick test_non_positive_is_floored
        ; test_case "malformed fails closed" `Quick test_malformed_fails_closed
        ] )
    ]
;;
