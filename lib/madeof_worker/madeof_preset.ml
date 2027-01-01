open Argument_shape
module Laws = Madeof_ideas_laws
module Way = Madeof_way

(* Where a page that answers this kind of question can begin. *)
type kind = { name : string; begins : string; turn : string; trap : string }

type t = {
  think : string;
  judge : string;
  angles : (Laws.slot * string) list;
  standard : string list;
  kinds : kind list;
  ways : Way.t list;
  sent : Yojson.Safe.t;
}

let kind =
  closed (
    let+ name = need "name" text
    and+ begins = need "begin" text
    and+ turn = need "turn" text
    and+ trap = need "trap" text in
    { name; begins; turn; trap })

let kind_json { name; begins; turn; trap } : Yojson.Safe.t =
  `Assoc [ "name", `String name; "begin", `String begins; "turn", `String turn; "trap", `String trap ]

let apart name_of items =
  let names = List.map name_of items in
  if List.compare_lengths (List.sort_uniq String.compare names) names < 0 then Error "must not repeat a name"
  else Ok items

(* A way that suits a kind which nobody can ask for is a slip of the pen. *)
let of_known_kinds (kinds, ways) =
  let is_known kind = List.exists (fun { name; _ } -> String.equal name kind) kinds in
  let strangers ({ kinds; _ } : Way.t) = List.filter (fun kind -> not (is_known kind)) (Option.value kinds ~default:[]) in
  match List.concat_map strangers ways with
  | [] -> Ok (kinds, ways)
  | kind :: _ -> Error (Printf.sprintf "A way suits the kind %s, which kinds does not have" kind)

let shape =
  let one_each = List.length Laws.slots in
  let fields =
    let+ think = need "think" text
    and+ judge = need "judge" text
    and+ angles = need "angles" (many ~least:one_each ~most:one_each text)
    and+ standard = need "standard" (many ~least:1 text)
    and+ kinds, ways = that of_known_kinds (
        let+ kinds = need "kinds" (checked (apart (fun { name; _ } -> name)) (many kind))
        and+ ways = need "ways" (checked (apart (fun ({ name; _ } : Way.t) -> name)) (many ~least:one_each Way.shape)) in
        kinds, ways) in
    fun sent -> { think; judge; angles = List.combine Laws.slots angles; standard; kinds; ways; sent } in
  closed (let+ made, sent = as_sent fields in made (`Assoc sent))

let named { kinds; _ } name = match List.find_opt (fun kind -> String.equal kind.name name) kinds with
  | Some kind -> Ok kind
  | None ->
    let has = match kinds with
      | [] -> "The preset has none, so leave it out"
      | _ :: _ -> "The preset has " ^ String.concat ", " (List.map (fun { name; _ } -> name) kinds) in
    Error (Printf.sprintf "There is no kind %s. %s." name has)
