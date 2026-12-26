(** Tests for Verification module *)

let () =
  Alcotest.run "Verification"
    (List.concat
       [ Test_verification_wire.suites
       ; Test_verification_retries.suites
       ; Test_verification_judge.suites
       ; Test_verification_submissions.suites
       ; Test_verification_storage.suites
       ; Test_verification_evidence.suites
       ; Test_verification_artifacts.suites
       ])
