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

let to_string = function
  | Values -> "values"
  | Formulas -> "formulas"
  | Cell_formats -> "cell formats"
  | Bold_inside_a_cell -> "bold inside a cell"
  | Layout -> "layout"
  | Filters -> "filters"
  | Input_rules -> "input rules"
  | Conditional_formats -> "conditional formats"
  | Comments -> "comments"
  | Links -> "links"
  | Charts -> "charts"
  | Pictures -> "pictures"
  | Shapes -> "shapes"
  | Sparklines -> "sparklines"
  | Tables -> "tables"
  | Pivot_tables -> "pivot tables"
  | Inserted_files -> "inserted files"
  | Printing -> "printing"
  | Protection -> "protection"
  | Sheets -> "sheets"
  | Macros -> "macros"
  | Other_files -> "other files"
  | Properties -> "properties"
  | Names -> "names"
;;

let of_string = function
  | "values" -> Some Values
  | "formulas" -> Some Formulas
  | "cell formats" -> Some Cell_formats
  | "bold inside a cell" -> Some Bold_inside_a_cell
  | "layout" -> Some Layout
  | "filters" -> Some Filters
  | "input rules" -> Some Input_rules
  | "conditional formats" -> Some Conditional_formats
  | "comments" -> Some Comments
  | "links" -> Some Links
  | "charts" -> Some Charts
  | "pictures" -> Some Pictures
  | "shapes" -> Some Shapes
  | "sparklines" -> Some Sparklines
  | "tables" -> Some Tables
  | "pivot tables" -> Some Pivot_tables
  | "inserted files" -> Some Inserted_files
  | "printing" -> Some Printing
  | "protection" -> Some Protection
  | "sheets" -> Some Sheets
  | "macros" -> Some Macros
  | "other files" -> Some Other_files
  | "properties" -> Some Properties
  | "names" -> Some Names
  | _ -> None
;;
