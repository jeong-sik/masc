(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascCameraPreview Require Import CameraPreviewLaws.
From MascCameraPreview Require Composition.

Print Assumptions only_a_click_opens_the_camera.
Print Assumptions requests_alone_never_open_the_camera.
Print Assumptions one_click_opens_it_once.
Print Assumptions stopped_is_the_holders_word.
Print Assumptions a_silent_camera_is_unconfirmed.
Print Assumptions a_disconnect_waits_for_the_page.
Print Assumptions a_late_answer_stays_stopping.
Print Assumptions a_stranger_is_not_believed.
Print Assumptions a_heartbeat_is_not_a_change.
Print Assumptions asking_again_buys_no_time.
Print Assumptions a_wait_ends_at_the_change.
Print Assumptions Composition.a_receipt_is_true_of_the_camera.
Print Assumptions Composition.the_row_decides_the_receipt.
