(* The [share] table of runtime.toml. See share_config.mli. *)

type t =
  { board_hearths : string list
  ; wiki_pages : string list
  ; artifacts : string list
  }

type key =
  | Board_hearths
  | Wiki_pages
  | Artifacts

let table_name = Runtime_toml_namespace.(key Share)
let reserved_wiki_page = "search"

let key_name = function
  | Board_hearths -> "board_hearths"
  | Wiki_pages -> "wiki_pages"
  | Artifacts -> "artifacts"
;;

let all_keys = [ Board_hearths; Wiki_pages; Artifacts ]
let empty = { board_hearths = []; wiki_pages = []; artifacts = [] }
let board_hearths t = t.board_hearths
let wiki_pages t = t.wiki_pages
let artifacts t = t.artifacts

(* The Board stores a hearth lowercased and trimmed, and
   [Board_dispatch.list_posts] compares after the same normalisation. *)
let normalize_hearth name = String.lowercase_ascii (String.trim name)
let mem_hearth t name = List.mem (normalize_hearth name) t.board_hearths

(* The lists have no duplicates, so the same names in another order are the
   same choice. *)
let same_names left right =
  List.equal String.equal (List.sort String.compare left) (List.sort String.compare right)
;;

let equal left right =
  same_names left.board_hearths right.board_hearths
  && same_names left.wiki_pages right.wiki_pages
  && same_names left.artifacts right.artifacts
;;

(* A slug is matched against a file name as it is: a file whose name only trims
   to a chosen slug is another file. *)
let mem_wiki_page t slug = List.mem slug t.wiki_pages
let mem_artifact t id = List.mem id t.artifacts

let distinct values =
  List.fold_left
    (fun kept value -> if List.mem value kept then kept else kept @ [ value ])
    []
    values
;;

let ( let* ) = Result.bind

let strings_of_key share key =
  let name = key_name key in
  match Otoml.find_opt share (Otoml.get_array Otoml.get_string) [ name ] with
  | exception Otoml.Type_error _ ->
    Error (Printf.sprintf "[%s] %s must be an array of strings" table_name name)
  | None -> Ok []
  | Some values -> Ok values
;;

let entries_of_key share key ~normalize ~valid =
  let name = key_name key in
  let* values = strings_of_key share key in
  let entries = List.map normalize values in
  match List.find_opt (fun entry -> not (valid entry)) entries with
  | None -> Ok (distinct entries)
  | Some entry ->
    Error (Printf.sprintf "[%s] %s has an invalid entry %S" table_name name entry)
;;

let not_blank entry = not (String.equal entry "")
let page_name entry = Result.is_ok (Wiki_page_name.validate_page_name entry)

let of_share_table share =
  let* entries =
    match Otoml.get_table share with
    | exception Otoml.Type_error _ ->
      Error (Printf.sprintf "[%s] must be a table" table_name)
    | entries -> Ok entries
  in
  let known = List.map key_name all_keys in
  match List.find_opt (fun (name, _) -> not (List.mem name known)) entries with
  | Some (name, _) ->
    Error
      (Printf.sprintf
         "unknown [%s] key %S; expected %s"
         table_name
         name
         (String.concat ", " known))
  | None ->
    let* board_hearths =
      entries_of_key share Board_hearths ~normalize:normalize_hearth ~valid:not_blank
    in
    let* wiki_pages =
      entries_of_key share Wiki_pages ~normalize:String.trim ~valid:page_name
    in
    let* () =
      if List.mem reserved_wiki_page wiki_pages
      then
        Error
          (Printf.sprintf
             "[%s] %s cannot name %S: the shared search route has that path"
             table_name
             (key_name Wiki_pages)
             reserved_wiki_page)
      else Ok ()
    in
    let* artifacts =
      entries_of_key share Artifacts ~normalize:String.trim ~valid:Published_artifact.valid_id
    in
    Ok { board_hearths; wiki_pages; artifacts }
;;

let of_toml toml =
  match Otoml.find_opt toml Fun.id [ table_name ] with
  | exception Otoml.Type_error _ ->
    Error (Printf.sprintf "[%s] must be a table" table_name)
  | None -> Ok empty
  | Some share -> of_share_table share
;;

let load ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if not (Sys.file_exists path)
  then Ok empty
  else (
    (* [from_file] documents Parse_error and Sys_error only. A table or a key
       written twice raises Duplicate_key. Failure comes from an integer past
       the range and from a table nested under a name that is also an array of
       tables ([share.x] and then [[share]]); otoml words the second one as an
       internal error. [Otoml.Parser.from_string_result] reports all of them
       as errors. Each is a mistake in the file, so each is an error here and
       not an exception that leaves the route as a 500. *)
    match Otoml.Parser.from_file path with
    | exception Otoml.Parse_error (_, message) ->
      Error (Printf.sprintf "runtime.toml parse error: %s" message)
    | exception Otoml.Duplicate_key message ->
      Error (Printf.sprintf "runtime.toml parse error: %s" message)
    | exception Failure message ->
      Error (Printf.sprintf "runtime.toml parse error: otoml internal error: %s" message)
    | exception Sys_error message ->
      Error (Printf.sprintf "runtime.toml read error: %s" message)
    | toml ->
      (match of_toml toml with
       | Ok _ as shared -> shared
       | Error message -> Error (Printf.sprintf "runtime.toml: %s" message)))
;;

(* Read once per process for each base path: the table is read when the first
   shared route is asked, and an edit takes effect after a restart. A failed
   read is kept too, so a mistake in the file stays an error until it is
   fixed and the server restarted. *)
let cache : (string, (t, string) result) Hashtbl.t = Hashtbl.create 4
let cache_lock = Stdlib.Mutex.create ()

let cached ~base_path =
  Stdlib.Mutex.protect cache_lock (fun () ->
    match Hashtbl.find_opt cache base_path with
    | Some loaded -> loaded
    | None ->
      let loaded = load ~base_path in
      Hashtbl.replace cache base_path loaded;
      loaded)
;;

let active ~base_path =
  Stdlib.Mutex.protect cache_lock (fun () -> Hashtbl.find_opt cache base_path)
;;
