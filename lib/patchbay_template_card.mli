(** The card a folder template shows in the dashboard's template menu: where
    the menu lists the template and the words it shows for it
    ([RFC-patchbay-stages-first-class-modules-across-bays] §7.9).

    A folder template carries it as [<id>/card.toml]. The card is a file of its
    own: the patch file is read as a saved patch is, and a saved patch has no
    place in the menu. A template with no card is offered all the same, and
    the menu lists it with the server's other templates. *)

(** The section of the menu that lists the template. *)
type category =
  | Starter  (** One or two cables to start from. *)
  | Tools_addons  (** Patches that watch tools and Lane Add-ons. *)
  | Operations  (** Verification reports and Board rounds. *)
  | Pipeline  (** Stage pipelines. *)
[@@deriving enumerate]

(** Where the template's Lane Add-on outputs come from when it is applied. *)
type output_binding =
  | Chosen_installation
      (** The template's cables from Lane Add-on outputs name the installation
          they were written against. The dashboard shows the template
          read-only, and applying it takes those outputs from one running
          installation the operator chooses. *)
[@@deriving enumerate]

type t = private {
  order : int;
      (** The template's place in the menu, smaller first. Cards with the same
          order go by template id. *)
  category : category;
  short_label : string;  (** Trimmed and not blank. *)
  summary : string;  (** Trimmed and not blank. *)
  output_binding : output_binding option;
}

type error =
  | Invalid_toml of string  (** The file is not TOML. *)
  | Invalid_schema of string
      (** The file is TOML and not a card: a table other than [[card]], a key
          [[card]] does not have, a required key missing, a value of the wrong
          type, a category or binding this type does not list (compared as
          written, so a padded name is refused), or a blank text. *)

val file_name : string
(** ["card.toml"], directly in the template folder. *)

val parse_toml : string -> (t, error) result
(** [parse_toml content] reads one [[card]] table. [order], [category],
    [short_label] and [summary] are required, and [output_binding] may be
    left out. *)

val error_to_string : error -> string
