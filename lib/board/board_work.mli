(** Attribution frozen at the Board's own acceptance of a creation. *)
open Board_types

type creation = New_post of post | New_comment of comment
val set_capture : (author:string -> content:string list -> work_origin option) -> unit
val capture_post : post -> post
val stage_comment : comment -> comment
val set_observer : (creation -> unit) -> unit
val observe : creation -> unit

type committed = { event_id : string; origin : work_origin }
val committed : creation -> committed option

val reference : creation -> Board_work_ref.t option

type resolution = Confirmed | Rejected | Awaiting_confirmation
val set_resolution_observer : (Board_work_ref.t -> resolution -> unit) -> unit
val report_resolution : creation -> resolution -> unit
val check : Board_work_ref.t -> work_publication option -> (resolution, string) result
