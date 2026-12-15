(** See keeper_oauth_declarations.mli. *)

module Provider = Keeper_oauth_provider

type declaration =
  | Declared of Provider.t
  | Unreadable of { id : string; problem : string }

let id_of = function
  | Declared provider -> provider.Provider.id
  | Unreadable { id; _ } -> id
;;

let directory = "identity/"

(* [Provider.load] requires the declared id to match this filename.
   An unreadable declaration also carries that id. Keep the same order
   for both readers, but never parse all providers to recheck one. *)
let keys =
  Embedded_config.file_list
  |> List.filter_map (fun key ->
       if String.starts_with ~prefix:directory key && Filename.check_suffix key ".toml"
       then Some (Filename.remove_extension (Filename.basename key), key)
       else None)
  |> List.stable_sort (fun (left, _) (right, _) -> String.compare left right)
;;

let of_key (id, key) =
  match Embedded_config.read key with
  | None -> Unreadable { id; problem = "the file is not readable" }
  | Some contents ->
    (match Provider.load ~file_name:id ~contents with
     | Ok provider -> Declared provider
     | Error err -> Unreadable { id; problem = Provider.error_to_string err })
;;

let all () = List.map of_key keys

let find wanted =
  List.find_opt (fun (id, _) -> String.equal id wanted) keys |> Option.map of_key
;;
