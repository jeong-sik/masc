(** Several steps in one app, and what the window looks like after them. *)

open Mac_apps.Mac_port

type record = {
  index : int;  (** Of the step, counted from 0. *)
  kind : string;
  doubt : Doubt.t option;
  outcome : Aim.outcome option;
}

type stop = { at : int;  (** The step that did not end, counted from 0. *) kind : string; why : string }
type answer = { parts : Part.t list; completed : record list; stop : stop option }

module Make (Mac : S) : sig
  val start :
    Looks.shared -> Eye.Make(Mac).t -> Desk.Make(Mac).t -> Session.Make(Mac).turns -> front:bool -> longest:float ->
    window option -> Steps.t list -> (answer, string) result
  (** Waits for its turn, does the steps up to the first that fails, and looks at
      the window. When the file in a window is not confirmed the run can still
      wait and take pictures. It stops before the next action. No step
      and no letter begins after [longest] seconds. [Error]: it has done
      nothing. With [front] the app that was in front comes back afterwards, and
      so does the cursor, unless somebody has gone on by then. Only the cursor
      does when somebody can be typing a password. *)
end
