module Schema = Gql_field_error.Schema
module P = Graphql_parser
module Fields = Map.Make (String)
module Names = Set.Make (String)

type 'ctx t = {
  full : 'ctx Schema.schema;
  query_name : string;
  queries : ('ctx, unit) Schema.field Fields.t;
  pool_queries : Names.t;
  read_first_queries : Names.t;
}

type 'ctx plan =
  | Full of 'ctx Schema.schema
  | Query of {
      name : string;
      fields : ('ctx, unit) Schema.field list;
      cache_fields : string list;
      on_pool : bool;
      read_first : P.document option;
    }

(* The library keeps fields abstract. Asking a singleton schema for its
   field name avoids a second registry or assuming introspection order.
   Introspection does not execute the field resolver. *)
let field_name ~introspection ~query_name doc field =
  let single = Schema.schema ~query_name [field] in
  match Schema.execute single introspection doc with
  | Ok (`Response json) ->
      let open Yojson.Basic.Util in
      (match json |> member "data" |> member "__schema" |> member "queryType"
             |> member "fields" |> to_list with
       | [one] -> one |> member "name" |> to_string
       | [] | _ :: _ :: _ -> invalid_arg "Expected one GraphQL query field")
  | Ok (`Stream _) | Error _ -> invalid_arg "Cannot read GraphQL query field name"

let create ~introspection ~query_name ~mutation_name ~mutations ~pool_fields
    ~read_first_fields fields =
  let full = Schema.schema ~query_name ~mutation_name ~mutations fields in
  let doc =
    match P.parse "{ __schema { queryType { fields { name } } } }" with
    | Ok doc -> doc
    | Error msg -> invalid_arg msg
  in
  let queries =
    List.fold_left (fun index field ->
      let name = field_name ~introspection ~query_name doc field in
      if Fields.mem name index then invalid_arg ("Duplicate GraphQL query field " ^ name);
      Fields.add name field index)
      Fields.empty fields
  in
  let names_of fields =
    List.map (field_name ~introspection ~query_name doc) fields |> Names.of_list
  in
  let pool_queries = names_of pool_fields in
  let read_first_queries = names_of read_first_fields in
  if not
       (Names.for_all
          (fun name -> Fields.mem name queries)
          (Names.union pool_queries read_first_queries))
  then invalid_arg "A GraphQL pool field is not a query field";
  if not (Names.disjoint pool_queries read_first_queries) then
    invalid_arg "A GraphQL field is read either on the pool or before it";
  { full; query_name; queries; pool_queries; read_first_queries }

let typename_only =
  [ P.Field
      { alias = None; name = "__typename"; arguments = []; directives = []; selection_set = [] }
  ]

(* The operation cut down to the roots that are read first, each asked for its
   type name alone, so that running it is their reads and next to nothing
   else. [None] when a root sits in a fragment: the cut-down document would
   need the fragment cut the same way. *)
let read_first_document t (op : P.operation) =
  let rec cut kept = function
    | [] -> Some (List.rev kept)
    | P.Field field :: tail when Names.mem field.name t.read_first_queries ->
        cut (P.Field { field with selection_set = typename_only } :: kept) tail
    | P.Field _ :: tail -> cut kept tail
    | (P.InlineFragment _ | P.FragmentSpread _) :: _ -> None
  in
  cut [] op.selection_set
  |> Option.map (fun selection_set -> [ P.Operation { op with selection_set } ])

let full_schema t = t.full

(* graphql 0.14 walks all types reachable from a schema before every
   execution, even when the operation does not ask for introspection.
   Keep the same field objects, including their resolvers and type graph.
   Only the query root's list of available fields is smaller. *)
let prepare t ~find_fragment ~cacheable (op : P.operation) =
  match op.optype with
  | P.Mutation | P.Subscription -> Full t.full
  | P.Query ->
      let rec walk visiting selected = function
        | [] -> Some selected
        | selection :: tail ->
            let continue = function
              | None -> None
              | Some acc -> walk visiting acc tail
            in
            match selection with
            | P.Field { name = "__typename"; _ } -> walk visiting selected tail
            | P.Field field ->
                (match Fields.find_opt field.name t.queries with
                 | None -> None (* __schema, __type or a future meta-field *)
                 | Some definition ->
                     let fields, eligible = selected in
                     (* Two aliases can select different descendants. Check
                        both, even when the definition is already present. *)
                     let selected =
                       (Fields.add field.name definition fields, eligible && cacheable field)
                     in
                     walk visiting selected tail)
            | P.InlineFragment fragment ->
                (match fragment.type_condition with
                 | Some name when not (String.equal name t.query_name) -> None
                 | None | Some _ -> continue (walk visiting selected fragment.selection_set))
            | P.FragmentSpread spread ->
                if Names.mem spread.name visiting then None
                else
                  match find_fragment spread.name with
                  | Some (frag : P.fragment) when String.equal frag.type_condition t.query_name ->
                      continue
                        (walk (Names.add spread.name visiting) selected frag.selection_set)
                  | Some _ | None -> None
      in
      match walk Names.empty (Fields.empty, true) op.selection_set with
      | None -> Full t.full
      | Some (fields, eligible) ->
          let bindings = Fields.bindings fields in
          let names = List.map fst bindings in
          let read_first_names, other_names =
            List.partition (fun name -> Names.mem name t.read_first_queries) names
          in
          let on_pool, read_first =
            if names = []
               || not (List.for_all (fun name -> Names.mem name t.pool_queries) other_names)
            then false, None
            else
              match read_first_names with
              | [] -> true, None
              | _ :: _ -> (
                  match read_first_document t op with
                  | Some document -> true, Some document
                  | None -> false, None)
          in
          Query { name = t.query_name; fields = List.map snd bindings;
                  cache_fields = (if eligible then names else []); on_pool; read_first }

let response_cache_fields = function Full _ -> [] | Query q -> q.cache_fields

let runs_on_pool = function Full _ -> false | Query q -> q.on_pool

let read_first = function Full _ -> None | Query q -> q.read_first

let schema_for_execution = function
  | Full schema -> schema
  | Query q ->
      (* Allocate the small root per execution. Its lazy field list is
         local to this domain, even for a shared validated document. *)
      Schema.schema ~query_name:q.name q.fields
