(** Model settings belong to an individual model or comparison utility.
    A missing order selects the workspace default when the patch runs. *)

type model = private {
  order : string option;
  instructions : string;
  web_tools : bool;
  max_output_tokens : int option;
  timeout_s : float option;
}

type role =
  | Input
  | Model of model
  | Collect of int
  | Compare of model
  | Output

type t = private {
  preset : Patchbay_first_class.slug;
  role : role;
}

val parse : kind:string -> (string * Otoml.t) list -> (string * t, string) result option
(** Read the utility id and operation from a patch utility table.
    [None] selects the ordinary Gate or Switch parser. *)

val write : Buffer.t -> t -> unit
(** Write the fields after the utility id. *)
