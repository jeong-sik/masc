(** The proof verification script counts one "Closed under the global context"
    line per theorem below: none of them may depend on any axiom. *)

From MascCameraPreview Require Import CameraPreviewLaws.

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
Print Assumptions another_name_gets_no_answer.
Print Assumptions only_the_page_itself_acts.
Print Assumptions another_site_only_leads_to_the_page.
