(** The answer of [keeper_surface_read] with [mode = "templates"] on Slack
    ([RFC-a-keeper-answers-slack-with-rich-blocks-and-files] §3.3). *)

val result_fields : unit -> (string * Yojson.Safe.t) list
(** Every template this build ships: its id, what it is for, the slots it
    takes and an [example] that [keeper_surface_post] accepts as [values].
    [refused] says why a shipped file is not among them. It asks Slack
    nothing. *)
