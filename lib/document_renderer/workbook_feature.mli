(** The features of a workbook that [workbook_kept.py] compares. *)

type t =
  | Values
  | Formulas
  | Cell_formats
  | Bold_inside_a_cell
  | Layout
  | Filters
  | Input_rules
  | Conditional_formats
  | Comments
  | Links
  | Charts
  | Pictures
  | Shapes
  | Sparklines
  | Tables
  | Pivot_tables
  | Inserted_files
  | Printing
  | Protection
  | Sheets
  | Macros
  | Other_files
  | Properties
  | Names

val to_string : t -> string
(** The name the script gives it. *)

val of_string : string -> t option
