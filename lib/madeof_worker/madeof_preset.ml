open Argument_shape

(* Where a page that answers this kind of question can begin. *)
type kind = { name : string; begins : string; turn : string; trap : string }

type t = {
  think : string;
  judge : string;
  angles : (Madeof_ideas.slot * string) list;
  standard : string list;
  kinds : kind list;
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

let apart kinds =
  let names = List.map (fun { name; _ } -> name) kinds in
  if List.compare_lengths (List.sort_uniq String.compare names) names < 0 then Error "must not repeat a name"
  else Ok kinds

let shape =
  let one_each = List.length Madeof_ideas.slots in
  let fields =
    let+ think = need "think" text
    and+ judge = need "judge" text
    and+ angles = need "angles" (many ~least:one_each ~most:one_each text)
    and+ standard = need "standard" (many ~least:1 text)
    and+ kinds = need "kinds" (checked apart (many kind)) in
    fun sent -> { think; judge; angles = List.combine Madeof_ideas.slots angles; standard; kinds; sent } in
  closed (let+ made, sent = as_sent fields in made (`Assoc sent))

let named { kinds; _ } name = match List.find_opt (fun kind -> String.equal kind.name name) kinds with
  | Some kind -> Ok kind
  | None ->
    let has = match kinds with
      | [] -> "The preset has none, so leave it out"
      | _ :: _ -> "The preset has " ^ String.concat ", " (List.map (fun { name; _ } -> name) kinds) in
    Error (Printf.sprintf "There is no kind %s. %s." name has)
