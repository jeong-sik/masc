(** The model and instructions live on a seat of this patch. A missing order
    selects the workspace default when the patch runs. Input and output
    cannot carry model settings. *)

type model = private {
  order : string option;
  instructions : string;
  web_tools : bool;
  max_output_tokens : int option;
  timeout_s : float option;
}

type role =
  | Input
  | Panel of string * model
  | First_judge of string * model
  | Final_judge of model * int
  | Output

type t = private {
  preset : Patchbay_first_class.slug;
  role : role;
}

val parse : kind:string -> (string * Otoml.t) list -> (string * t, string) result option
(** Read the utility id and seat from one [[[utilities]]] table.
    [None] selects the ordinary Gate or Switch parser. *)

val write : Buffer.t -> t -> unit
(** Write the fields after the utility id. *)
