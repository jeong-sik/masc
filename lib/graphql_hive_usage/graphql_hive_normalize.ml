(* graphql-js punctuators (language/tokenKind.js). [Spread] is the only one
   that takes a space after a name, number or string when ignored characters
   are stripped (utilities/stripIgnoredCharacters.js). *)
type punctuator =
  | Bang
  | Dollar
  | Paren_open
  | Paren_close
  | Colon
  | Equals
  | At
  | Bracket_open
  | Bracket_close
  | Brace_open
  | Brace_close
  | Spread

(* With literals hidden, every number prints as [0] and every string as
   [""], so neither keeps its text. *)
type token =
  | Name of string
  | Hidden_number
  | Hidden_string
  | Punctuator of punctuator

let punctuator_text = function
  | Bang -> "!"
  | Dollar -> "$"
  | Paren_open -> "("
  | Paren_close -> ")"
  | Colon -> ":"
  | Equals -> "="
  | At -> "@"
  | Bracket_open -> "["
  | Bracket_close -> "]"
  | Brace_open -> "{"
  | Brace_close -> "}"
  | Spread -> "..."

(* Emits tokens in order. The flag says whether the last token was a name,
   number or string. *)
let render tokens =
  let buffer = Buffer.create 256 in
  let lexical after_lexical text =
    if after_lexical then Buffer.add_char buffer ' ';
    Buffer.add_string buffer text;
    true
  in
  let (_ : bool) =
    List.fold_left
      (fun after_lexical token ->
        match token with
        | Name name -> lexical after_lexical name
        | Hidden_number -> lexical after_lexical "0"
        | Hidden_string -> lexical after_lexical "\"\""
        | Punctuator Spread ->
            if after_lexical then Buffer.add_char buffer ' ';
            Buffer.add_string buffer (punctuator_text Spread);
            false
        | Punctuator
            (( Bang | Dollar | Paren_open | Paren_close | Colon | Equals | At
             | Bracket_open | Bracket_close | Brace_open | Brace_close ) as p) ->
            Buffer.add_string buffer (punctuator_text p);
            false)
      false tokens
  in
  Buffer.contents buffer

(* lodash sortBy compares a missing key as greater than any string and keeps
   the input order of ties. *)
let compare_name a b =
  match a, b with
  | Some a, Some b -> String.compare a b
  | Some _, None -> -1
  | None, Some _ -> 1
  | None, None -> 0

let sort_by key compare_key items =
  List.stable_sort (fun a b -> compare_key (key a) (key b)) items

(* The rank follows the graphql-js kind names in string order: "Field" <
   "FragmentSpread" < "InlineFragment". *)
let selection_key : Graphql_parser.selection -> int * string option = function
  | Field field -> (0, Some field.name)
  | FragmentSpread spread -> (1, Some spread.name)
  | InlineFragment _ -> (2, None)

(* "FragmentDefinition" < "OperationDefinition". *)
let definition_key : Graphql_parser.definition -> int * string option = function
  | Fragment fragment -> (0, Some fragment.name)
  | Operation operation -> (1, operation.name)

let compare_kind_and_name (rank_a, name_a) (rank_b, name_b) =
  match Int.compare rank_a rank_b with
  | 0 -> compare_name name_a name_b
  | order -> order

let sort_arguments arguments = sort_by fst String.compare arguments

let sort_directives directives =
  sort_by (fun (d : Graphql_parser.directive) -> d.name) String.compare directives

let push acc token = token :: acc
let punct acc p = Punctuator p :: acc

(* The keyword before a type condition. *)
let on = Name "on"

let rec type_tokens acc : Graphql_parser.typ -> token list = function
  | NamedType name -> push acc (Name name)
  | ListType inner -> punct (type_tokens (punct acc Bracket_open) inner) Bracket_close
  | NonNullType inner -> punct (type_tokens acc inner) Bang

let rec value_tokens acc : Graphql_parser.value -> token list = function
  | `Null -> push acc (Name "null")
  | `Int _ | `Float _ -> push acc Hidden_number
  | `String _ -> push acc Hidden_string
  | `Bool true -> push acc (Name "true")
  | `Bool false -> push acc (Name "false")
  | `Enum name -> push acc (Name name)
  | `Variable name -> push (punct acc Dollar) (Name name)
  | `List items ->
      punct (List.fold_left value_tokens (punct acc Bracket_open) items) Bracket_close
  | `Assoc fields ->
      (* Hive sorts no object fields. *)
      punct (List.fold_left named_value (punct acc Brace_open) fields) Brace_close

and named_value acc (name, value) =
  value_tokens (punct (push acc (Name name)) Colon) value

let arguments_tokens acc arguments =
  match sort_arguments arguments with
  | [] -> acc
  | sorted ->
      punct (List.fold_left named_value (punct acc Paren_open) sorted) Paren_close

let directive_tokens acc (directive : Graphql_parser.directive) =
  arguments_tokens (push (punct acc At) (Name directive.name)) directive.arguments

let directives_tokens acc directives = List.fold_left directive_tokens acc directives

(* graphql-js prints an empty selection set as nothing. *)
let rec selection_set_tokens acc = function
  | [] -> acc
  | selections ->
      let sorted = sort_by selection_key compare_kind_and_name selections in
      punct (List.fold_left selection_tokens (punct acc Brace_open) sorted) Brace_close

and selection_tokens acc : Graphql_parser.selection -> token list = function
  | Field field ->
      (* The alias is dropped. Field directives keep their order. *)
      let acc = arguments_tokens (push acc (Name field.name)) field.arguments in
      selection_set_tokens (directives_tokens acc field.directives) field.selection_set
  | FragmentSpread spread ->
      let acc = push (punct acc Spread) (Name spread.name) in
      directives_tokens acc (sort_directives spread.directives)
  | InlineFragment fragment ->
      let acc = punct acc Spread in
      let acc =
        match fragment.type_condition with
        | Some type_name -> push (push acc on) (Name type_name)
        | None -> acc
      in
      let acc = directives_tokens acc (sort_directives fragment.directives) in
      selection_set_tokens acc fragment.selection_set

let variable_definition_tokens acc (variable : Graphql_parser.variable_definition) =
  let acc = push (punct acc Dollar) (Name variable.name) in
  let acc = type_tokens (punct acc Colon) variable.typ in
  match variable.default_value with
  | Some default -> value_tokens (punct acc Equals) (default :> Graphql_parser.value)
  | None -> acc

let variable_definitions_tokens acc variables =
  match
    sort_by (fun (v : Graphql_parser.variable_definition) -> v.name) String.compare variables
  with
  | [] -> acc
  | sorted ->
      punct
        (List.fold_left variable_definition_tokens (punct acc Paren_open) sorted)
        Paren_close

let operation_keyword : Graphql_parser.optype -> string = function
  | Query -> "query"
  | Mutation -> "mutation"
  | Subscription -> "subscription"

(* graphql-js prints a query with no name, variables or directives as its
   selection set alone. *)
let is_shorthand (operation : Graphql_parser.operation) =
  match operation.optype with
  | Query ->
      Option.is_none operation.name
      && List.is_empty operation.variable_definitions
      && List.is_empty operation.directives
  | Mutation | Subscription -> false

let operation_tokens acc (operation : Graphql_parser.operation) =
  if is_shorthand operation then selection_set_tokens acc operation.selection_set
  else
    let acc = push acc (Name (operation_keyword operation.optype)) in
    let acc =
      match operation.name with
      | Some name -> push acc (Name name)
      | None -> acc
    in
    let acc = variable_definitions_tokens acc operation.variable_definitions in
    (* Operation directives keep their order. *)
    let acc = directives_tokens acc operation.directives in
    selection_set_tokens acc operation.selection_set

let fragment_tokens acc (fragment : Graphql_parser.fragment) =
  let acc = push (push acc (Name "fragment")) (Name fragment.name) in
  let acc = push (push acc on) (Name fragment.type_condition) in
  let acc = directives_tokens acc (sort_directives fragment.directives) in
  selection_set_tokens acc fragment.selection_set

let definition_tokens acc : Graphql_parser.definition -> token list = function
  | Operation operation -> operation_tokens acc operation
  | Fragment fragment -> fragment_tokens acc fragment

let document definitions =
  sort_by definition_key compare_kind_and_name definitions
  |> List.fold_left definition_tokens []
  |> List.rev
  |> render
