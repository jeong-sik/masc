type outcome =
  | No_poll_ceiling
  | Within_poll_ceiling
  | Lowered_to_poll_ceiling of
      { previous_soft : int
      ; ceiling : int
      }

(* The stub builds [outcome] directly; nofile_stubs.c states the layout. *)
external apply : unit -> outcome = "masc_nofile_lower_soft_to_poll_ceiling"
