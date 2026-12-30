type 'a document =
  { payload : 'a
  ; name : string
  ; description : string
  ; invocation_name : string option
  }

type 'a hit =
  { document : 'a document
  ; bm25 : float
  }

type error =
  | Empty_query
  | Index_unavailable of string
  | Invalid_query of string

type query = Literal of string | Fts5 of string

open Result.Syntax

let error_to_yojson = function
  | Empty_query -> `Assoc [ "kind", `String "empty_query" ]
  | Index_unavailable detail ->
    `Assoc
      [ "kind", `String "index_unavailable"; "detail", `String detail ]
  | Invalid_query detail ->
    `Assoc [ "kind", `String "invalid_query"; "detail", `String detail ]
;;

module Sql = Sqlite_statement.Make (struct
    type t = error

    let sqlite ~operation ~detail = Index_unavailable (operation ^ ": " ^ detail)
  end)

let populate db documents =
  Sql.run_each db ~operation:"insert capability"
    "INSERT INTO capability_search(ordinal, name, description, invocation_name) VALUES (?1, ?2, ?3, ?4)"
    (List.to_seq documents
     |> Seq.mapi (fun ordinal document ->
       [ Sqlite3.Data.INT (Int64.of_int ordinal)
       ; Sqlite3.Data.TEXT document.name
       ; Sqlite3.Data.TEXT document.description
       ; Sqlite3.Data.TEXT (Option.value ~default:"" document.invocation_name)
       ]))
;;

let query db documents ~exact_name text =
  let operation = "search capabilities" in
  let documents = Array.of_list documents in
  Sql.with_statement
    db
    ~operation
    "SELECT ordinal, bm25(capability_search) \
     FROM capability_search WHERE capability_search MATCH ?1 \
     ORDER BY CASE WHEN name = ?2 COLLATE NOCASE THEN 0 ELSE 1 END, \
     bm25(capability_search), ordinal"
    (fun statement ->
       let exact = match exact_name with
         | Some name -> Sqlite3.Data.TEXT name
         | None -> Sqlite3.Data.NULL
       in
       let* () = Sql.bind db ~operation statement [ Sqlite3.Data.TEXT text; exact ] in
       let rec rows hits =
         match Sqlite_statement.step statement with
         | Done -> Ok (List.rev hits)
         (* FTS5 reads the expression at the first step and answers a wrong
            one with ERROR. *)
         | Failed rc when rc = Sqlite3.Rc.ERROR ->
           Error (Invalid_query (operation ^ ": " ^ Sqlite3.errmsg db))
         | Failed rc -> Error (Sql.failure db ~operation rc)
         | Row ->
           let ordinal = Sqlite3.column_int statement 0 in
           if ordinal < 0 || ordinal >= Array.length documents
           then
             Error
               (Index_unavailable
                  "capability index returned an ordinal outside its frozen input")
           else
             rows
               ({ document = documents.(ordinal); bm25 = Sqlite3.column_double statement 1 }
                :: hits)
       in
       rows [])
;;

(* Any one word finds a document: "jira issue" has to reach a Skill that says
   "Jira" and never "issue". The whole text is one more term, so a document that
   holds it in order scores higher without a weight of our own. Each term is
   quoted: the SQLite tokenizer still owns punctuation and word boundaries, and
   keeps the parts of a hyphenated name together. *)
let literal_expression text =
  text :: String_util.query_tokens text
  |> List.sort_uniq String.compare
  |> List.map Fts5_query.phrase
  |> String.concat " OR "
;;

let search ~query:requested documents =
  let text,expression = match requested with
    | Literal text -> text, literal_expression text
    | Fts5 text -> text,text in
  if String.equal (String.trim text) ""
  then Error Empty_query
  else
    match Sqlite3.db_open ":memory:" with
    | exception Sqlite3.Error detail -> Error (Index_unavailable detail)
    | db ->
      Fun.protect
        ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
        (fun () ->
          let* () =
            Sql.exec db ~operation:"create capability index"
              "CREATE VIRTUAL TABLE capability_search USING \
               fts5(ordinal UNINDEXED, name, description, invocation_name, tokenize='unicode61')"
          in
          let* () = populate db documents in
          let exact_name = match requested with
            | Literal text -> Some (String.trim text)
            | Fts5 _ -> None
          in
          query db documents ~exact_name expression)
;;
