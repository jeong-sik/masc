(** What may not have become as a step meant it, or may not be as it looks. The step
    is done all the same. *)

type t =
  | Unheard_in_the_back
      (** The window does not get the keyboard while another app is in front, and an app can let go by what comes to
          such a window. *)
  | Unanswered  (** The app is still busy with it. *)
  | Unheard_by_its_page  (** The text is in the field, and the page was not told of it. *)
  | Caret_unsaid
  | Insertion_unsaid  (** The app accepted text but did not confirm a change to the selection or character count. *)
  | Value_unsaid  (** No readable value after a fill. *)
  | Value_hidden  (** A masked value cannot confirm the text. *)
  | Hidden_empty  (** The masked field reports an empty value after a nonempty fill. *)
  | Holds of string  (** The field has made something else of the text. *)
  | Open_before  (** The window has the name of the file, as it had before. *)
  | File_unsaid
  | At_rest  (** The page may be, so that nothing moves says nothing. *)
  | Moves of { after : float; where : View.area }  (** After so many seconds, and in this part of the window. *)
  | Old_picture

val words : t -> string
(** For the Keeper. *)
