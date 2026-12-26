(** The card beside the Goals: the Tasks linked to the selected one and their
    verifications, from the top down.

    The card draws from this and its list slides by it. *)

open Masc_tui_core
open Masc_tui_protocol

type links = {
  goal : Wire_goals.goal option;
  tasks : Wire_tasks.task list;
  verifications : Wire_verification.verification_request list;
}

val links_of : Wire_goals.goal option -> Work_store.t -> links

type tasks =
  | Linked of {
      rows : Rect.t;
      tasks : Wire_tasks.task list;
    }
  | None_linked of {
      notice : Rect.t;
      heading : Rect.t;
      rows : Rect.t;
      candidates : Wire_tasks.task list;
          (** Active Tasks that no Goal has yet, one to a row. *)
    }
  | Unsaid  (** Without a Goal, or while the read of the Tasks is not current. *)

type body =
  | No_goal of Rect.t
  | No_verifications of Rect.t
  | Links of {
      tasks : tasks;
      heading : Rect.t;
      rows : Rect.t;
      requests : Wire_verification.verification_request list;
          (** All of them when the card has the focus or no Goal is selected. *)
    }

type t = {
  notices : Rect.t;  (** What is wrong with the verification read. *)
  body : body;
  backlog : Rect.t;  (** Says how much no Goal has. *)
}

val of_links :
  bp:Masc_tui_ui.Layout.breakpoint -> focused:bool -> Rect.t -> Model.t -> links -> t
(** Inside a card of this rect. *)

val request_rows : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> int
(** How many requests this card shows at once while it has the focus. *)
