(** The order of a schedule list, and the cursor that continues one.

    Active schedules come first, then the soonest due, then by id. *)

val is_active : Schedule_domain.schedule_request -> bool
(** The schedule has not reached a terminal status. *)

val compare_requests :
  Schedule_domain.schedule_request -> Schedule_domain.schedule_request -> int

(** A position in the order. It names the last schedule of a page by what the
    order compares, not by an offset: the store may change between two pages,
    and the next one still starts after the same place. *)
type key

val key : Schedule_domain.schedule_request -> key

val is_after : key -> Schedule_domain.schedule_request -> bool

val cursor : payload_target:string option -> active_only:bool -> key -> string

val key_of_cursor :
  payload_target:string option -> active_only:bool -> string -> (key, string) result
(** Refuses a cursor made for another selection, and a string {!cursor} did not
    make. *)
