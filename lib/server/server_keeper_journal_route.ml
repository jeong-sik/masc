type t = Receivers of string | Records of string | Hints of string

let of_path ~journal path =
  match String.split_on_char '/' path with
  | [""; "api"; "v1"; "keepers"; name; segment; read] when String.equal segment journal ->
      let name = Uri.pct_decode name in
      (match read with
       | "receivers" -> Some (Receivers name)
       | "records" -> Some (Records name)
       | "hints" -> Some (Hints name)
       | _ -> None)
  | _ -> None

let keeper_name = function Receivers name | Records name | Hints name -> name

let strict_query request allowed =
  let fields = Uri.query (Uri.of_string request.Httpun.Request.target) in
  let names = List.map fst fields in
  if List.length names <> List.length (List.sort_uniq String.compare names)
     || List.exists (fun (name, values) -> not (List.mem name allowed)
           || List.length values <> 1) fields then Error ()
  else Ok (List.map (fun (name, values) -> name, List.hd values) fields)

let after_cursor ~cursor fields =
  match List.assoc_opt "store_id" fields, List.assoc_opt "after_sequence" fields with
  | None, None -> Ok None
  | Some store_id, Some raw ->
      (match int_of_string_opt raw with
       | Some after_sequence when String.equal raw (string_of_int after_sequence) ->
           cursor ~store_id ~after_sequence |> Result.map Option.some
           |> Result.map_error (fun _ -> ())
       | Some _ | None -> Error ())
  | Some _, None | None, Some _ -> Error ()
