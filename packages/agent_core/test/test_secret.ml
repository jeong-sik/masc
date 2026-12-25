open Agent_core_test_deps
open Llm_provider
open Secret

let rules =
  [ holds "fingerprint is stable" (fun () ->
      fingerprint (of_string "my-secret-key") = fingerprint (of_string "my-secret-key"))
  ; holds "fingerprint differs for different secrets" (fun () ->
      fingerprint (of_string "a") <> fingerprint (of_string "b"))
  ; holds "empty secret is empty" (fun () ->
      is_empty empty)
  ; holds "empty secret has no identity" (fun () ->
      Option.is_none (identity empty))
  ; holds "secret identity is stable and opaque" (fun () ->
      match identity (of_string "my-secret-key"), identity (of_string "my-secret-key") with
      | Some left, Some right ->
        let left_fingerprint = Identity_fingerprint.of_identity left in
        equal_identity left right
        && Identity_fingerprint.equal
             left_fingerprint
             (Identity_fingerprint.of_identity right)
        && String.equal
             (Identity_fingerprint.to_string left_fingerprint)
             (fingerprint (of_string "my-secret-key"))
      | None, _ | _, None -> false)
  ; holds "secret of string round-trips through header_value" (fun () ->
      header_value (of_string "k") = "k")
  ]
;;

let suites = [ "secret", rules ]
