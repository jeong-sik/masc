val run : (unit -> ('a, string) result) -> ('a, string) result
(** Isolates a failed feed or summary from the other publishers. *)
