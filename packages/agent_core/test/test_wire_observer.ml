(* The wire observer's redacted_chunk, at its public surface.

   The observer owns no redaction of its own: [observe] hands the caller
   [Secret_redactor.redact_string chunk] and nothing else. What it may lose is
   therefore exactly what the redactor hides, and the span a reader is least
   likely to expect is an [Authorization:] header value, which is hidden to the
   end of its line or quote span (#54414), not to the end of the token. The
   inline tests next to the observer pin its metadata and its typed failures;
   this suite pins that boundary where the observer hands it on, so a change to
   the redactor's stop position is read here too. The boundary itself belongs
   to [test_secret_redactor]. *)

open Alcotest

module Observer = Llm_provider.Wire_observer

(* The redacted chunk of the one observation [observe] offers the caller for
   [chunk]. The offer must be accepted and must reach the caller once. *)
let observed_chunk chunk =
  let seen = ref [] in
  let accepted =
    Observer.observe
      (fun observation -> seen := observation :: !seen; Ok ())
      ~capture_id:(Some "request-1")
      ~provider:"openai"
      ~model:"exact-model"
      ~chunk
  in
  check bool "the observation is accepted" true (accepted = Ok ());
  check int "the caller receives one observation" 1 (List.length !seen);
  match !seen with
  | [ observation ] -> observation.Observer.redacted_chunk
  | [] | _ :: _ :: _ -> "<no single observation>"
;;

(* Each case is the chunk offered to the observer and the redacted chunk the
   caller must receive for it. One case is one test, so a CI log names the one
   boundary that moved. *)
let cases group table =
  ( group
  , List.map
      (fun (name, chunk, expected) ->
        test_case
          name
          `Quick
          (fun () -> check string name expected (observed_chunk chunk)))
      table )
;;

(* Text after the token on the header's own line goes with the token, whichever
   scheme carries it and whether or not the redactor knows the scheme. *)
let same_line_cases =
  cases
    "same line"
    [ ( "text after the token is hidden with it (Bearer)"
      , "prefix Authorization: Bearer opaque-token suffix"
      , "prefix Authorization: Bearer [REDACTED]" )
    ; ( "text after the credential is hidden with it (Basic)"
      , "Authorization: Basic dXNlcjpwYXNz suffix"
      , "Authorization: Basic [REDACTED]" )
    ; ( "text after the token is hidden with it (Proxy-Authorization)"
      , "Proxy-Authorization: Bearer opaque-token suffix"
      , "Proxy-Authorization: Bearer [REDACTED]" )
    ; ( "an unknown scheme hides the whole value"
      , "Authorization: CustomScheme opaque-token suffix"
      , "Authorization: [REDACTED]" )
    ]
;;

(* The hidden span ends where the header value does: at the line end, or at the
   closing quote when the value sits inside a quoted span. What follows is still
   handed on. *)
let span_end_cases =
  cases
    "span end"
    [ ( "the hidden span stops at LF"
      , "Authorization: Bearer opaque-token\nX-Request-Id: r1"
      , "Authorization: Bearer [REDACTED]\nX-Request-Id: r1" )
    ; ( "the hidden span stops at CRLF"
      , "Authorization: Bearer opaque-token\r\nX-Request-Id: r1"
      , "Authorization: Bearer [REDACTED]\r\nX-Request-Id: r1" )
    ; ( "the hidden span stops at a closing double quote"
      , "{\"headers\":\"Authorization: Bearer opaque-token\",\"ok\":true}"
      , "{\"headers\":\"Authorization: Bearer [REDACTED]\",\"ok\":true}" )
    ; ( "the hidden span stops at a closing single quote"
      , "header='Authorization: Bearer opaque-token' next=1"
      , "header='Authorization: Bearer [REDACTED]' next=1" )
    ]
;;

(* The line-long span belongs to the header. A bare [Bearer] token with no
   [Authorization:] before it hides the token alone, and the redactor keeps
   scanning once a span ends, so a later credential in the same chunk is hidden
   as well. *)
let scope_cases =
  cases
    "scope"
    [ ( "a bare Bearer token hides only the token"
      , "Bearer opaque-token suffix"
      , "Bearer [REDACTED] suffix" )
    ; ( "a credential on the next line is hidden too"
      , "Authorization: Bearer opaque-token\nx-api-key: k2"
      , "Authorization: Bearer [REDACTED]\nx-api-key: [REDACTED]" )
    ]
;;

let () = run "Wire_observer" [ same_line_cases; span_end_cases; scope_cases ]
;;
