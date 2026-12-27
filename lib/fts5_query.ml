(* A quote inside an FTS5 string is written twice. *)
let phrase text = "\"" ^ String.concat "\"\"" (String.split_on_char '"' text) ^ "\""

type words =
  { matching : string option
  ; short : string list
  }

(* The trigram tokenizer writes no token for a shorter word. *)
let trigram_length = 3

let words = function
  | [] -> None
  | _ :: _ as words ->
    let long, short =
      List.partition (fun word -> String_util.utf8_length word >= trigram_length) words
    in
    let matching =
      match long with
      | [] -> None
      | _ :: _ -> Some (String.concat " OR " (List.map phrase long))
    in
    Some { matching; short }
;;

(* As a plain [LEFT JOIN (SELECT ... MATCH ...)] SQLite 3.53/3.54 plans
   [SCAN m] then [SCAN <table> ... =M LEFT-JOIN]: it pushes [rowid = ?] into
   FTS5 and runs the whole MATCH again for every outer row, so one query costs
   rows times one full-text search (#57194). MATERIALIZED runs it once into an
   ephemeral table (https://sqlite.org/lang_with.html §4, SQLite 3.35.0+; masc
   already needs 3.37.0+ for its STRICT tables). *)
let matched_once ~table ~match_param =
  Printf.sprintf
    "WITH f AS MATERIALIZED (SELECT rowid, bm25(%s) AS score FROM %s WHERE %s MATCH ?%d) "
    table table table match_param
;;

let full_text_score statement column =
  match Sqlite3.column statement column with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.FLOAT score -> Ok (Some score)
  | Sqlite3.Data.INT score -> Ok (Some (Int64.to_float score))
  | Sqlite3.Data.(NONE | TEXT _ | BLOB _) -> Error "the full-text score is not a number"
;;

let score words ~full_text text =
  let held = List.filter (String_util.contains_query_term_ci text) words.short in
  match full_text, held with
  | None, [] -> None
  | (None | Some _), _ ->
    Some (Option.value full_text ~default:0. -. Float.of_int (List.length held))
;;
